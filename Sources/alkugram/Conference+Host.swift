import AlkuCalls
import AlkuCore
import AlkuDesktop
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// Conference calls: group calls of their own, end-to-end encrypted, in the video chats' window. From Calls ▸ Create New
/// Call, a t.me/call link, an invitation in a chat, and a private call that the other side turned into one. TDLib agrees
/// on the key and encrypts every frame (ConferenceCipher). Joining is always a click, and muted.
///   demo mode: --group-demo conference|conference-key|conference-link|conference-join|conference-new|conference-ring
func installConferences(_ app: AppContext, _ ui: GroupCallUI, shot: Bool) {
    linkOpener?.openGroupCall = { ui.openConference(link: $0) }
    let old = tabPages.onNewCall
    // A call library built before the encryption calls one person, as before.
    tabPages.onNewCall = { if ui.controller.engine?.encrypts == true { ui.newConference() } else { old?() } }
    tabPages.onConference = { ui.joinConference($0) }
    app.after(0) { historyCards?.onConference = { ui.joinConference($0) } }
    calls.onMoved = { link in
        // The private call is over; its people went on there. The user's own call goes on without a question.
        DispatchQueue.main.async { ui.controller.setOwnId(app.account.store.myId ?? 0); ui.controller.join(.link(link)) }
    }
    let ring = ConferenceRing(app, ui, shot: shot)
    // A shot of the real account shows no invitation.
    if app.demo != nil || !shot {
        let raw = app.account.onRawUpdate
        app.account.onRawUpdate = { update in raw?(update); ring.handle(update) }
    }
    conferenceRing = ring
}
private(set) var conferenceRing: ConferenceRing?

/// "Incoming group call": a new invitation rings until it is answered, missed or withdrawn.
final class ConferenceRing {
    private let app: AppContext, ui: GroupCallUI, tones: CallTones?
    private var notifier: CallNotifier?
    private var ringing: (message: TDObject, modal: Modal?)?
    /// The server ends an unanswered one after about as long.
    private var end: DispatchWorkItem?

    init(_ app: AppContext, _ ui: GroupCallUI, shot: Bool) {
        self.app = app
        self.ui = ui
        tones = shot ? nil : CallTones()
        if !shot, case let .success(bus) = DBusConnection.session() {
            let notifier = CallNotifier(bus: bus)
            notifier.onAnswer = { [weak self] answer in
                switch answer {
                case .open: app.window.show()
                case .accept: self?.answer(true)
                case .decline: self?.answer(false)
                }
            }
            self.notifier = notifier
        }
        app.onSilence { [weak self] in self?.tones?.play(nil) }
    }

    func handle(_ update: TDObject) {
        switch update.type {
        case "updateNewMessage":
            guard let message = update.object("message"), let content = message.object("content"), content.type == "messageGroupCall", !message.bool("is_outgoing") else { return }
            let accepts = app.account.store.options["can_accept_calls"].map { TDObject(["v": $0]).bool("v") } ?? true
            guard accepts, Self.waits(content), Date().timeIntervalSince1970 - Double(message.int("date") ?? 0) < 60 else { return }
            show(message)
        case "updateMessageContent":
            guard let ringing, update.int("chat_id") == ringing.message.int("chat_id"), update.int("message_id") == ringing.message.int("id") else { return }
            if let content = update.object("new_content"), !Self.waits(content) { stop() }
        case "updateDeleteMessages":
            guard let ringing, update.int("chat_id") == ringing.message.int("chat_id"), update.ints("message_ids").contains(ringing.message.int("id") ?? 0) else { return }
            stop()
        default: break
        }
    }
    static func waits(_ content: TDObject) -> Bool { !content.bool("is_active") && !content.bool("was_missed") && content.int("duration") ?? 0 == 0 }

    private func show(_ message: TDObject) {
        // One at a time, and none over a private call that rings.
        guard ringing == nil, calls.state?.phase != .ringing else { return }
        let who = GroupParticipant.peer(message.object("sender_id")), name = ui.screen.name(who), strings = app.strings
        let modal = app.modals.openAlert(title: name, text: strings("Notification.GroupCall.Incoming", fallback: "Incoming Group Call"), buttons: [
            .init("ok", strings("Call.Accept", fallback: "Accept"), .accent), .init("cancel", strings("Call.Decline", fallback: "Decline")),
        ]) { [weak self] button, _ in if let button { self?.answer(button == "ok") } else { self?.stop() } }
        ringing = (message, modal)
        tones?.play(.ringing)
        notifier?.show(title: name, body: strings("Notification.GroupCall.Incoming", fallback: "Incoming Group Call"), accept: strings("Call.Accept", fallback: "Accept"),
                       decline: strings("Call.Decline", fallback: "Decline"), image: nil)
        let work = DispatchWorkItem { [weak self] in self?.stop() }
        end = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 90, execute: work)
        LoomTransaction.flush()
    }

    private func answer(_ accepts: Bool) {
        guard let message = ringing?.message else { return }
        stop()
        if accepts { ui.joinConference(message) } else if ui.controller.isAllowed {
            ui.send(TDObject("declineGroupCallInvitation", ["chat_id": message.int("chat_id") ?? 0, "message_id": message.int("id") ?? 0])) { _ in }
        }
    }

    private func stop() {
        end?.cancel()
        end = nil
        tones?.play(nil)
        notifier?.hide()
        let modal = ringing?.modal
        ringing = nil
        modal?.finish(nil)
        LoomTransaction.flush()
    }
}

extension GroupCallUI {
    private func join(_ source: ConferenceSource, then: (() -> Void)? = nil) {
        guard controller.isAllowed else { print("alkugram: calls open in demo mode only for shots"); return }
        controller.setOwnId(app.account.store.myId ?? 0)
        free(0) { self.controller.join(source, then: then) }
    }

    /// An invitation in a chat or in the list of calls: a click joins, as on the Mac.
    func joinConference(_ message: TDObject) {
        guard let chat = message.int("chat_id"), let id = message.int("id") else { return }
        join(.message(chatId: chat, messageId: id, call: message.object("content")?.int("unique_id") ?? 0))
    }

    /// A t.me/call link: who is there; the button joins.
    func openConference(link: String) {
        send(TDObject("getGroupCallParticipants", ["input_group_call": ["@type": "inputGroupCallLink", "link": link], "limit": 100])) { [weak self] answer in
            guard let self else { return }
            guard answer.type == "groupCallParticipants" else { self.app.modals.toast(Self.explain(answer.string("message") ?? "", self.strings)); return }
            let ids = answer.objects("participant_ids").map { GroupParticipant.peer($0) }
            let left = max(0, Int(answer.int("total_count") ?? 0) - ids.count)
            self.app.modals.open("calls.joinconference", state: [
                "hasInviter": .bool(true), "names": .list((ids.map { self.screen.name($0, short: true) } + Array(repeating: "", count: left)).map(Value.string)),
                "avatars": .list(ids.prefix(3).map { .string(self.screen.avatar($0, size: 36)) }),
            ], libraries: ["calls", "ui"], implement: { [weak self] libraries in
                libraries.implementAction("calls.joinConference") { _, call in self?.join(.link(link)); call.reply() }
            }) { _ in }
            LoomTransaction.flush()
        }
    }

    /// Create New Call: the people to call, or a link to send.
    func newConference() {
        let limit = app.account.store.options["group_call_participant_count_max"].flatMap { TDObject(["v": $0]).int("v") }.map { Int($0) } ?? 10
        var request = PeerPickerRequest(title: strings("Call.GroupCall", fallback: "Group Call"), ok: strings("RecentCalls.NewCall.OK", fallback: "Call"), source: .contacts, kinds: .users, limit: max(1, limit - 1))
        request.excluded = [app.account.store.myId ?? 0]
        request.actions = [.init(title: strings("RecentCalls.NewCallLink", fallback: "New Call Link"), icon: "icon.fastCopyLink") { [weak self] in self?.newLink() }]
        app.pickers.open(request) { [weak self] people in
            guard let people, !people.isEmpty else { return }
            self?.join(.new) { self?.call(people) }
        }
    }

    private func call(_ people: [Int64]) {
        controller.invite(people) { [weak self] answer in
            guard let self else { return }
            let key: (String, String)
            switch answer.type {
            case "inviteGroupCallParticipantResultUserPrivacyRestricted": key = ("AlkuGram.Conference.Restricted", "Someone's privacy settings don't allow calling them. Send them the link.")
            case "inviteGroupCallParticipantResultUserWasBanned": key = ("AlkuGram.Conference.Banned", "Only who made the call can call someone back who was removed.")
            default: return
            }
            self.modals.toast(self.strings(key.0, fallback: key.1))
            LoomTransaction.flush()
        }
    }

    private func newLink() {
        guard controller.isAllowed else { return }
        send(TDObject("createGroupCall", ["join_parameters": NSNull()])) { [weak self] answer in
            guard let self else { return }
            guard answer.type == "groupCallInfo", let id = answer.int("group_call_id") else { self.tell(.refused(answer.string("message") ?? "")); return }
            self.send(TDObject("getGroupCall", ["group_call_id": id])) { [weak self] call in
                guard let self, let link = call.string("invite_link"), !link.isEmpty else { return }
                self.openLinkModal(link, id: id, owned: call.bool("is_owned"))
            }
        }
    }

    /// `shareMode`: from the call itself, in its window, without the offer to join.
    func openLinkModal(_ link: String, id: Int64, owned: Bool, shareMode: Bool = false) {
        (shareMode ? modals : app.modals).open("calls.groupinvitelink", state: ["link": .string(link), "shareMode": .bool(shareMode), "canRevoke": .bool(owned)], libraries: ["groupCallInviteLink", "ui"], implement: { [weak self] libraries in
            func action(_ name: String, _ body: @escaping (GroupCallUI, [Value]) -> Void) {
                libraries.implementAction("groupCallInviteLink." + name) { [weak self] args, call in if let self { body(self, args) }; call.reply() }
            }
            var current = link
            action("copy") { me, args in me.app.actions.copy(args.first?.text ?? "") }
            action("share") { me, args in me.app.actions.shareLink(args.first?.text ?? "") }
            action("join") { me, _ in me.join(.link(current)) }
            libraries.implementAction("groupCallInviteLink.revoke") { [weak self] args, call in
                let event = args.first?.text ?? ""
                self?.send(TDObject("revokeGroupCallInviteLink", ["group_call_id": id])) { [weak self] answer in
                    guard answer.type == "ok" else { call.send(event, [.string("failed"), .null]); return }
                    self?.send(TDObject("getGroupCall", ["group_call_id": id])) { answer in
                        current = answer.string("invite_link") ?? current
                        call.send(event, [.string("revoked"), .string(current)])
                    }
                }
                call.reply()
            }
        }) { _ in }
        LoomTransaction.flush()
    }

    func inviteToConference(_ state: GroupCallState) {
        var request = PeerPickerRequest(title: strings("VoiceChat.Invite.Conference.Title", fallback: "Invite Members"), ok: strings("VoiceChat.Invite.Invite"), source: .contacts, kinds: .users, limit: 0)
        request.excluded = Set(state.participants.map(\.peerId) + state.keyHolders + [app.account.store.myId ?? 0])
        if !state.info.link.isEmpty {
            request.actions = [.init(title: strings("VoiceChat.Invite.CopyInviteLink"), icon: "icon.fastCopyLink") { [weak self] in
                guard let self, let link = self.controller.state?.info.link else { return }
                self.app.actions.copy(link)
                self.modals.toast(self.strings("Share.Link.Copied"))
            }]
        }
        pickers.open(request) { [weak self] people in if let people, !people.isEmpty { self?.call(people) } }
    }
}

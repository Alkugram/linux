import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import TDClient

/// What the profile, the stranger's bar, the contact list and the composer do with a person, group or channel: each asks
/// as the Mac does, sends the request of Account+Peers.swift and says when TDLib refuses.
final class PeerActions {
    private let app: AppContext
    private var strings: Strings { app.strings }
    /// The profile's column, after its data changed on the server (the full info is read again).
    var onChanged: (Int64) -> Void = { _ in }
    /// The chat left the lists.
    var onRemoved: (Int64) -> Void = { _ in }

    init(_ app: AppContext) {
        self.app = app
        app.pane.onJoin = { [weak self] in self?.join($0) }
        app.pane.panels.onBar = { [weak self] in self?.bar($0, $1) }
        app.onAccountChange { type in
            if type == "updateChatActionBar" { app.pane.update(); app.pane.onLayout?() }
        }
    }

    /// Runs a change; false when TDLib refused (a toast says why).
    @MainActor
    @discardableResult
    private func change(_ body: () async throws -> Void) async -> Bool {
        do { try await body(); return true } catch {
            print("alkugram: peers: \(error)")
            if (error as? TDError)?.message == "CHANNELS_TOO_MUCH", let inactiveChats { inactiveChats.open() } else { app.modals.toast(peerError(error, strings)) }
            return false
        }
    }

    private func name(_ id: Int64) -> String {
        if let user = app.account.store.users[id] { return user.firstName.isEmpty ? user.name : user.firstName }
        return app.account.store.chats[id]?.title ?? ""
    }

    // MARK: - Opening

    func openPerson(_ id: Int64) {
        let over = navigator.opensOver
        Task { @MainActor in
            if let chat = await app.account.privateChat(id) { alkugram.openChat(chat, over: over) } else { app.modals.toast(strings("UnknownError")) }
        }
    }

    // MARK: - Joining

    func join(_ chat: Int64) {
        Task { @MainActor in
            await change {
                switch try await app.account.join(chat) {
                case .joined: onChanged(chat)
                case .requested: app.modals.toast(strings("RequestJoin.Sent", fallback: "Join request sent"))
                case let .guarded(bot, query): if let webApps { Task { @MainActor in await webApps.openGuard(bot: bot, query: query) } }
                case .declined: app.modals.toast(strings("UnknownError"))
                }
            }
        }
    }

    // MARK: - Blocking

    /// The profile's Block User: a plain question.
    func block(_ peer: Int64) {
        Task { @MainActor in
            guard await app.modals.confirm(title: strings("PeerInfo.Block.Header", fallback: "Block User"),
                                           text: strings("PeerInfo.Block.Text", fallback: "Do you want to block %@ from messaging and calling you on Telegram?").replacingFirst("%@", with: name(peer)),
                                           ok: strings("PeerInfo.Block.OK", fallback: "Block"), destructive: true) else { return }
            if await change({ try await app.account.setBlocked(peer, true) }) { onChanged(peer) }
        }
    }

    func unblock(_ peer: Int64) {
        Task { @MainActor in if await change({ try await app.account.setBlocked(peer, false) }) { onChanged(peer) } }
    }

    /// The bar's Block: also reports and deletes the chat, both ticked at first (ModalOptionSetController).
    private func blockStranger(_ chat: Int64) {
        guard let user = app.account.store.chats[chat]?.userId else { return }
        Task { @MainActor in
            let answer = await app.modals.alert(
                title: strings("BlockContact.Options.Title", fallback: "Manage User"),
                text: strings("BlockContact.Title", fallback: "Do you want to block %@ from messaging and calling you on Telegram?").replacingFirst("%@", with: name(user)),
                options: [(strings("BlockContact.Options.Report", fallback: "Report Spam"), true), (strings("BlockContact.Options.DeleteChat", fallback: "Delete this Chat"), true)],
                buttons: [.init("block", strings("BlockContact.Options.Action", fallback: "Block %@").replacingFirst("%@", with: name(user)), .red), .init("cancel", strings("Modal.Cancel", fallback: "Cancel"))])
            guard answer.button == "block", answer.options.count == 2 else { return }
            await change {
                try await app.account.setBlocked(user, true)
                if answer.options[0] { _ = try await app.account.report(chat) }
                if answer.options[1] { try await app.account.removeChat(chat); onRemoved(chat) }
            }
            onChanged(user)
        }
    }

    /// Report Spam in the bar: reports, then leaves or deletes the chat, and blocks a person.
    private func reportSpam(_ chat: Int64) {
        let summary = app.account.store.chats[chat], user = summary?.userId
        let key = user != nil ? "Chat.Confirm.ReportSpamUser" : summary?.raw.object("type")?.bool("is_channel") == true ? "Chat.Confirm.ReportSpam.Channel" : "Chat.Confirm.ReportSpam.Group"
        Task { @MainActor in
            guard await app.modals.confirm(title: strings("Chat.Confirm.ReportSpam.Header", fallback: "Report Spam"), text: strings(key),
                                           ok: strings("Message.Context.Report", fallback: "Report"), destructive: true) else { return }
            await change {
                _ = try await app.account.report(chat)
                try await app.account.removeChat(chat)
                onRemoved(chat)
                if let user { try await app.account.setBlocked(user, true); onChanged(user) }
            }
        }
    }

    private func bar(_ button: String, _ chat: Int64) {
        let user = app.account.store.chats[chat]?.userId
        switch button {
        case "add": if let user { contactsHost?.edit(user) }
        case "block": blockStranger(chat)
        case "blockBot":
            Task { @MainActor in
                let title = strings("Chat.Controller.BlockBot", fallback: "Block Bot")
                guard let user, await app.modals.confirm(title: title, text: strings("BlockContact.Title").replacingFirst("%@", with: name(user)), ok: title, destructive: true) else { return }
                if await change({ try await app.account.setBlocked(user, true) }) { onChanged(user) }
            }
        case "report": reportSpam(chat)
        case "unarchive": Task { @MainActor in await change { try await app.account.unarchive(chat) } }
        case "share":
            Task { @MainActor in
                guard let user, await app.modals.confirm(text: strings("PeerInfo.Confirm.ShareInfo", fallback: "Are you sure you want to share your phone number with \"%@\"?").replacingFirst("%@", with: name(user))) else { return }
                await change { try await app.account.sharePhone(user) }
            }
        case "requested":
            guard let bar = app.account.store.chats[chat]?.raw.object("action_bar") else { return }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: strings.language)
            (formatter.dateStyle, formatter.timeStyle) = (.medium, .short)
            app.modals.info(text: strings.filled("Chat.InviteRequestInfo", [bar.string("title") ?? "", formatter.string(from: Date(timeIntervalSince1970: TimeInterval(bar.int("request_date") ?? 0)))],
                                                      fallback: "You received this message because you requested to join %1$@ on %2$@."))
        case "dismiss": Task { @MainActor in await change { try await app.account.removeActionBar(chat) } }
        default: break
        }
    }
}
private(set) var peerActions: PeerActions?
func installPeerActions(_ app: AppContext) { peerActions = PeerActions(app) }

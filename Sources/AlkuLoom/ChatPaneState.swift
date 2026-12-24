import AlkuCore
import Foundation
import LoomCore
import TDClient

/// What the composer knows of the chat it writes to beyond the store: full infos (slow mode, boosts), who the user can
/// send as, and slow mode's clock.
public final class ComposerExtras {
    /// supergroupFullInfo by supergroup id.
    var supergroups: [Int64: TDObject] = [:]
    /// When the user may write again, by supergroup id.
    var slowUntil: [Int64: Date] = [:]
    /// chatMessageSenders by chat id.
    var senders: [Int64: [TDObject]] = [:]
    /// userFullInfo by user id: whether gifts are offered beside the field, and what a message costs.
    var users: [Int64: TDObject] = [:]
    /// Users only Premium accounts may write to (`canSendMessageToUser`), while the user has none.
    var premiumOnly: Set<Int64> = [], premiumAsked: Set<Int64> = []
    var ticking = false
    var now: () -> Date = { Date() }
}

extension ChatPaneLibrary {
    /// The messages the user sees in this place.
    func shownMessages() -> [HistoryMessage] {
        guard let chat = writeChatId else { return [] }
        return place == .scheduled ? account.scheduled.items(chat, in: scheduledTopic).map(\.message) : account.history.messages(chat)
    }

    // MARK: What TDLib knows of the chat

    func chatObject(_ id: Int64?) -> ChatSummary? { id.flatMap { account.store.chats[$0] } }

    func supergroupId(_ chat: ChatSummary) -> Int64? {
        let type = chat.raw.object("type")
        return type?.type == "chatTypeSupergroup" ? type?.int("supergroup_id") : nil
    }

    func isBroadcast(_ chat: ChatSummary) -> Bool { chat.raw.object("type")?.bool("is_channel") == true }

    /// The user's member status in a group or channel.
    func memberStatus(_ chat: ChatSummary) -> TDObject? {
        if let id = supergroupId(chat) { return account.store.supergroups[id]?.object("status") }
        return chat.raw.object("type")?.int("basic_group_id").flatMap { account.store.basicGroups[$0]?.object("status") }
    }

    func isAdmin(_ chat: ChatSummary) -> Bool {
        ["chatMemberStatusCreator", "chatMemberStatusAdministrator"].contains(memberStatus(chat)?.type ?? "")
    }

    func isAnonymous(_ chat: ChatSummary) -> Bool {
        let status = memberStatus(chat)
        return status?.bool("is_anonymous") == true || status?.object("rights")?.bool("is_anonymous") == true
    }

    public func permissions(_ chat: ChatSummary) -> SendPermissions {
        SendPermissions(chat: chat.raw.object("permissions"), status: memberStatus(chat), full: supergroupId(chat).flatMap { extras.supergroups[$0] })
    }

    /// The open chat is a channel whose posts may cost Stars.
    public var takesPaidMedia: Bool {
        guard let chat = chatObject(writeChatId), chat.raw.object("type")?.bool("is_channel") == true else { return false }
        return supergroupId(chat).flatMap { extras.supergroups[$0] }?.bool("has_paid_media_allowed") == true
    }

    /// Asks for what the store does not have; reads only.
    public func reloadState() { loadState() }

    func loadState() {
        guard let chat = chatObject(writeChatId) else { return }
        if let id = supergroupId(chat) {
            account.client.send(TDObject("getSupergroupFullInfo", ["supergroup_id": id])) { [weak self] info in
                if info.type == "supergroupFullInfo" { self?.took(supergroup: id, info) }
            }
            if [.send, .topics].contains(composerMode()) {
                account.client.send(TDObject("getChatAvailableMessageSenders", ["chat_id": chat.id])) { [weak self] result in
                    guard let self, result.type == "chatMessageSenders" else { return }
                    self.extras.senders[chat.id] = result.objects("senders")
                    self.publishComposer()
                }
            }
        }
        if let user = chat.userId, chat.type == "chatTypePrivate" {
            account.client.send(TDObject("getUserFullInfo", ["user_id": user])) { [weak self] info in if info.type == "userFullInfo" { self?.took(user: user, info) } }
            if account.store.users[user]?.raw.bool("restricts_new_chats") == true {
                extras.premiumAsked.insert(user)
                account.client.send(TDObject("canSendMessageToUser", ["user_id": user, "only_local": false])) { [weak self] result in
                    guard let self else { return }
                    let was = self.extras.premiumOnly.contains(user)
                    if result.type == "canSendMessageToUserResultUserRestrictsNewChats" { self.extras.premiumOnly.insert(user) } else { self.extras.premiumOnly.remove(user) }
                    if was != self.extras.premiumOnly.contains(user) { self.publishComposer(); self.onLayout?() }
                }
            }
        }
        if chat.raw.bool("has_scheduled_messages"), account.scheduled.items(chat.id).isEmpty { account.loadScheduled(chat.id) }
    }

    private func took(user: Int64, _ info: TDObject) {
        extras.users[user] = info
        guard chatObject(chatId)?.userId == user else { return }
        update()
        publishComposer()
        onLayout?()
    }

    private func took(supergroup id: Int64, _ info: TDObject) {
        extras.supergroups[id] = info
        let left = (info["slow_mode_delay_expires_in"] as? NSNumber)?.doubleValue ?? 0
        extras.slowUntil[id] = left > 0 ? extras.now().addingTimeInterval(left) : nil
        guard let chat = chatObject(writeChatId), supergroupId(chat) == id else { return }
        publishComposer()
        tick()
        refreshComments(after: id)
    }

    /// Takes an update the store does not keep, or that changes the composer (call it after the store has it).
    public func handleState(_ update: TDObject) {
        switch update.type {
        case "updateSupergroupFullInfo":
            if let id = update.int("supergroup_id"), let info = update.object("supergroup_full_info") { took(supergroup: id, info) }
        case "updateUser":
            // The person now takes messages from Premium accounts only, or from everybody again.
            guard let user = update.object("user"), let id = user.int("id"), chatObject(chatId)?.userId == id, user.bool("restricts_new_chats") != extras.premiumAsked.contains(id) else { return }
            if !user.bool("restricts_new_chats") { extras.premiumOnly.remove(id); extras.premiumAsked.remove(id); publishComposer(); onLayout?() } else { loadState() }
        case "updateUserFullInfo":
            if let id = update.int("user_id"), let info = update.object("user_full_info") { took(user: id, info) }
        case "updateChatPermissions", "updateChatMessageSender", "updateChatBlockList", "updateChatDefaultDisableNotification", "updateChatHasScheduledMessages",
             "updateBasicGroup", "updateSupergroup", "updateSecretChat":
            publishComposer()
            onLayout?()
            if update.type == "updateSupergroup", let id = update.object("supergroup")?.int("id") { refreshComments(after: id) }
        case "updateChatLastMessage", "updateNewMessage":
            // A bot's Start gives way to the field with the first message.
            let chat = update.int("chat_id") ?? update.object("message")?.int("chat_id")
            if chat == writeChatId { publishComposer() }
        default: break
        }
    }

    // MARK: Slow mode

    /// Seconds until the user may write to the chat again; nil when they may.
    public var slowModeLeft: Int? {
        guard let chat = chatObject(writeChatId), !isAdmin(chat), let until = supergroupId(chat).flatMap({ extras.slowUntil[$0] }) else { return nil }
        let left = Int(until.timeIntervalSince(extras.now()).rounded(.up))
        return left > 0 ? left : nil
    }

    /// Whether the chat has slow mode for this user: one message at a time, also while nothing is being waited for.
    public var isSlowMode: Bool {
        guard let chat = chatObject(writeChatId), !isAdmin(chat), let id = supergroupId(chat) else { return false }
        return (extras.supergroups[id]?.int("slow_mode_delay") ?? 0) > 0
    }

    static func clock(_ seconds: Int) -> String { "\(seconds / 60):" + String(format: "%02d", seconds % 60) }

    /// "Slow Mode is active. You can send your next message in 0:42."
    public func slowModeText(_ left: Int) -> String {
        strings.filled("Channel.SlowMode.ToolTip", [String(left / 60), String(format: "%02d", left % 60)], fallback: "Slow Mode is active.\nYou can send your next message in %@:%@.")
    }

    private func tick() {
        guard slowModeLeft != nil, !extras.ticking else { return }
        extras.ticking = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            self.extras.ticking = false
            self.publishComposer()
            self.tick()
        }
    }

    // MARK: Sending

    /// The open chat's own defaults: a channel's silent posting.
    var chatSendsSilently: Bool {
        guard let chat = chatObject(writeChatId), isBroadcast(chat) else { return false }
        return chat.raw.bool("default_disable_notification")
    }

    /// Whether the chat takes a kind of content from the user now, slow mode aside (for menus).
    public func takes(_ kind: SendPermissions.Kind) -> Bool {
        if room != nil { return roomTakes(kind) }
        guard let chat = chatObject(writeChatId), chat.type == "chatTypeSupergroup" || chat.type == "chatTypeBasicGroup", !isBroadcast(chat) else { return true }
        return permissions(chat).denial(kind) == nil
    }

    /// Whether the chat's messages may have link previews (can_add_link_previews; administrators always).
    var takesLinkPreviews: Bool {
        guard let chat = chatObject(writeChatId), let permissions = chat.raw.object("permissions"), !isBroadcast(chat),
              chat.type == "chatTypeSupergroup" || chat.type == "chatTypeBasicGroup" else { return true }
        let status = memberStatus(chat)
        if ["chatMemberStatusCreator", "chatMemberStatusAdministrator"].contains(status?.type ?? "") { return true }
        return permissions.bool("can_add_link_previews") != false && status?.object("permissions")?.bool("can_add_link_previews") != false
    }

    /// Why these messages cannot go now, as the user is told; nil: they can.
    public func refusal(_ options: SendOptions, _ batches: [Batch]) -> String? {
        guard let chat = chatObject(writeChatId) else { return nil }
        if room != nil { return roomRefusal(batches) }
        let permissions = permissions(chat)
        if chat.type == "chatTypeSupergroup" || chat.type == "chatTypeBasicGroup", !isBroadcast(chat) {
            for content in batches.joined() {
                let kind = SendPermissions.Kind(content: content["@type"] as? String ?? "")
                if let denial = permissions.denial(kind) { return text(denial, kind) }
            }
        }
        if options.schedule == nil {
            if let left = slowModeLeft { return slowModeText(left) }
            if isSlowMode, batches.count > 1 {
                return batches.allSatisfy({ $0.first?["@type"] as? String == "inputMessageText" })
                    ? strings("SlowMode.TooLong.Error", fallback: "Slow Mode is active. This text is too long to send as one message.")
                    : strings("SlowMode.Multiple.Error", fallback: "Slow Mode is active. You can't send more than one message at once.")
            }
        }
        return nil
    }

    /// Whether the user may send dice to the open chat (Peer.canSendMessage with the dice's rights).
    public var takesDice: Bool { chatId.flatMap { account.store.chats[$0] }.map(canSend) == true && denialText(.other) == nil }

    /// Why the open chat does not take a kind of content; nil when it does.
    public func denialText(_ kind: SendPermissions.Kind) -> String? {
        guard let chat = chatObject(writeChatId), !isBroadcast(chat), supergroupId(chat) != nil || chat.type == "chatTypeBasicGroup" else { return nil }
        return permissions(chat).denial(kind).map { text($0, kind) }
    }

    func text(_ denial: SendPermissions.Denial, _ kind: SendPermissions.Kind) -> String {
        guard case let .until(date) = denial else { return strings(denial.key(kind), fallback: "Sending messages is not allowed in this group.") }
        let formatter = DateFormatter()
        formatter.locale = TimeFormat.locale(language: strings.language)
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return strings.filled(denial.key(kind), [formatter.string(from: date)], fallback: "The admins of this group have restricted you from messaging until %@.")
    }

    /// Slow mode starts with a sent message; the server's own answer corrects it.
    func startSlowMode() {
        guard isSlowMode, let chat = chatObject(writeChatId), let id = supergroupId(chat), let delay = extras.supergroups[id]?.int("slow_mode_delay") else { return }
        extras.slowUntil[id] = extras.now().addingTimeInterval(TimeInterval(delay))
        publishComposer()
        tick()
    }

    // MARK: Who and how

    /// Who the user can send as here, the current one first; empty when there is no choice.
    public var senders: [(sender: SendOptions.Sender, needsPremium: Bool)] {
        guard let id = writeChatId, let list = extras.senders[id], choosesSender(id) else { return [] }
        // Alone, the user is no choice.
        if list.count == 1, list[0].object("sender")?.int("user_id") != nil { return [] }
        let all = list.compactMap { item in SendOptions.Sender(item.object("sender")).map { ($0, item.bool("needs_premium")) } }
        let current = currentSender
        return all.filter { $0.0 == current } + all.filter { $0.0 != current }
    }

    /// Where the Mac offers "send as" (ChatController's sendAsPeers): public groups and those with a channel, and channels
    /// that show their authors' profiles, for their administrators.
    private func choosesSender(_ id: Int64) -> Bool {
        guard let chat = account.store.chats[id], let group = supergroupId(chat).flatMap({ account.store.supergroups[$0] }) else { return false }
        if isBroadcast(chat) { return group.bool("show_message_sender") && isAdmin(chat) }
        return (group.object("usernames")?["active_usernames"] as? [Any])?.isEmpty == false || group.bool("has_linked_chat")
    }

    public var currentSender: SendOptions.Sender? { SendOptions.Sender(chatObject(writeChatId)?.raw.object("message_sender_id")) }

    /// Sends the open chat's messages as someone else from now on.
    public func choose(_ sender: SendOptions.Sender) {
        guard let id = writeChatId, sender != currentSender else { return }
        change(TDObject("setChatMessageSender", ["chat_id": id, "message_sender_id": sender.td]), chat: id, "message_sender_id", sender.td, "updateChatMessageSender")
    }

    /// The bell of a channel you post to: whether posts notify its subscribers. Returns the new state.
    @discardableResult
    public func toggleSilentPosting() -> Bool {
        guard let id = writeChatId else { return false }
        let silent = !chatSendsSilently
        change(TDObject("toggleChatDefaultDisableNotification", ["chat_id": id, "default_disable_notification": silent]), chat: id, "default_disable_notification", silent,
               "updateChatDefaultDisableNotification")
        return silent
    }

    /// Shows a chat's changed field at once and takes it back if TDLib refuses.
    private func change(_ request: TDObject, chat: Int64, _ field: String, _ value: Any, _ update: String) {
        let old = account.store.chats[chat]?.raw[field] ?? NSNull()
        func apply(_ value: Any) {
            account.store.apply(TDObject(update, ["chat_id": chat, field: value]))
            publishComposer()
        }
        apply(value)
        account.client.send(request) { [weak self] result in
            guard result.type == "error" else { return }
            apply(old)
            self?.onNotice?(result.string("message") ?? "")
        }
    }

    /// The private chat's person shows when they are online, so a message can wait for that.
    public var canSendWhenOnline: Bool {
        guard let chat = chatObject(writeChatId), chat.type == "chatTypePrivate", let user = chat.userId, user != account.store.myId, room == nil else { return false }
        return ["userStatusOnline", "userStatusOffline"].contains(account.store.statuses[user]?.type ?? "")
    }

    public var isSavedMessages: Bool { writeChatId != nil && writeChatId == account.store.myId }
    public var isSecret: Bool { chatObject(writeChatId)?.type == "chatTypeSecret" }
    public var hasScheduled: Bool {
        guard let id = writeChatId, place != .scheduled else { return false }
        if let topic = scheduledTopic { return !account.scheduled.items(id, in: topic).isEmpty }
        return !account.scheduled.items(id).isEmpty || chatObject(id)?.raw.bool("has_scheduled_messages") == true
    }

    /// Whether the open chat is only a way to a bot nobody has started.
    func isUnstartedBot(_ chat: ChatSummary) -> Bool {
        guard chat.type == "chatTypePrivate", let user = chat.userId, account.store.users[user]?.type == "userTypeBot" else { return false }
        return chat.lastMessage == nil && account.history.messages(chat.id).isEmpty
    }
}

extension Strings {
    /// A text with its %@ (or %1$@) places filled in order.
    public func filled(_ key: String, _ args: [String], fallback: String) -> String {
        var text = self(key, fallback: fallback)
        for (index, arg) in args.enumerated() {
            if text.contains("%\(index + 1)$@") { text = text.replacingOccurrences(of: "%\(index + 1)$@", with: arg) }
            else if let place = text.range(of: "%@") { text.replaceSubrange(place, with: arg) }
        }
        return text
    }
}

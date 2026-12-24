import AlkuCore
import Foundation
import LoomCore
import LoomUICore
import TDClient

/// What stands around a row's words, by the rules of ChatListRowsLoomLibrary: counts, marks on the picture, the checks,
/// who wrote the message.
extension ChatListLibrary {
    /// badgeText: the whole number, never "145K" (the folders shorten theirs). One unread mention is told by its own mark.
    static func badgeText(unread: Int, mentions: Int, marked: Bool) -> String {
        if unread > 0, mentions == 0 || unread > 1 { return String(unread) }
        return unread == 0 && mentions == 0 && marked ? " " : ""
    }

    /// The marks beside the count: mention, reaction, poll votes.
    func marksCount(_ chat: ChatSummary) -> Int {
        [chat.unreadMentionCount > 0, chat.unreadReactionCount > 0, (chat.raw.int("unread_poll_vote_count") ?? 0) > 0].filter { $0 }.count
    }

    private func supergroup(_ chat: ChatSummary) -> TDObject? {
        chat.raw.object("type")?.int("supergroup_id").flatMap { account.store.supergroups[$0] }
    }

    static func isChannel(_ chat: ChatSummary) -> Bool { chat.raw.object("type")?.bool("is_channel") ?? false }

    /// A forum's picture has round corners instead of being a circle.
    func listAvatar(_ chat: ChatSummary) -> String {
        let name = avatars.name(for: chat)
        return isForum(chat) || supergroup(chat)?.bool("is_direct_messages_group") == true ? name.replacingFirst(":50:", with: ":50f:") : name
    }

    /// Whether a draft shows: not in a channel or group that takes nothing from the user.
    func canWrite(_ chat: ChatSummary) -> Bool {
        guard let group = supergroup(chat) else { return true }
        let status = group.object("status")
        if Self.isChannel(chat) {
            return status?.type == "chatMemberStatusCreator" || status?.type == "chatMemberStatusAdministrator" && status?.object("rights")?.bool("can_post_messages") == true
        }
        return SendPermissions(chat: chat.raw.object("permissions"), status: status).canSendSomething
    }

    func fillMarks(_ fields: inout [String: Value], _ chat: ChatSummary, pinned: Bool, live: Bool) {
        let store = account.store, group = supergroup(chat), video = store.videoChats[chat.id]
        // The Mac knows of an active video chat for supergroups and channels.
        fields["call"] = .bool(!live && group != nil && (video?.int("group_call_id") ?? 0) != 0 && video?.bool("has_participants") == true)
        fields["live"] = .bool(live)
        if live { fields["liveTop"] = .double(60 - floor(Self.liveHeight * 0.7)) }
        // A channel paid for by the month.
        let status = group?.object("status")
        fields["star"] = .bool(status?.type == "chatMemberStatusMember" && (status?.int("member_until_date") ?? 0) > 0)
        fields["poll"] = .bool((chat.raw.int("unread_poll_vote_count") ?? 0) > 0)
        // "Open" on a bot with a Mini App, while nothing is unread.
        if !isCompact, chat.type == "chatTypePrivate", chat.unreadCount == 0, onMiniApp != nil, let user = chat.userId.flatMap({ store.users[$0] }),
           user.raw.object("type")?.bool("has_main_web_app") == true {
            let text = strings("ChatList.OpenMiniApp", fallback: "OPEN"), width = Double(ChatPaneLibrary.width(text, Self.openFont)), height = 24.0
            fields["miniApp"] = .bool(true)
            fields["miniAppTextWidth"] = .double(width)
            fields["miniAppButton"] = .record(["text": .string(text), "width": .double(width + 16), "height": .double(height), "top": .double(floor(70 - 10 - 7 - height / 2)),
                                               "trailing": .double(10 + (pinned ? 15 + 5 : 0))])
        }
    }

    static let liveHeight = 18.0
    static let openFont = LoomShapedFont.systemFont(ofSize: 13, weight: .medium)

    /// outgoingState: nothing under a draft, for received messages and in Saved Messages; a channel's own posts and messages
    /// to bots are read at once.
    func outgoingState(_ chat: ChatSummary, _ message: TDObject) -> String {
        guard message.bool("is_outgoing"), chat.id != account.store.myId else { return "" }
        switch message.object("sending_state")?.type {
        case "messageSendingStatePending": return "icon.chatListSending"
        case "messageSendingStateFailed": return "icon.chatListFailed"
        default: break
        }
        let user = chat.userId.flatMap { account.store.users[$0] }
        let isBot = user?.type == "userTypeBot" && user?.raw.bool("is_support") != true
        return Self.isChannel(chat) || isBot || (message.int("id") ?? 0) <= chat.lastReadOutboxId ? "icon.chatListRead" : "icon.chatListSent"
    }

    /// chatListText for messages, with AlkuGram's hidden ones opened or left out.
    func previewText(_ chat: ChatSummary, _ messages: [TDObject]) -> [Value] {
        CustomEmoji.styledSpans(MessagePreview.words(messages, isPrivate: chat.userId != nil, reveal: HiddenMessages.preview))
    }

    static func plain(_ spans: [Value]) -> String {
        spans.map { if case .record(let span) = $0 { return span["text"]?.asString ?? "" } else { return "" } }.joined()
    }

    /// "Sender › Topic": the sender has at most half of what the badges leave, the topic the rest.
    func nameLimits(name: String, hasAvatar: Bool, badge: String, marks: Int, state: String) -> (sender: Double, topic: Double) {
        var used = 50.0 + Double(marks) * 24
        if !badge.isEmpty { used += Self.badgeWidth(badge) + 5 }
        used += state == "icon.chatListRead" ? 20 : state == "icon.chatListSent" || state == "icon.chatListSending" ? 12 : 0
        let room = max(200, Double(rowWidth())) - 27 - used, limit = room / 2 - 20
        return (limit, max(0, room - min(limit, Double(ChatPaneLibrary.width(name, Self.senderFont))) - 20))
    }

    /// The line groups show above the message (ChatListMessageSender): the whole name after a small picture of them; "You"
    /// has none. `compact`: the first name alone, in a community's row.
    func senderSpans(_ chat: ChatSummary, _ message: TDObject, compact: Bool = false) -> [Value] {
        guard chat.type == "chatTypeBasicGroup" || chat.type == "chatTypeSupergroup" && !Self.isChannel(chat), !ServiceText.isService(message) else { return [] }
        func spans(_ name: String, _ avatar: String?) -> [Value] {
            guard let avatar else { return [.record(["text": .string(ColorEmoji.drawn(name))])] }
            return [.record(["text": .string("🤡"), "emoji": .string(CustomEmoji.senderPrefix + avatar)]), .record(["text": .string(" \u{2009}" + ColorEmoji.drawn(name))])]
        }
        // Brought from another app: who wrote it there.
        if let imported = message.object("import_info") {
            guard let name = imported.string("sender_name"), !name.isEmpty else { return [] }
            return spans(name, avatars.name(letters: name, size: Self.senderPicture))
        }
        if message.bool("is_outgoing") { return spans(strings("ChatList.You"), nil) }
        let store = account.store
        guard let sender = message.object("sender_id") else { return [] }
        if let id = sender.int("user_id"), let user = store.users[id] {
            var name = compact && !user.firstName.isEmpty ? user.firstName : user.name
            if name.isEmpty || user.type == "userTypeDeleted" { name = strings("Peer.DeletedUser", fallback: "Deleted Account") }
            return spans(name, avatars.name(forUser: user, id: id, size: Self.senderPicture))
        }
        if let id = sender.int("chat_id"), let chat = store.chats[id] { return spans(chat.title, avatars.name(for: chat, size: Self.senderPicture)) }
        return []
    }

    static let senderPicture = 17
}

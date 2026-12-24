import AlkuCore
import Foundation
import LoomCore
import TDClient

extension Avatars {
    /// The picture of a topic outside forums: who it is with.
    func name(for topic: TopicSummary, _ store: Store, size: Int) -> String {
        switch topic.peer {
        case .none: return ""
        case .user(let id): return name(forUser: store.users[id], id: id, size: size)
        case .chat(let id): return store.chats[id].map { name(for: $0, size: size) } ?? name(letters: "?", size: size)
        case .myNotes: return "avatar:notes:\(size)"
        case .hiddenAuthor: return "avatar:hidden:\(size)"
        }
    }
}

/// Rows of the forum sidebar (forum.sidebar.rows.loom), which reads the chat list's row fields.
extension ChatListLibrary {
    /// A topic's name, or the name of the one it is with.
    public func title(_ topic: TopicSummary) -> String {
        switch topic.peer {
        case .none: return topic.name
        case .user(let id): return account.store.users[id]?.name ?? ""
        case .chat(let id): return account.store.chats[id]?.title ?? ""
        case .myNotes: return strings("ChatList.MyNotes", fallback: "My Notes")
        case .hiddenAuthor: return strings("ChatList.AuthorHidden", fallback: "Author Hidden")
        }
    }

    func topicRecord(_ topic: TopicSummary, key: String, next: String) -> Value {
        let store = account.store, isForum = topic.peer == .none, muted = isForum && account.topics.isMuted(topic)
        var fields = plainRow(key, next)
        let title = title(topic)
        fields["title"] = .string(ColorEmoji.drawn(title))
        fields["avatar"] = .string(avatars.name(for: topic, account.store, size: 50))
        fields["topicIcon"] = .string(isForum ? TopicIcons.spec(topic) : "")
        // ChatListLoomRows: a topic's text starts where its smaller icon leaves off.
        fields["inset"] = .double(isForum ? 50 : 70)
        fields["pinned"] = .bool(topic.isPinned)
        fields["muted"] = .bool(muted)
        fields["badgeMuted"] = .bool(muted)
        fields["closed"] = .bool(topic.isClosed)
        if case let .user(id) = topic.peer, let user = store.users[id] {
            fields["online"] = .bool(user.statusType == "userStatusOnline" && user.type != "userTypeBot")
            let marks = PeerMarks(id, store)
            fields["status"] = .string(marks.mark)
            fields["statusWidth"] = .int(marks.width)
            fields["mark"] = .string(marks.badge)
        }
        let badge = Self.badgeText(unread: topic.unread, mentions: topic.mentions, marked: topic.isMarkedUnread)
        fields["badge"] = .string(badge)
        fields["badgeWidth"] = .double(Self.badgeWidth(badge))
        fields["mention"] = .bool(topic.mentions > 0)
        fields["reaction"] = .bool(topic.reactions > 0)
        fields["label"] = .string(badge.trimmingCharacters(in: .whitespaces).isEmpty ? title : "\(title), \(badge)")
        if let activity = topicActivity?(topic) {
            fields["typing"] = .string("a\(activity.animation.rawValue)")
            fields["activity"] = activityRecord(activity)
        }
        fill(&fields, topic.lastMessage, draft: ChatDraft(topic.draft).text, readOutbox: topic.readOutbox, sender: topic.peer != .myNotes)
        if case .savedMessages = topic.topic { fields["state"] = .string(""); fields["sender"] = .list([]) }
        return .record(fields)
    }

    /// The first row: the whole chat, with the latest of its topics' messages.
    func allTopicsRecord(_ chatId: Int64, key: String, next: String) -> Value {
        guard let chat = account.store.chats[chatId] else { return .record(plainRow(key, next)) }
        var fields = plainRow(key, next)
        let title = account.topics.kind(chatId) == .directMessages ? chat.title : strings("Chat.Sidebar.AllMessages", fallback: "All Messages")
        fields["title"] = .string(ColorEmoji.drawn(title))
        fields["label"] = .string(title)
        fields["avatar"] = .string(avatars.name(for: chat))
        let latest = account.topics.topics(chatId).compactMap(\.lastMessage).max { TopicStore.order($0) < TopicStore.order($1) }
        fill(&fields, latest ?? chat.lastMessage, draft: "", readOutbox: chat.lastReadOutboxId, sender: chatId != account.store.myId)
        if chatId == account.store.myId { fields["state"] = .string("") }
        return .record(fields)
    }

    /// A message found by the sidebar's search, in its topic.
    func foundRecord(_ message: TDObject, topic: TopicSummary?, key: String, next: String) -> Value {
        var fields = plainRow(key, next)
        let title = topic.map(title) ?? account.store.chats[message.int("chat_id") ?? 0]?.title ?? ""
        fields["title"] = .string(ColorEmoji.drawn(title))
        fields["label"] = .string(title)
        fields["topicIcon"] = .string(topic.map { $0.peer == .none ? TopicIcons.spec($0) : "" } ?? "")
        if let topic, topic.peer != .none { fields["avatar"] = .string(avatars.name(for: topic, account.store, size: 50)) } else if topic == nil, let chat = account.store.chats[message.int("chat_id") ?? 0] { fields["avatar"] = .string(avatars.name(for: chat)) }
        fields["inset"] = .double(topic?.peer == TopicSummary.Peer.none ? 50 : 70)
        fill(&fields, message, draft: "", readOutbox: 0, sender: true)
        fields["state"] = .string("")
        return .record(fields)
    }

    private func fill(_ fields: inout [String: Value], _ message: TDObject?, draft: String, readOutbox: Int64, sender: Bool) {
        fields["date"] = .string(message.map { Self.formatDate(Int($0.int("date") ?? 0), now: now()) } ?? "")
        let draft = draft.replacingOccurrences(of: "\n", with: " ")
        if !draft.isEmpty {
            fields["dateContext"] = .record(["hasDraft": .bool(true), "psaType": .null, "sponsored": .bool(false)])
            fields["text"] = .list([.record(["text": .string(strings("ChatList.Draft") + " "), "color": .string("red")]), .record(["text": .string(draft)])])
            return
        }
        guard let message, let chat = account.store.chats[message.int("chat_id") ?? 0] else { return }
        fields["text"] = .list(previewText(chat, [message]))
        // A topic's row names its sender without a picture.
        if sender { let spans = senderSpans(chat, message); fields["sender"] = .list(spans.count > 1 ? [.record(["text": .string(String(Self.plain(spans).dropFirst(3)))])] : spans) }
        guard message.bool("is_outgoing") else { return }
        switch message.object("sending_state")?.type {
        case "messageSendingStatePending": fields["state"] = .string("icon.chatListSending")
        case "messageSendingStateFailed": fields["state"] = .string("icon.chatListFailed")
        default: fields["state"] = .string((message.int("id") ?? 0) <= readOutbox ? "icon.chatListRead" : "icon.chatListSent")
        }
    }

    private func plainRow(_ key: String, _ next: String) -> [String: Value] {
        ["id": .string(key), "kind": .string("chat"), "next": .string(next), "peerId": .string(""), "avatar": .string(""), "inset": .double(70),
         "titleColor": .string("text"), "pinned": .bool(false), "muted": .bool(false), "badgeMuted": .bool(false), "secret": .bool(false),
         "date": .string(""), "dateContext": .null, "status": .string(""), "statusWidth": .int(16), "mark": .string(""), "state": .string(""),
         "typing": .string(""), "ring": .string(""), "topic": .string(""), "topicIcon": .string(""), "mediaPreviews": .list([]),
         "timer": .string(""), "activity": .record([:]), "online": .bool(false), "badge": .string(""), "badgeWidth": .double(0),
         "mention": .bool(false), "reaction": .bool(false), "closed": .bool(false), "text": .list([]), "sender": .list([]), "label": .string("")]
    }
}

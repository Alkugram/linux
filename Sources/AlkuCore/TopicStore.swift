import Foundation
import TDClient

/// One row of a chat's topics: a forum's topic, a person writing to a channel (channel direct messages), or a chat
/// whose messages were saved (Saved Messages).
public struct TopicSummary {
    public enum Peer: Equatable {
        case none, user(Int64), chat(Int64)
        /// Saved Messages: the user's own notes, and messages whose authors are hidden.
        case myNotes, hiddenAuthor
    }

    public var chatId: Int64
    public var topic: SendOptions.Topic
    /// A forum topic's name and icon (`emoji` 0: its first letter on `color`).
    public var name = ""
    public var color = 0
    public var emoji: Int64 = 0
    public var isGeneral = false
    /// Created by the user.
    public var isOutgoing = false
    /// The user or chat that created it.
    public var creator: Int64 = 0
    public var isClosed = false
    public var isHidden = false
    /// Who the topic is with, outside forums.
    public var peer = Peer.none

    public var order: Int64 = 0
    public var isPinned = false
    public var unread = 0
    public var isMarkedUnread = false
    public var readInbox: Int64 = 0
    public var readOutbox: Int64 = 0
    public var mentions = 0
    public var reactions = 0
    public var canSendUnpaid = false
    public var lastMessage: TDObject?
    public var draft: TDObject?
    public var notifications: TDObject?

    public init(chatId: Int64, topic: SendOptions.Topic) {
        self.chatId = chatId
        self.topic = topic
    }

    /// A forum topic's own mute, or nil when it follows the chat's.
    public var ownMute: Bool? {
        guard let notifications, !notifications.bool("use_default_mute_for") else { return nil }
        return (notifications.int("mute_for") ?? 0) > 0
    }

    mutating func take(info: TDObject) {
        name = info.string("name") ?? name
        color = Int(info.object("icon")?.int("color") ?? 0)
        emoji = info.object("icon")?.int("custom_emoji_id") ?? 0
        isGeneral = info.bool("is_general")
        isOutgoing = info.bool("is_outgoing")
        creator = info.object("creator_id").flatMap { $0.int("user_id") ?? $0.int("chat_id") } ?? 0
        isClosed = info.bool("is_closed")
        isHidden = info.bool("is_hidden")
    }
}

/// The topics of forums, of channels' direct messages and of Saved Messages, as TDLib gives them. A forum's list is
/// asked for page by page and kept up to date from messages and `updateForumTopic` (which tells everything but the
/// unread count and the last message); the other two come as updates once `load` asked for them.
public final class TopicStore {
    unowned let client: TDClient
    unowned let store: Store
    private var lists: [Int64: [SendOptions.Topic: TopicSummary]] = [:]
    /// Forum topics known by name only (`updateForumTopicInfo`, or asked for by `name`).
    private var infos: [Int64: [Int: TDObject]] = [:]
    private var asked: Set<String> = []
    /// Where each forum's next page starts, and the lists that have come to their end.
    private var offsets: [Int64: (date: Int64, message: Int64, topic: Int64)] = [:]
    private var opened: Set<Int64> = []
    private var ended: Set<Int64> = []
    private var loading: Set<Int64> = []
    /// The order of pinned forum topics is only told by the list.
    private var pinnedOrder: [Int64: [SendOptions.Topic]] = [:]
    private var stale: Set<String> = []
    private var previewed: Set<Int64> = []
    private var previews: [TDObject] = []
    /// Tags of Saved Messages (`savedMessagesTags`): of all of them (0) or of one topic.
    public private(set) var tags: [Int64: [TDObject]] = [:]
    /// Told the chat whose topics changed (Saved Messages: the user's own id).
    private var handlers: [(Int64) -> Void] = []
    /// How long to gather changes before asking for a topic again (tests: 0).
    public var refreshDelay = 0.6

    public init(client: TDClient, store: Store) {
        self.client = client
        self.store = store
    }

    public func onChange(_ body: @escaping (Int64) -> Void) { handlers.append(body) }
    private func changed(_ chat: Int64) { for body in handlers { body(chat) } }

    /// The name the user gave a tag of Saved Messages, "" for none. `key`: MessageReactions' name of the reaction.
    public func tagLabel(_ key: String) -> String {
        tags[0]?.first { tag in
            let type = tag.object("tag")
            return (type?.int("custom_emoji_id").map { "custom:\($0)" } ?? type?.string("emoji")) == key
        }?.string("label") ?? ""
    }

    // MARK: What is known

    public enum Kind: Equatable { case forum, directMessages, saved }

    /// The kind of topics a chat has: a forum, a channel's direct messages the user answers for, or Saved Messages.
    public func kind(_ chatId: Int64) -> Kind? {
        if chatId == store.myId { return .saved }
        guard let type = store.chats[chatId]?.raw.object("type"), type.type == "chatTypeSupergroup",
              let group = store.supergroups[type.int("supergroup_id") ?? 0] else { return nil }
        if group.bool("is_forum") { return .forum }
        return group.bool("is_administered_direct_messages_group") ? .directMessages : nil
    }

    /// Who created a forum's topic; 0 when it is not known.
    public func creator(_ chatId: Int64, _ topic: SendOptions.Topic) -> Int64 { lists[chatId]?[topic]?.creator ?? 0 }

    /// A chat's topics, pinned ones first, then the latest.
    public func topics(_ chatId: Int64) -> [TopicSummary] {
        let pins = pinnedOrder[chatId] ?? []
        func place(_ t: TopicSummary) -> Int { pins.firstIndex(of: t.topic) ?? -1 }
        return shown(chatId).filter { $0.order != 0 || $0.isPinned }.sorted { a, b in
            if a.isPinned != b.isPinned { return a.isPinned }
            if a.isPinned, place(a) != place(b) { return place(a) < place(b) }
            return a.order != b.order ? a.order > b.order : "\(a.topic)" > "\(b.topic)"
        }
    }

    /// Without what was saved from hidden chats (TDVeil).
    private func shown(_ chatId: Int64) -> [TopicSummary] {
        (lists[chatId] ?? [:]).values.filter { topic in
            switch topic.peer {
            case let .chat(id), let .user(id): return !client.veil.conceals(id)
            default: return true
            }
        }
    }

    /// The same by their last messages alone, for the chat list.
    public func latest(_ chatId: Int64) -> [TopicSummary] {
        shown(chatId).filter { $0.order != 0 && !$0.isHidden }.sorted { $0.order != $1.order ? $0.order > $1.order : "\($0.topic)" > "\($1.topic)" }
    }

    public func topic(_ chatId: Int64, _ topic: SendOptions.Topic) -> TopicSummary? {
        if let found = lists[chatId]?[topic] { return found }
        guard case let .forum(id) = topic, let info = infos[chatId]?[id] else { return nil }
        var summary = TopicSummary(chatId: chatId, topic: topic)
        summary.take(info: info)
        return summary
    }

    /// A forum topic by id, asked for once when nobody has told of it yet (`onChange` follows).
    public func forumTopic(_ chatId: Int64, _ id: Int) -> TopicSummary? {
        if let known = topic(chatId, .forum(id)) { return known }
        if asked.insert("\(chatId) \(id)").inserted { refresh(chatId, id) }
        return nil
    }

    /// Runs `body` once a forum topic and its settings are known: at once, or when the server has told of it.
    public func whenKnown(_ chatId: Int64, _ id: Int, _ body: @escaping () -> Void) {
        if lists[chatId]?[.forum(id)] != nil { return body() }
        client.send(TDObject("getForumTopic", ["chat_id": chatId, "forum_topic_id": id])) { [weak self] topic in
            if topic.type == "forumTopic" { self?.insert(topic, chatId) }
            body()
        }
    }

    public func hasMore(_ chatId: Int64) -> Bool { !ended.contains(chatId) }
    public func isLoading(_ chatId: Int64) -> Bool { loading.contains(chatId) }
    public func isMuted(_ topic: TopicSummary) -> Bool { topic.ownMute ?? store.chats[topic.chatId]?.muted ?? false }

    // MARK: Loading

    static let page = 50

    /// The first page of a chat's topics, once; Saved Messages' tags with it.
    @MainActor public func open(_ chatId: Int64) async {
        guard opened.insert(chatId).inserted else { return }
        await loadMore(chatId)
    }

    /// A few of a chat's topics for its row in the chat list, asked for once, one chat after another.
    public func preview(_ chatId: Int64) {
        guard previewed.insert(chatId).inserted, !opened.contains(chatId), let kind = kind(chatId) else { return }
        previews.append(kind == .forum ? TDObject("getForumTopics", ["chat_id": chatId, "query": "", "offset_date": 0, "offset_message_id": 0, "offset_forum_topic_id": 0, "limit": 5])
                                       : TDObject("loadDirectMessagesChatTopics", ["chat_id": chatId, "limit": 5]))
        if previews.count == 1 { nextPreview() }
    }
    private func nextPreview() {
        guard let request = previews.first else { return }
        client.send(request) { [weak self] result in
            guard let self, let chat = request.int("chat_id") else { return }
            for topic in result.objects("topics") { self.insert(topic, chat) }
            if result.type == "error", result.int("code") != 404 {
                // Asked again with the row's next change, not at once.
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.previewed.remove(chat) }
            } else {
                self.changed(chat)
            }
            self.previews.removeFirst()
            self.nextPreview()
        }
    }

    /// The next page. False when there is none (or it did not come).
    @MainActor @discardableResult
    public func loadMore(_ chatId: Int64) async -> Bool {
        guard let kind = kind(chatId), !ended.contains(chatId), loading.insert(chatId).inserted else { return false }
        defer { loading.remove(chatId) }
        switch kind {
        case .forum:
            let from = offsets[chatId]
            guard let result = try? await client.request(TDObject("getForumTopics", [
                "chat_id": chatId, "query": "", "offset_date": from?.date ?? 0, "offset_message_id": from?.message ?? 0,
                "offset_forum_topic_id": from?.topic ?? 0, "limit": Self.page,
            ])), result.type == "forumTopics" else {
                if from == nil { opened.remove(chatId) }
                return false
            }
            let topics = result.objects("topics")
            for topic in topics { insert(topic, chatId) }
            let next = (date: result.int("next_offset_date") ?? 0, message: result.int("next_offset_message_id") ?? 0, topic: result.int("next_offset_forum_topic_id") ?? 0)
            if topics.isEmpty || next == (0, 0, 0) || from.map({ $0 == next }) == true { ended.insert(chatId) }
            offsets[chatId] = next
            changed(chatId)
            return !topics.isEmpty
        case .directMessages, .saved:
            let request = kind == .saved ? TDObject("loadSavedMessagesTopics", ["limit": Self.page])
                                         : TDObject("loadDirectMessagesChatTopics", ["chat_id": chatId, "limit": Self.page])
            do { _ = try await client.request(request) } catch let error {
                // 404: everything has come.
                if (error as? TDError)?.code == 404 { ended.insert(chatId) } else { opened.remove(chatId) }
                changed(chatId)
                return false
            }
            changed(chatId)
            return true
        }
    }

    /// Saved Messages' tags: of everything (0) or of one topic.
    @MainActor public func loadTags(_ topic: Int64 = 0) async {
        guard let result = try? await client.request(TDObject("getSavedMessagesTags", ["saved_messages_topic_id": topic])), result.type == "savedMessagesTags" else { return }
        tags[topic] = result.objects("tags")
        if let me = store.myId { changed(me) }
    }

    /// A forum topic anew.
    private func refresh(_ chatId: Int64, _ id: Int) {
        client.send(TDObject("getForumTopic", ["chat_id": chatId, "forum_topic_id": id])) { [weak self] topic in
            guard let self, topic.type == "forumTopic" else { return }
            self.insert(topic, chatId)
            self.changed(chatId)
        }
    }

    private func setStale(_ chatId: Int64, _ id: Int) {
        guard opened.contains(chatId) || lists[chatId]?[.forum(id)] != nil, stale.insert("\(chatId) \(id)").inserted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + refreshDelay) { [weak self] in
            self?.stale.remove("\(chatId) \(id)")
            self?.refresh(chatId, id)
        }
    }

    /// Takes a `forumTopic`; the answers of requests other code makes are welcome too.
    public func insert(_ object: TDObject, _ chatId: Int64) {
        guard let info = object.object("info"), let id = info.int("forum_topic_id") else { return }
        infos[chatId, default: [:]][Int(id)] = info
        var topic = TopicSummary(chatId: chatId, topic: .forum(Int(id)))
        topic.take(info: info)
        topic.order = object.int("order") ?? 0
        topic.unread = Int(object.int("unread_count") ?? 0)
        topic.lastMessage = object.object("last_message")
        take(object, &topic)
        lists[chatId, default: [:]][topic.topic] = topic
    }

    /// What `forumTopic` and `updateForumTopic` both tell.
    private func take(_ object: TDObject, _ topic: inout TopicSummary) {
        topic.isPinned = object.bool("is_pinned")
        topic.readInbox = object.int("last_read_inbox_message_id") ?? 0
        topic.readOutbox = object.int("last_read_outbox_message_id") ?? 0
        topic.mentions = Int(object.int("unread_mention_count") ?? 0)
        topic.reactions = Int(object.int("unread_reaction_count") ?? 0)
        topic.notifications = object.object("notification_settings")
        topic.draft = object.object("draft_message")
        var pins = pinnedOrder[topic.chatId] ?? []
        if topic.isPinned, !pins.contains(topic.topic) { pins.insert(topic.topic, at: opened.contains(topic.chatId) && offsets[topic.chatId] != nil ? 0 : pins.count) }
        if !topic.isPinned { pins.removeAll { $0 == topic.topic } }
        pinnedOrder[topic.chatId] = pins
    }

    /// `get_dialog_order`: by the last message's date, then its number.
    public static func order(_ message: TDObject) -> Int64 { (message.int("date") ?? 0) << 32 + (message.int("id") ?? 0) >> 20 }

    // MARK: Updates

    /// Call it with every update after the store has it.
    public func apply(_ update: TDObject) {
        switch update.type {
        case "updateForumTopicInfo":
            guard let info = update.object("info"), let chat = info.int("chat_id"), let id = info.int("forum_topic_id") else { return }
            infos[chat, default: [:]][Int(id)] = info
            if lists[chat]?[.forum(Int(id))] != nil { lists[chat]?[.forum(Int(id))]?.take(info: info) } else { setStale(chat, Int(id)) }
            changed(chat)
        case "updateForumTopic":
            guard let chat = update.int("chat_id"), let id = update.int("forum_topic_id") else { return }
            guard var topic = lists[chat]?[.forum(Int(id))] else { setStale(chat, Int(id)); return }
            let read = topic.readInbox
            take(update, &topic)
            if topic.readInbox != read, topic.unread > 0 {
                if topic.readInbox >= topic.lastMessage?.int("id") ?? 0 { topic.unread = 0 } else { setStale(chat, Int(id)) }
            }
            lists[chat]?[topic.topic] = topic
            changed(chat)
        case "updateNewMessage":
            guard let message = update.object("message"), message.object("scheduling_state") == nil, let chat = message.int("chat_id"), let key = SendOptions.Topic(message.object("topic_id")), case let .forum(id) = key,
                  opened.contains(chat) || lists[chat]?[key] != nil else { return }
            guard var topic = lists[chat]?[key] else { setStale(chat, id); return }
            if (message.int("id") ?? 0) > topic.lastMessage?.int("id") ?? 0 {
                topic.lastMessage = message
                topic.order = Self.order(message)
            }
            if !message.bool("is_outgoing"), (message.int("id") ?? 0) > topic.readInbox { topic.unread += 1 }
            lists[chat]?[key] = topic
            changed(chat)
        case "updateMessageSendSucceeded", "updateMessageSendFailed":
            guard let message = update.object("message"), let chat = message.int("chat_id"), let key = SendOptions.Topic(message.object("topic_id")),
                  lists[chat]?[key]?.lastMessage?.int("id") == update.int("old_message_id"), case .forum = key else { return }
            lists[chat]?[key]?.lastMessage = message
            changed(chat)
        case "updateMessageContent":
            guard let chat = update.int("chat_id"), let id = update.int("message_id"), let key = keyOfLast(chat, [id]) else { return }
            lists[chat]?[key]?.lastMessage?.fields["content"] = update["new_content"]
            changed(chat)
        case "updateDeleteMessages":
            guard update.bool("is_permanent"), let chat = update.int("chat_id"), lists[chat] != nil,
                  let ids = (update["message_ids"] as? [Any])?.compactMap({ ($0 as? NSNumber)?.int64Value }) else { return }
            for case let .forum(id) in (lists[chat] ?? [:]).filter({ ids.contains($0.value.lastMessage?.int("id") ?? 0) }).keys { setStale(chat, id) }
        case "updateDirectMessagesChatTopic":
            guard let object = update.object("topic"), let chat = object.int("chat_id"), let id = object.int("id") else { return }
            var topic = TopicSummary(chatId: chat, topic: .directMessages(id))
            let sender = object.object("sender_id")
            topic.peer = sender?.int("user_id").map { .user($0) } ?? sender?.int("chat_id").map { .chat($0) } ?? .none
            topic.order = object.int("order") ?? 0
            topic.unread = Int(object.int("unread_count") ?? 0)
            topic.isMarkedUnread = object.bool("is_marked_as_unread")
            topic.readInbox = object.int("last_read_inbox_message_id") ?? 0
            topic.readOutbox = object.int("last_read_outbox_message_id") ?? 0
            topic.reactions = Int(object.int("unread_reaction_count") ?? 0)
            topic.canSendUnpaid = object.bool("can_send_unpaid_messages")
            topic.lastMessage = object.object("last_message")
            topic.draft = object.object("draft_message")
            lists[chat, default: [:]][topic.topic] = topic
            changed(chat)
        case "updateSavedMessagesTopic":
            guard let object = update.object("topic"), let id = object.int("id"), let me = store.myId else { return }
            var topic = TopicSummary(chatId: me, topic: .savedMessages(id))
            switch object.object("type")?.type {
            case "savedMessagesTopicTypeMyNotes": topic.peer = .myNotes
            case "savedMessagesTopicTypeAuthorHidden": topic.peer = .hiddenAuthor
            default: topic.peer = .chat(object.object("type")?.int("chat_id") ?? 0)
            }
            topic.order = object.int("order") ?? 0
            topic.isPinned = object.bool("is_pinned")
            topic.lastMessage = object.object("last_message")
            topic.draft = object.object("draft_message")
            lists[me, default: [:]][topic.topic] = topic
            changed(me)
        case "updateSavedMessagesTags":
            tags[update.int("saved_messages_topic_id") ?? 0] = update.object("tags")?.objects("tags") ?? []
            if let me = store.myId { changed(me) }
        default: break
        }
    }

    private func keyOfLast(_ chat: Int64, _ ids: [Int64]) -> SendOptions.Topic? {
        lists[chat]?.first { ids.contains($0.value.lastMessage?.int("id") ?? 0) }?.key
    }

    /// A deleted forum topic leaves the list at once (TDLib tells of it only by its messages' deletion).
    public func remove(_ chatId: Int64, _ topic: SendOptions.Topic) {
        lists[chatId]?[topic] = nil
        pinnedOrder[chatId]?.removeAll { $0 == topic }
        changed(chatId)
    }
}

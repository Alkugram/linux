import Foundation
import TDClient

/// Messages waiting to be sent (`message.scheduling_state`). TDLib reports them with the same updates as sent ones;
/// they are kept apart here, so the chat's history never shows them. A repeating message says how often.
public final class ScheduledMessages {
    public struct Item: Equatable {
        public var message: HistoryMessage
        public var state: TDObject

        /// nil: when the other person comes online (or a video has been processed).
        public var date: Date? { state.int("send_date").flatMap { $0 > 0 && state.type == "messageSchedulingStateSendAtDate" ? Date(timeIntervalSince1970: TimeInterval($0)) : nil } }
        /// The thread or forum topic it will go to.
        public var topic: SendOptions.Topic?
        public var repeatEvery: Int { Int(state.int("repeat_period") ?? 0) }

        init?(_ object: TDObject) {
            guard let state = object.object("scheduling_state") else { return nil }
            self.state = state
            topic = SendOptions.Topic(object.object("topic_id"))
            message = HistoryMessage(object)
            // Shown by when they will be sent; those for "when online" come last, as on the Mac.
            message.date = Int(state.int("send_date") ?? 0)
            if message.date == 0 { message.date = Self.online }
        }

        /// The Mac's scheduleWhenOnlineTimestamp.
        public static let online = 0x7FFF_FFFE

        public static func == (a: Item, b: Item) -> Bool { a.message == b.message && a.state.json() == b.state.json() }
    }

    private var chats: [Int64: [Item]] = [:]
    public var onChange: ((Int64) -> Void)?

    public init() {}

    public func items(_ chat: Int64) -> [Item] { chats[chat] ?? [] }
    /// Those of one topic; all of them without one.
    public func items(_ chat: Int64, in topic: SendOptions.Topic?) -> [Item] { topic.map { topic in items(chat).filter { $0.topic == topic } } ?? items(chat) }
    public func messages(_ chat: Int64) -> [HistoryMessage] { items(chat).map(\.message) }
    public func item(_ chat: Int64, _ id: Int64) -> Item? { items(chat).first { $0.message.id == id } }

    /// `getChatScheduledMessages`' answer: everything the chat has.
    public func set(_ chat: Int64, _ messages: [TDObject]) {
        chats[chat] = Self.sorted(messages.compactMap(Item.init))
        onChange?(chat)
    }

    private static func sorted(_ items: [Item]) -> [Item] { items.sorted { ($0.message.date, $0.message.id) < ($1.message.date, $1.message.id) } }

    private func put(_ item: Item, replacing old: Int64? = nil) {
        let chat = item.message.chatId
        chats[chat] = Self.sorted(items(chat).filter { $0.message.id != item.message.id && $0.message.id != old } + [item])
        onChange?(chat)
    }

    /// Takes an update about scheduled messages; true: it is not for the history.
    public func apply(_ update: TDObject) -> Bool {
        switch update.type {
        case "updateNewMessage":
            guard let item = update.object("message").flatMap(Item.init) else { return false }
            put(item)
            return true
        case "updateMessageSendSucceeded", "updateMessageSendFailed":
            guard let item = update.object("message").flatMap(Item.init) else { return false }
            put(item, replacing: update.int("old_message_id"))
            return true
        case "updateMessageContent":
            guard let (chat, index) = find(update), let content = update.object("new_content") else { return false }
            var fields = object(chats[chat]![index])
            fields["content"] = content.fields
            if let item = Item(TDObject(fields)) { chats[chat]![index].message = item.message }
            onChange?(chat)
            return true
        case "updateMessageEdited":
            return find(update) != nil
        case "updateDeleteMessages":
            guard let chat = update.int("chat_id"), let list = chats[chat], !update.bool("from_cache") else { return false }
            let ids = Set((update.fields["message_ids"] as? [Any] ?? []).compactMap(HistoryStore.int64))
            let kept = list.filter { !ids.contains($0.message.id) }
            guard kept.count != list.count else { return false }
            chats[chat] = kept
            onChange?(chat)
            return kept.count + ids.count == list.count
        default:
            return false
        }
    }

    private func find(_ update: TDObject) -> (Int64, Int)? {
        guard let chat = update.int("chat_id"), let id = update.int("message_id"), let index = chats[chat]?.firstIndex(where: { $0.message.id == id }) else { return nil }
        return (chat, index)
    }

    /// As much of the TDLib message as a changed content needs to be read again.
    private func object(_ item: Item) -> [String: Any] {
        let message = item.message
        var fields: [String: Any] = ["@type": "message", "id": message.id, "chat_id": message.chatId, "is_outgoing": message.isOutgoing, "scheduling_state": item.state.fields]
        if let user = message.senderUserId { fields["sender_id"] = ["@type": "messageSenderUser", "user_id": user] as [String: Any] }
        if let chat = message.senderChatId { fields["sender_id"] = ["@type": "messageSenderChat", "chat_id": chat] as [String: Any] }
        if message.channelPost == true { fields["is_channel_post"] = true }
        if let reply = message.reply { fields["reply_to"] = reply.fields } else if let reply = message.replyTo { fields["reply_to"] = ["@type": "messageReplyToMessage", "chat_id": message.chatId, "message_id": reply] as [String: Any] }
        return fields
    }
}

extension Account {
    /// Loads a chat's scheduled messages (a read).
    public func loadScheduled(_ chat: Int64) {
        client.send(TDObject("getChatScheduledMessages", ["chat_id": chat])) { [weak self] result in
            if result.type == "messages" { self?.scheduled.set(chat, result.objects("messages")) }
        }
    }

    /// Sends a scheduled message now (`schedule` nil) or at another time.
    public func reschedule(_ chat: Int64, _ id: Int64, _ schedule: SendOptions.Schedule?, completion: ((TDObject) -> Void)? = nil) {
        let state: Any = schedule?.td ?? NSNull()
        client.send(TDObject("editMessageSchedulingState", ["chat_id": chat, "message_id": id, "scheduling_state": state])) { [weak self] result in
            // TDLib does not say how the message changed.
            if result.type == "ok" { self?.loadScheduled(chat) }
            completion?(result)
        }
    }
}

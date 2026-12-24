import Foundation
import TDClient

/// The messages found by a hashtag, shown as a chat (HashtagSearchGlobalChatContents): posts of public channels, or
/// messages of the user's own chats. They come from many chats, so each has another id here; `origins` knows the real one.
/// Nothing is written there: every request about the room is answered here or refused, except the next page of the search.
final class TagRoom {
    let tag: String
    /// Only the user's own chats (`searchMessages`), or public posts (`searchPublicMessagesByTag`).
    let onlyMy: Bool
    /// Newest first, as the search gives them.
    private(set) var messages: [TDObject] = []
    private(set) var origins: [Int64: (chat: Int64, message: Int64)] = [:]
    private var known = Set<String>()
    private var next: String
    private var lowest: Int64 = 1 << 50

    init(_ tag: String, onlyMy: Bool, next: String) {
        self.tag = tag
        self.onlyMy = onlyMy
        self.next = next
    }

    /// Adds a page of the search, as messages of `room`; returns the new ones.
    @discardableResult
    func add(_ found: [TDObject], room: Int64) -> [TDObject] {
        var added: [TDObject] = []
        for message in found {
            guard let chat = message.int("chat_id"), let id = message.int("id"), known.insert("\(chat):\(id)").inserted else { continue }
            lowest -= 1 << 20
            origins[lowest] = (chat, id)
            var fields = message.fields
            fields["id"] = lowest
            fields["chat_id"] = room
            // A post stands here as in a group: with its channel's name and picture.
            fields["is_channel_post"] = false
            if message.object("sender_id") == nil || message.bool("is_channel_post") { fields["sender_id"] = ["@type": "messageSenderChat", "chat_id": chat] as [String: Any] }
            // An album's other pictures may not have been found.
            fields["media_album_id"] = 0
            fields["topic_id"] = nil
            // Buttons answer in their own chat only.
            fields["reply_markup"] = nil
            fields["can_be_edited"] = false
            if var reply = message.object("reply_to"), reply.type == "messageReplyToMessage", (reply.int("chat_id") ?? 0) == 0 {
                reply["chat_id"] = chat
                fields["reply_to"] = reply.fields
            }
            added.append(TDObject(fields))
        }
        messages += added
        return added
    }

    /// The next page's request; nil: all have come.
    func more() -> TDObject? {
        guard !next.isEmpty else { return nil }
        return onlyMy ? TDObject("searchMessages", ["query": tag, "offset": next, "limit": 40, "min_date": 0, "max_date": 0])
            : TDObject("searchPublicMessagesByTag", ["tag": tag, "offset": next, "limit": 40])
    }

    func route(_ request: TDObject, room: Int64) -> TDClient.Route {
        func list(_ messages: [TDObject]) -> TDObject { TDObject("messages", ["total_count": self.messages.count, "messages": messages.map(\.fields)]) }
        switch request.type {
        case "getChatHistory":
            let start = request.int("from_message_id") ?? 0
            let older = messages.filter { start == 0 || ($0.int("id") ?? 0) < start }
            guard older.isEmpty, let more = more() else { return .answer(list(older)) }
            return .replace(more) { [weak self] answer in
                guard let self, answer.type == "foundMessages" else { return answer }
                self.next = answer.string("next_offset") ?? ""
                return list(self.add(answer.objects("messages"), room: room))
            }
        case "getMessage":
            return .answer(messages.first { $0.int("id") == request.int("message_id") } ?? TDObject("error", ["code": 404, "message": "Message not found"]))
        case "getMessageProperties": return .answer(TDObject("messageProperties", ["can_be_copied": true, "can_be_saved": true]))
        default: return .answer(TDObject("error", ["code": 404, "message": "\(request.type) is not for this chat"]))
        }
    }
}

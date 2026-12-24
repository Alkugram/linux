import Foundation
import TDClient

/// What the open chat's actions ask TDLib: searching a chat, older history and a peer's full info. Everything here
/// only reads (sending is in SendOptions.swift).
extension Account {
    /// One page of `searchChatMessages`: a chat's (or topic's) messages with `query`, from `sender` when given, newest
    /// first from `from` on; `next` is where the next page starts, 0 at the end. Read-only; the results are not put in
    /// `history`.
    public func searchChat(_ chatId: Int64, query: String, sender: [String: Any]? = nil, topic: [String: Any]? = nil,
                           from: Int64 = 0, limit: Int = 50) async -> (messages: [TDObject], total: Int, next: Int64) {
        var fields: [String: Any] = ["chat_id": chatId, "query": query, "from_message_id": from, "offset": 0, "limit": limit]
        if let sender { fields["sender_id"] = sender }
        if let topic { fields["topic_id"] = topic }
        guard let result = try? await client.request(TDObject("searchChatMessages", fields)) else { return ([], 0, 0) }
        let messages = result.objects("messages")
        return (messages, max(messages.count, Int(result.int("total_count") ?? 0)), result.int("next_from_message_id") ?? 0)
    }

    /// Messages of Saved Messages with a tag and the given words (`searchSavedMessages`). Read-only.
    public func searchSaved(tag: [String: Any], query: String, from: Int64 = 0, limit: Int = 50) async -> (messages: [TDObject], total: Int, next: Int64) {
        guard let result = try? await client.request(TDObject("searchSavedMessages", ["saved_messages_topic_id": 0, "tag": tag, "query": query, "from_message_id": from,
                                                                                      "offset": 0, "limit": limit])) else { return ([], 0, 0) }
        let messages = result.objects("messages")
        return (messages, max(messages.count, Int(result.int("total_count") ?? 0)), result.int("next_from_message_id") ?? 0)
    }

    /// Loads up to `limit` messages older than `before` into `history` (for scrolling up). Read-only. Returns how
    /// many arrived (0 at the start of the chat).
    @MainActor @discardableResult
    public func loadOlderHistory(_ chatId: Int64, before: Int64, limit: Int = 40) async -> Int {
        guard let result = try? await client.request(TDObject("getChatHistory", [
            "chat_id": chatId, "from_message_id": before, "offset": 0, "limit": limit, "only_local": false,
        ])) else { return 0 }
        let messages = result.objects("messages").filter { $0.int("id") != before }
        if !messages.isEmpty { history.insert(messages) }
        return messages.count
    }

    /// The chat's full info (`getUserFullInfo`, `getSupergroupFullInfo` or `getBasicGroupFullInfo`). Read-only.
    @MainActor
    public func fullInfo(_ chatId: Int64) async -> TDObject? {
        guard let type = store.chats[chatId]?.raw.object("type") else { return nil }
        let request: TDObject
        switch type.type {
        case "chatTypePrivate", "chatTypeSecret": request = TDObject("getUserFullInfo", ["user_id": type.int("user_id") ?? 0])
        case "chatTypeSupergroup": request = TDObject("getSupergroupFullInfo", ["supergroup_id": type.int("supergroup_id") ?? 0])
        case "chatTypeBasicGroup": request = TDObject("getBasicGroupFullInfo", ["basic_group_id": type.int("basic_group_id") ?? 0])
        default: return nil
        }
        return try? await client.request(request)
    }
}

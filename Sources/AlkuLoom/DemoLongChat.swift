import Foundation
import TDClient

/// A made-up chat of 400 messages that answers getChatHistory and searchChatMessages as TDLib does, so that paging,
/// opening at the first unread message and the mention and reaction buttons can be seen without an account.
public final class DemoLongChat {
    public static let chat: Int64 = 3900
    public static let count = 400
    public let messages: [TDObject]
    /// The mentions and reactions not seen yet, oldest first.
    public let mentions: [Int64]
    public let reactions: [Int64]
    public let lastRead: Int64

    /// The id of the n-th message (from 1).
    public static func id(_ n: Int) -> Int64 { Int64(n) << 20 }

    public init(read: Int = 150, mentions: [Int] = [200, 330], reactions: [Int] = [260], now: Date = Date()) {
        let t = Int(now.timeIntervalSince1970)
        lastRead = Self.id(read)
        self.mentions = mentions.map(Self.id)
        self.reactions = reactions.map(Self.id)
        messages = (1...Self.count).map { n in
            let mine = n % 7 == 0 || reactions.contains(n)
            var fields: [String: Any] = [
                "@type": "message", "id": Self.id(n), "chat_id": Self.chat, "date": t - (Self.count - n) * 120 - 60, "is_outgoing": mine,
                "sender_id": ["@type": "messageSenderUser", "user_id": mine ? 1000 : 2001 + n / 3 % 3],
                "contains_unread_mention": mentions.contains(n),
                "content": ["@type": "messageText", "text": ["@type": "formattedText", "entities": [],
                                                             "text": mentions.contains(n) ? "@alku look at number \(n)" : "Message number \(n)"]],
            ]
            if reactions.contains(n) {
                let sender: [String: Any] = ["@type": "messageSenderUser", "user_id": 2001]
                let type: [String: Any] = ["@type": "reactionTypeEmoji", "emoji": "🔥"]
                fields["unread_reactions"] = [["@type": "unreadReaction", "type": type, "sender_id": sender, "is_big": false]]
                fields["interaction_info"] = ["@type": "messageInteractionInfo", "reactions": ["@type": "messageReactions", "reactions": [
                    ["@type": "messageReaction", "type": type, "total_count": 1, "is_chosen": false, "recent_sender_ids": [sender]] as [String: Any],
                ]] as [String: Any]] as [String: Any]
            }
            return TDObject(fields)
        }
    }

    public var chatUpdate: TDObject {
        TDObject("updateNewChat", ["chat": [
            "@type": "chat", "id": Self.chat, "title": "A Long Chat", "type": ["@type": "chatTypeSupergroup", "supergroup_id": 39, "is_channel": false],
            "accent_color_id": 5, "unread_count": messages.filter { ($0.int("id") ?? 0) > lastRead && !$0.bool("is_outgoing") }.count,
            "unread_mention_count": mentions.count, "unread_reaction_count": reactions.count,
            "last_read_inbox_message_id": lastRead, "last_read_outbox_message_id": Self.id(Self.count), "last_message": messages[messages.count - 1].fields,
            "notification_settings": ["@type": "chatNotificationSettings", "mute_for": 0],
            "positions": [["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": "20000000", "is_pinned": false] as [String: Any]],
        ] as [String: Any]])
    }

    /// TDLib's answer: newest first, from `from_message_id` (0: the newest one), `offset` negative for newer ones.
    public func answer(_ request: TDObject) -> TDObject? {
        func list(_ found: [TDObject], _ type: String) -> TDObject { TDObject(type, ["total_count": found.count, "messages": found.map(\.fields)]) }
        switch request.type {
        case "getChatHistory":
            guard request.int("chat_id") == Self.chat else { return list([], "messages") }
            let newest = Array(messages.reversed()), from = request.int("from_message_id") ?? 0
            let start = from == 0 ? 0 : newest.firstIndex { ($0.int("id") ?? 0) <= from } ?? newest.count
            let first = start + Int(request.int("offset") ?? 0), end = min(newest.count, first + Int(request.int("limit") ?? 0))
            return list(end > max(0, first) ? Array(newest[max(0, first)..<end]) : [], "messages")
        case "searchChatMessages":
            let ids = request.object("filter")?.type == "searchMessagesFilterUnreadReaction" ? reactions : mentions
            return list(messages.filter { ids.contains($0.int("id") ?? 0) }.reversed(), "foundChatMessages")
        default:
            return nil
        }
    }
}

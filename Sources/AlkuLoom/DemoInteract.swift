import AlkuCore
import Foundation
import TDClient

/// Demo mode's data for the history's interactions: join requests waiting in AlkuGram News (4001), and the
/// comments of its posts in an invented discussion group (4002, in no chat list).
public enum DemoInteract {
    public static let discussion: Int64 = 4002

    public static func install(store: Store) {
        // AlkuGram News is the user's own channel: its posts show the views gained today.
        store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 2, "is_channel": true, "has_direct_messages_group": true, "member_count": 56,
                                                                 "status": ["@type": "chatMemberStatusCreator", "is_member": true]]]))
        store.apply(TDObject("updateChatPendingJoinRequests", [
            "chat_id": Int64(4001),
            "pending_join_requests": ["@type": "chatJoinRequestsInfo", "total_count": 124, "user_ids": [2001, 2002, 2003]],
        ]))
        store.apply(TDObject("updateNewChat", ["chat": [
            "@type": "chat", "id": discussion, "title": "AlkuGram News Chat", "accent_color_id": 6,
            "type": ["@type": "chatTypeSupergroup", "supergroup_id": 3, "is_channel": false], "positions": [],
        ]]))
    }

    /// The thread of a post: its copy in the discussion group, then comments replying to it.
    public static func thread(post: HistoryMessage, now: Int = Int(Date().timeIntervalSince1970)) -> (root: TDObject, comments: [TDObject]) {
        let rootId = 70_000 + post.id
        let content = post.content.map(\.fields) ?? ["@type": "messageText", "text": ["@type": "formattedText", "text": post.text]]
        let root = TDObject([
            "@type": "message", "id": rootId, "chat_id": discussion, "date": post.date,
            "sender_id": ["@type": "messageSenderChat", "chat_id": post.chatId], "content": content,
        ])
        let lines: [(Int64, String)] = [
            (2001, "Finally! Does it run on Wayland?"),
            (2002, "It does, GTK picks the backend. See https://loom.example.org/linux"),
            (2003, "The bubbles look exactly like the Mac ones 👀"),
        ]
        let comments = lines.enumerated().map { index, line in
            TDObject([
                "@type": "message", "id": rootId + Int64(index + 1), "chat_id": discussion, "date": min(now, post.date + 600 * (index + 1)),
                "sender_id": ["@type": "messageSenderUser", "user_id": line.0],
                "reply_to": ["@type": "messageReplyToMessage", "chat_id": discussion, "message_id": rootId],
                "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": line.1, "entities": index == 1 ? [[
                    "@type": "textEntity", "offset": 36, "length": 30, "type": ["@type": "textEntityTypeUrl"],
                ]] : []]],
            ])
        }
        return (root, comments)
    }
}

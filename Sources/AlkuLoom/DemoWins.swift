import AlkuCore
import Foundation
import TDClient

extension DemoServer {
    /// Something that has just come to a chat: a winning dice ("dice"), a premium sticker with its effect ("sticker"), big emoji
    /// ("emoji").
    /// With no clips under $ALKUGRAM_DEMO_MEDIA there is nothing to move.
    public func pushWin(_ kind: String, to chat: Int64, outgoing: Bool, replyTo: Int64? = nil) {
        func file(_ id: Int) -> [String: Any] { ["@type": "file", "id": id, "size": 2_000] }
        func sticker(_ id: Int, _ emoji: String, _ type: [String: Any]) -> [String: Any] {
            ["@type": "sticker", "id": id, "set_id": 9001, "width": 512, "height": 512, "emoji": emoji, "format": ["@type": "stickerFormatTgs"], "full_type": type, "sticker": file(id)]
        }
        let content: [String: Any]
        if kind == "dice" {
            let state: [String: Any] = ["@type": "diceStickersRegular", "sticker": sticker(21_050, "🎯", ["@type": "stickerFullTypeRegular"])]
            content = ["@type": "messageDice", "emoji": "🎯", "value": 6, "success_animation_frame_number": 20, "initial_state": state, "final_state": state]
        } else if kind == "emoji" {
            content = ["@type": "messageText", "text": ["@type": "formattedText", "text": "👍👍👍", "entities": [[String: Any]]()] as [String: Any]]
        } else if kind == "animoji" {
            content = ["@type": "messageAnimatedEmoji", "emoji": "🎉", "animated_emoji": ["@type": "animatedEmoji", "sticker": sticker(21_053, "🎉", ["@type": "stickerFullTypeRegular"]),
                                                                                        "sticker_width": 512, "sticker_height": 512, "fitzpatrick_type": 0, "is_regular_emoji": true] as [String: Any]]
        } else {
            content = ["@type": "messageSticker", "is_premium": true, "sticker": sticker(21_051, "🟧", ["@type": "stickerFullTypeRegular", "premium_animation": file(21_052)])]
        }
        var message: [String: Any] = [
            "@type": "message", "id": newMessageId(), "chat_id": chat, "date": Int(Date().timeIntervalSince1970), "is_outgoing": outgoing,
            "sender_id": ["@type": "messageSenderUser", "user_id": outgoing ? attached?.store.myId ?? 1000 : chat] as [String: Any], "content": content,
        ]
        if let replyTo { message["reply_to"] = ["@type": "messageReplyToMessage", "chat_id": chat, "message_id": replyTo] as [String: Any] }
        server.push(TDObject("updateNewMessage", ["message": message]))
    }
}

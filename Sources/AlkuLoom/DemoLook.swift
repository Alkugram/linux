import Foundation
import TDClient

extension Demo {
    /// Posts of a channel with everything around a picture: a reply over an album with its caption, long quotes, links,
    /// views, edits, comments, reactions; ids from 60_000 in "Desktop News Demo" (4101, in no chat list: `--open 4101`).
    public static let lookChat: Int64 = 4101

    static func lookMessages(now t: Int) -> [TDObject] {
        var result: [TDObject] = []
        var next: Int64 = 60_000
        func entity(_ type: String, _ part: String, in text: String, _ more: [String: Any] = [:]) -> [String: Any] {
            let range = (text as NSString).range(of: part)
            return ["@type": "textEntity", "offset": range.location, "length": range.length, "type": ["@type": type].merging(more) { $1 }]
        }
        func text(_ value: String, _ entities: [[String: Any]] = []) -> [String: Any] { ["@type": "formattedText", "text": value, "entities": entities] }
        func photo(_ width: Int, _ height: Int, _ caption: [String: Any]) -> [String: Any] {
            ["@type": "messagePhoto", "caption": caption, "photo": ["@type": "photo", "sizes": [["@type": "photoSize", "type": "x", "width": width, "height": height,
                "photo": ["@type": "file", "id": next + 1_000, "size": 300_000, "local": ["@type": "localFile", "is_downloading_completed": true, "path": "demo"] as [String: Any]] as [String: Any]] as [String: Any]]] as [String: Any]]
        }
        func post(_ content: [String: Any], ago: Int, views: Int, comments: Int? = nil, reactions: [(String, Int, Bool)] = [], _ more: [String: Any] = [:]) {
            next += 1
            var info: [String: Any] = ["@type": "messageInteractionInfo", "view_count": views, "forward_count": 0]
            if let comments { info["reply_info"] = ["@type": "messageReplyInfo", "reply_count": comments, "recent_replier_ids": [2001, 2002].map { ["@type": "messageSenderUser", "user_id": $0] as [String: Any] }] as [String: Any] }
            if !reactions.isEmpty {
                info["reactions"] = ["@type": "messageReactions", "reactions": reactions.map {
                    ["@type": "messageReaction", "type": ["@type": "reactionTypeEmoji", "emoji": $0.0] as [String: Any], "total_count": $0.1, "is_chosen": $0.2] as [String: Any]
                }] as [String: Any]
            }
            let fields: [String: Any] = ["@type": "message", "id": next, "chat_id": lookChat, "date": t - ago, "is_outgoing": false, "is_channel_post": true, "edit_date": 0,
                                         "sender_id": ["@type": "messageSenderChat", "chat_id": lookChat] as [String: Any], "content": content, "interaction_info": info]
            result.append(TDObject(fields.merging(more) { $1 }))
        }
        func reply(_ id: Int64) -> [String: Any] { ["@type": "messageReplyToMessage", "chat_id": lookChat, "message_id": id] }

        post(photo(1280, 960, text("The first beta of the desktop client is out.  Now everyone can try it")), ago: 9_000, views: 1_257, comments: 13, reactions: [("🔥", 4, false)])
        let first = next
        let words = "Prices of gifts now show within three seconds.\n\nDownload the new version - https://t.me/demo_channel/56\n\n"
            + "Moved all features from the phone and fixed the previously malfunctioning message selection menu in the phone design. "
            + "Prices of gifts now show within three seconds of opening a gift, and every plugin works everywhere. The list of changes is long, so it is folded."
            + "\n\n@demo_channel_4101 | All features | Plugins | #news"
        let quote = String(words.components(separatedBy: "\n\n")[2])
        let entities = [entity("textEntityTypeBold", "Download the new version - https://t.me/demo_channel/56", in: words),
                        entity("textEntityTypeUrl", "https://t.me/demo_channel/56", in: words),
                        entity("textEntityTypeExpandableBlockQuote", quote, in: words),
                        entity("textEntityTypeMention", "@demo_channel_4101", in: words),
                        entity("textEntityTypeTextUrl", "All features", in: words, ["url": "https://example.com/features"]),
                        entity("textEntityTypeTextUrl", "Plugins", in: words, ["url": "https://example.com/plugins"]),
                        entity("textEntityTypeHashtag", "#news", in: words)]
        post(photo(900, 1280, text(words, entities)), ago: 7_000, views: 200, comments: 7, reactions: [("🔥", 4, false), ("👍", 3, true)],
             ["media_album_id": 91, "reply_to": reply(first), "edit_date": t - 6_900])
        post(photo(900, 1280, text("")), ago: 7_000, views: 200, ["media_album_id": 91, "reply_to": reply(first)])
        post(photo(1280, 720, text("")), ago: 4_000, views: 90, ["reply_to": reply(first), "edit_date": t - 3_900])
        let short = "A short quote stays whole:\nTwo lines at most, so nothing folds."
        post(["@type": "messageText", "text": text(short, [entity("textEntityTypeExpandableBlockQuote", "Two lines at most, so nothing folds.", in: short)])], ago: 2_000, views: 41,
             ["reply_to": reply(first + 1), "edit_date": t - 1_900, "author_signature": "Marina S."])
        return result
    }
}

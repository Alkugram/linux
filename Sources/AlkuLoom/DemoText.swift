import Foundation
import TDClient

extension Demo {
    /// Demo messages with formatted text (bold, italic, links, code, quotes, spoilers…), at the end of the chat with
    /// Marina (2001); ids from 50_000.
    static func textMessages(now t: Int) -> [TDObject] {
        var result: [TDObject] = []
        var next: Int64 = 50_000
        let chat: Int64 = 2001
        func message(_ text: String, _ entities: [(String, Int, Int, [String: Any])], ago: Int, outgoing: Bool = false) {
            next += 1
            let list: [[String: Any]] = entities.map { item in
                let (type, from, length, extra) = item
                var kind: [String: Any] = ["@type": type]
                for (k, v) in extra { kind[k] = v }
                return ["@type": "textEntity", "offset": from, "length": length, "type": kind]
            }
            result.append(TDObject([
                "@type": "message", "id": next, "chat_id": chat, "date": t - ago, "is_outgoing": outgoing,
                "sender_id": ["@type": "messageSenderUser", "user_id": outgoing ? 1000 : chat],
                "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": text, "entities": list]],
                "edit_date": 0,
            ]))
        }
        /// The UTF-16 range of `part` in `text`, as TDLib counts entity offsets.
        func at(_ text: String, _ part: String, _ type: String, _ extra: [String: Any] = [:]) -> (String, Int, Int, [String: Any]) {
            let r = (text as NSString).range(of: part)
            return (type, r.location, r.length, extra)
        }

        let a = "Formatting check: bold, italic, underline, strikethrough and bold italic together."
        message(a, [at(a, "bold,", "textEntityTypeBold"), at(a, "italic,", "textEntityTypeItalic"), at(a, "underline", "textEntityTypeUnderline"),
                    at(a, "strikethrough", "textEntityTypeStrikethrough"), at(a, "bold italic", "textEntityTypeBold"), at(a, "bold italic", "textEntityTypeItalic")], ago: 95)

        let b = "Links: https://telegram.org, @durov, #linux, mail@example.com and the docs page. Run /start or call +1 555 0100."
        message(b, [at(b, "https://telegram.org", "textEntityTypeUrl"), at(b, "@durov", "textEntityTypeMention"), at(b, "#linux", "textEntityTypeHashtag"),
                    at(b, "mail@example.com", "textEntityTypeEmailAddress"), at(b, "the docs page", "textEntityTypeTextUrl", ["url": "https://core.telegram.org"]),
                    at(b, "/start", "textEntityTypeBotCommand"), at(b, "+1 555 0100", "textEntityTypePhoneNumber")], ago: 90, outgoing: true)

        let c = "Inline code looks like swift build, and a block:\nlet greeting = \"Hello\"\nprint(greeting)"
        message(c, [at(c, "swift build", "textEntityTypeCode"), at(c, "let greeting = \"Hello\"\nprint(greeting)", "textEntityTypePreCode", ["language": "swift"])], ago: 85)

        let d = "As the Mac draws it:\nQuotes sit in a tinted box with a bar on the left, and wrap inside it like any other text.\nAnd the reply goes after."
        message(d, [at(d, "Quotes sit in a tinted box with a bar on the left, and wrap inside it like any other text.", "textEntityTypeBlockQuote")], ago: 80, outgoing: true)

        let e = "The answer is hidden here until you click it. 🙈"
        message(e, [at(e, "hidden here until you click it", "textEntityTypeSpoiler")], ago: 75)

        let f = "git status\ngit log --oneline"
        message(f, [at(f, f, "textEntityTypePre")], ago: 70, outgoing: true)

        // Custom emoji: in a text, one-colour ones that take the text's colour, a reply to it, and one alone.
        let g = "Custom emoji sit in the line ⭐️ like this ❤️, one-colour ones too 🟧⭐️❤️, and still wrap with the words around them."
        func custom(_ text: String, _ ids: [Int64]) -> [(String, Int, Int, [String: Any])] {
            var found: [(String, Int, Int, [String: Any])] = [], offset = 0
            for character in text {
                let length = String(character).utf16.count
                if "⭐️❤️🟧🌸".contains(character), found.count < ids.count {
                    found.append(("textEntityTypeCustomEmoji", offset, length, ["custom_emoji_id": String(ids[found.count])]))
                }
                offset += length
            }
            return found
        }
        message(g, custom(g, [7_001_001, 7_001_002, 7_001_301, 7_001_302, 7_001_303]), ago: 60)
        message("⭐️❤️", custom("⭐️❤️", [7_001_006, 7_001_102]), ago: 55, outgoing: true)
        return result
    }
}

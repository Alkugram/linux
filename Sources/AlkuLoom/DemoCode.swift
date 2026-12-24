import Foundation
import TDClient

extension DemoServer {
    static let code: [(language: String, text: String)] = [
        ("swift", """
            /// Counts the rows on screen.
            @MainActor
            final class RowCounter {
                let limit = 0x40, name = "rows"
                func count(_ rows: [Row]?) -> Int {
                    guard let rows, !rows.isEmpty else { return -1 }
                    return min(rows.count, limit) // never more
                }
            }
            """),
        ("python", """
            @cached
            def total(prices: dict, tax=0.2):
                # with tax
                return sum(prices.values()) * (1 + tax) if prices else None
            """),
        ("json", "{\"name\": \"loom\", \"size\": 13, \"dark\": true, \"tags\": [\"a\", null]}"),
        ("html", "<!-- a link -->\n<a href=\"/start\" class='big'>Go &amp; see</a>"),
        ("bash", "for f in *.swift; do\n  echo \"$f\" | wc -l # lines\ndone"),
        ("sql", "SELECT name, COUNT(*) FROM chats WHERE unread > 0 GROUP BY name;"),
    ]

    /// Messages with a code block each, from both sides.
    public func pushCode(to chat: Int64, after last: Int64) {
        for (index, block) in Self.code.enumerated() {
            let type: [String: Any] = ["@type": "textEntityTypePreCode", "language": block.language]
            let entity: [String: Any] = ["@type": "textEntity", "offset": 0, "length": block.text.utf16.count, "type": type]
            let text: [String: Any] = ["@type": "formattedText", "text": block.text, "entities": [entity]]
            server.push(TDObject("updateNewMessage", ["message": [
                "@type": "message", "id": last + 1 + Int64(index), "chat_id": chat, "date": Int(Date().timeIntervalSince1970), "is_outgoing": index % 2 == 1,
                "sender_id": ["@type": "messageSenderUser", "user_id": index % 2 == 1 ? attached?.store.myId ?? 1 : 2001] as [String: Any],
                "content": ["@type": "messageText", "text": text] as [String: Any]] as [String: Any]]))
        }
    }
}

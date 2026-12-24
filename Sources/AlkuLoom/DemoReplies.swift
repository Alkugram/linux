import Foundation
import TDClient

extension Demo {
    /// The end of the chat with Igor (2005): replies to a part of a message, to messages of other chats, and dates;
    /// ids from 51_000.
    static func replyMessages(now t: Int, post: Int64) -> [TDObject] {
        var result: [TDObject] = []
        var next: Int64 = 51_000
        let chat: Int64 = 2005
        func message(_ text: String, _ entities: [[String: Any]] = [], ago: Int, outgoing: Bool = false, reply: [String: Any]? = nil) {
            next += 1
            var fields: [String: Any] = [
                "@type": "message", "id": next, "chat_id": chat, "date": t - 3 * 86_400 - ago, "is_outgoing": outgoing,
                "sender_id": ["@type": "messageSenderUser", "user_id": outgoing ? 1000 : chat] as [String: Any],
                "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": text, "entities": entities] as [String: Any]] as [String: Any], "edit_date": 0,
            ]
            if let reply { fields["reply_to"] = reply.merging(["@type": "messageReplyToMessage"]) { $1 } }
            result.append(TDObject(fields))
        }
        func quote(_ text: String, _ position: Int, _ entities: [[String: Any]] = []) -> [String: Any] {
            ["@type": "textQuote", "text": ["@type": "formattedText", "text": text, "entities": entities] as [String: Any], "position": position, "is_manual": true]
        }
        func text(_ text: String) -> [String: Any] { ["@type": "messageText", "text": ["@type": "formattedText", "text": text] as [String: Any]] }
        func user(_ id: Int) -> [String: Any] { ["@type": "messageOriginUser", "sender_user_id": id] }

        let terms = "Three things about the contract: the term is two years, the price is fixed for the first year, and either side can leave with a month's notice. The price is what I would still talk about."
        message(terms, ago: 900)
        let first = next
        for line in ["I read it twice.", "The rest is standard, the same as last year.", "There is an annex with the delivery dates.", "And a page for the signatures.", "Take your time."] { message(line, ago: 800) }
        let price = "the price is fixed for the first year"
        message("This is the part I like least", ago: 700, outgoing: true,
                reply: ["chat_id": chat, "message_id": first, "quote": quote(price, (terms as NSString).range(of: price).location,
                                                                             [["@type": "textEntity", "offset": 4, "length": 5, "type": ["@type": "textEntityTypeBold"]]])])
        message("They wrote about it in the channel too", ago: 600,
                reply: ["chat_id": 4001, "message_id": post, "origin": ["@type": "messageOriginChannel", "chat_id": 4001, "message_id": post] as [String: Any],
                        "content": text("The history is next: same bubbles, same metrics."), "quote": quote("same metrics", 34)])
        message("And Pavel asked me the same", ago: 500, reply: ["chat_id": 0, "message_id": 0, "origin": user(2002), "content": text("Can we move the call to Thursday?")])
        message("Somebody else, too", ago: 400, outgoing: true,
                reply: ["chat_id": 0, "message_id": 0, "origin": ["@type": "messageOriginHiddenUser", "sender_name": "Olga"], "content": ["@type": "messagePhoto", "photo": ["@type": "photo", "sizes": []] as [String: Any]] as [String: Any]])

        let now = t - 3 * 86_400 // `ago` counts from there
        func date(_ line: String, _ part: String, _ time: Int, _ form: [String: Any]?) -> [String: Any] {
            let r = (line as NSString).range(of: part)
            var type: [String: Any] = ["@type": "textEntityTypeDateTime", "unix_time": time]
            if let form { type["formatting_type"] = form }
            return ["@type": "textEntity", "offset": r.location, "length": r.length, "type": type]
        }
        func form(_ time: String, _ date: String, _ weekday: Bool) -> [String: Any] {
            ["@type": "dateTimeFormattingTypeAbsolute", "time_precision": ["@type": "dateTimePartPrecision" + time] as [String: Any],
             "date_precision": ["@type": "dateTimePartPrecision" + date] as [String: Any], "show_day_of_week": weekday]
        }
        let call = "The call is on DATE1, that is IN, or DATE2 in short. Sign before DATE3, and some day as I wrote it."
        let day = (now / 86_400 + 5) * 86_400 + 9 * 3600
        message(call, [date(call, "DATE1", day, form("Short", "Long", true)), date(call, "IN", day, ["@type": "dateTimeFormattingTypeRelative"]),
                       date(call, "DATE2", day, form("None", "Short", true)), date(call, "DATE3", day, form("Long", "None", false)), date(call, "some day", day, nil)], ago: 300)
        return result
    }
}

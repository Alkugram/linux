import Foundation
import TDClient

/// What a message answers besides a message of its own chat: the quoted part, or a message of another chat (TDLib's
/// messageReplyToMessage with `quote`, `origin` and `content`).
extension HistoryMessage {
    public var reply: TDObject? { replyJSON.flatMap(ContentCache.object) }

    /// A part of the replied message; `position` is where it starts in that message's text, as the sender's app saw it.
    public struct ReplyQuote: Equatable {
        public var text: FormattedText
        public var position: Int
    }

    /// The quoted part, when the sender chose it (a server also sends the beginning of a long message as one).
    public var replyQuote: ReplyQuote? {
        guard let quote = reply?.object("quote"), quote.bool("is_manual"), let text = quote.object("text"), text.string("text")?.isEmpty == false else { return nil }
        return ReplyQuote(text: FormattedText(text), position: Int(quote.int("position") ?? 0))
    }

    /// The message of another chat this one answers, as far as TDLib tells: its author and what it says.
    public var repliedElsewhere: HistoryMessage? {
        guard let reply, replyTo == nil else { return nil }
        var fields: [String: Any] = ["@type": "message", "id": reply.int("message_id") ?? 0, "chat_id": reply.int("chat_id") ?? 0,
                                     "date": reply.int("origin_send_date") ?? 0]
        fields["content"] = reply.object("content")?.fields ?? ["@type": "messageText", "text": reply.object("quote")?.object("text")?.fields ?? ["@type": "formattedText", "text": ""]] as [String: Any]
        let origin = reply.object("origin")
        var hidden: String?
        switch origin?.type {
        case "messageOriginUser": fields["sender_id"] = ["@type": "messageSenderUser", "user_id": origin?.int("sender_user_id") ?? 0] as [String: Any]
        case "messageOriginHiddenUser": hidden = origin?.string("sender_name")
        case "messageOriginChat": fields["sender_id"] = ["@type": "messageSenderChat", "chat_id": origin?.int("sender_chat_id") ?? 0] as [String: Any]
        case "messageOriginChannel": fields["sender_id"] = ["@type": "messageSenderChat", "chat_id": origin?.int("chat_id") ?? 0] as [String: Any]
        default: if let chat = reply.int("chat_id"), chat != 0 { fields["sender_id"] = ["@type": "messageSenderChat", "chat_id": chat] as [String: Any] }
        }
        var message = HistoryMessage(TDObject(fields))
        message.senderName = hidden
        return message
    }

    /// What a click on the reply does: "reply:<id>" shows that message; "quoted:<id>" asks this message for the quote
    /// and the chat.
    public var replyTarget: String? {
        if replyJSON != nil { return "quoted:\(id)" }
        return replyTo.map { "reply:\($0)" }
    }

    /// Where a quote is in the text now: at its position, else the nearest place with the same words
    /// (chatQuoteTextRange); nil when the text no longer has them.
    public static func range(of quote: String, near position: Int?, in text: String) -> Range<Int>? {
        let text = text as NSString
        guard !quote.isEmpty else { return nil }
        var best: NSRange?, from = 0
        while from < text.length {
            let found = text.range(of: quote, options: .literal, range: NSRange(location: from, length: text.length - from))
            guard found.location != NSNotFound else { break }
            if let position, let last = best, abs(found.location - position) >= abs(last.location - position) { break }
            best = found
            guard position != nil else { break }
            from = found.location + 1
        }
        return best.flatMap { Range($0) }
    }
}

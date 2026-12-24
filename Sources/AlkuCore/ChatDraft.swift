import Foundation
import TDClient

/// A chat's draft as the composer keeps it: the text and the message it replies to (TDLib's `draftMessage`).
public struct ChatDraft: Equatable {
    public var content: FormattedText
    public var reply: SendOptions.Reply?
    public var replyTo: Int64? { if case let .message(id, _, _)? = reply { return id } else { return nil } }
    public var text: String { content.text }

    public init(text: String = "", replyTo: Int64? = nil) { self.init(FormattedText(text), replyTo: replyTo) }

    public init(_ content: FormattedText, replyTo: Int64? = nil) { self.init(content, reply: replyTo.map { .message($0) }) }

    public init(_ content: FormattedText, reply: SendOptions.Reply?) {
        self.content = content
        self.reply = reply
    }

    /// Formatting and the reply count by what they mean: TDLib gives them back with more fields than they were sent with.
    public static func == (a: ChatDraft, b: ChatDraft) -> Bool {
        func place(_ draft: ChatDraft) -> String {
            guard case let .message(id, chat, quote)? = draft.reply else { return "" }
            return "\(id) \(chat ?? 0) \(quote.map { "\($0.position) \($0.text)" } ?? "")"
        }
        return a.text == b.text && place(a) == place(b) && a.content.formatted.runs == b.content.formatted.runs
    }

    /// Nothing worth keeping (a text of spaces is no draft on the Mac either).
    public var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && replyTo == nil }

    /// Reads TDLib's `draftMessage`: `content` is a `draftMessageContentText` (voice, video and rich drafts have no
    /// plain text and read as empty). `input_message_text` is what older TDLib versions sent.
    public init(_ draft: TDObject?) {
        content = FormattedText(draft?.object("content")?.object("text") ?? draft?.object("input_message_text")?.object("text"))
        reply = SendOptions.Reply(draft?.object("reply_to"))
    }

    /// `draftMessage` for setChatDraftMessage; nil (no draft) when empty.
    public func td(date: Int = Int(Date().timeIntervalSince1970)) -> [String: Any]? {
        guard !isEmpty else { return nil }
        var fields: [String: Any] = [
            "@type": "draftMessage", "date": date,
            "content": ["@type": "draftMessageContentText", "text": content.td],
        ]
        if let reply { fields["reply_to"] = reply.td }
        return fields
    }
}

extension ChatSummary {
    /// Whether the draft is one the composer cannot show (a recorded voice or video message, a rich message): it is
    /// left alone rather than replaced by an empty text.
    public var hasForeignDraft: Bool {
        guard let content = draft?.object("content") else { return false }
        return content.type != "draftMessageContentText"
    }
}

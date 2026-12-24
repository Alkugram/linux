import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// Summarize in a long message's menu (ChatLiveTranslateContext.summarize): its text shimmers while Telegram writes the
/// summary, then the summary stands in its place under a block a click on which brings the message back. Kept only while the
/// app runs, as on the Mac; nothing is asked before the menu's item is picked.
public final class MessageSummaries {
    enum State { case loading, done(TDObject) }

    private let account: Account
    private let history: ChatHistoryLibrary
    private let strings: Strings
    /// The language the open chat is translated to now, and its tone.
    private let translatesTo: (Int64) -> (code: String, tone: String)?
    /// By "<chat>:<message>:<edit date>": an edited message shows its new text.
    private var states: [String: State] = [:]
    private var answers: [String: TDObject] = [:]

    public var onToast: ((String) -> Void)?
    /// The message's text changed its height: the Mac scrolls to it.
    public var onChanged: ((Int64) -> Void)?

    public init(account: Account, history: ChatHistoryLibrary, translation: ChatTranslation?, strings: Strings) {
        self.account = account
        self.history = history
        self.strings = strings
        translatesTo = { [weak translation] chat in translation?.target(chat) }
        let before = history.display
        history.display = { [weak self] message in self?.shown(message) ?? before?(message) ?? message }
        history.summarized = { [weak self] message in
            switch self?.states[Self.key(message)] {
            case .loading: return .loading
            case .done: return .done
            case nil: return nil
            }
        }
    }

    static func key(_ message: HistoryMessage) -> String { "\(message.chatId):\(message.id):\(message.editDate)" }

    /// Telegram says of a message that it can be summed up (summary_language_code); never one of a secret chat.
    public func offers(_ message: HistoryMessage) -> Bool {
        message.id > 0 && message.summaryLanguage?.isEmpty == false && !HistoryStore.isSecret(message.chatId) && message.deletedAt == nil
            && message.formattedText != nil && states[Self.key(message)] == nil
    }

    private func shown(_ message: HistoryMessage) -> HistoryMessage? {
        guard !states.isEmpty, case let .done(text)? = states[Self.key(message)] else { return nil }
        return message.withText(text)
    }

    public func summarize(_ message: HistoryMessage) {
        guard offers(message) else { return }
        let key = Self.key(message), target = translatesTo(message.chatId)
        let answer = "\(key):\(target?.code ?? ""):\(target?.tone ?? "")"
        if let known = answers[answer] {
            finish(key, known, message.id)
            return
        }
        states[key] = .loading
        history.setNeedsUpdate()
        account.client.send(TDObject("summarizeMessage", ["chat_id": message.chatId, "message_id": message.id, "translate_to_language_code": target?.code ?? "", "tone": target?.tone ?? ""])) { [weak self] result in
            guard let self, case .loading? = self.states[key] else { return } // brought back meanwhile
            guard result.type == "formattedText", result.string("text")?.isEmpty == false else {
                self.states[key] = nil
                self.history.setNeedsUpdate()
                let flood = result.int("code") == 429 || result.string("message")?.contains("FLOOD") == true && result.string("message")?.contains("PREMIUM") != true
                self.onToast?(flood ? self.strings("Login.FloodWait", fallback: "Please wait a moment and try again.") : self.strings("UnknownError", fallback: "An error occurred. Please try again later."))
                return
            }
            self.answers[answer] = result
            self.finish(key, result, message.id)
        }
    }

    private func finish(_ key: String, _ text: TDObject, _ message: Int64) {
        states[key] = .done(text)
        history.setNeedsUpdate()
        onChanged?(message)
    }

    /// Back to the message as it was written ("summary:<chat>:<message>").
    public func clear(chat: Int64, message: Int64) {
        let prefix = "\(chat):\(message):"
        guard let key = states.keys.first(where: { $0.hasPrefix(prefix) }) else { return }
        states[key] = nil
        history.setNeedsUpdate()
        onChanged?(message)
    }
}

extension ChatHistoryLibrary {
    public enum Summarized { case loading, done }

    /// The Mac's shimmer over a text, for its record's "f" ("tf").
    func shimmer(_ message: HistoryMessage) -> Value {
        guard case .loading? = summarized?(message) else { return .null }
        return .record(["th": .bool(true)])
    }

    /// SummarizeReplyModel: "AI Summary" over "Click to see original text", with the Cocoon mark at the right. It stands in the
    /// place of the message's own reply.
    func summaryBlock(_ message: HistoryMessage, incoming: Bool, maxWidth: CGFloat) -> Reply? {
        guard summarized?(message) != nil else { return nil }
        let tones = replyTones(author: message.senderId, incoming: incoming)
        let room = max(20, maxWidth - 8 - 6 - Self.cocoonRoom)
        func line(_ id: String, _ text: String, _ font: LoomShapedFont, _ color: RGBA) -> HostTexts.Shaped {
            texts.shape("\(id)\(message.chatId):\(message.id)", [TextPiece(Self.oneLine(text, font, room), font, color)], maxWidth: 10_000)
        }
        let name = line("sn", strings("AISummary.Title", fallback: "AI Summary"), nameFont, tones.main)
        let text = line("st", strings("AISummary.ClickToSeeOriginal", fallback: "Click to see original text"), bodyFont, tones.main.withAlpha(0.8 * tones.main.a))
        var reply = Reply(name: name, text: text, width: min(maxWidth, max(name.size.width, text.size.width) + 8 + 6 + Self.cocoonRoom), tones: tones)
        reply.isSummary = true
        return reply
    }

    /// What the mark takes: 16 points, 4 from the edge.
    static let cocoonRoom: CGFloat = 20
}

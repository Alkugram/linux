import AlkuCore
import Foundation
import LoomCore
import TDClient

/// One open translation of a message: the `translate` library for the Mac's translate.modal.loom
/// (TranslateLoomLibrary). The editor half belongs to the composer (AIEditorSession).
public final class TranslateSession {
    let translation: ChatTranslation
    let message: HistoryMessage
    let source: TDObject
    /// Whether the text may be copied (not in protected chats).
    let canCopy: Bool
    public var onCopy: ((String) -> Void)?

    private(set) var from: String?
    private(set) var to: String
    private(set) var tone: String
    private(set) var translated: TDObject?
    private(set) var failure = ""
    private var revealed: Bool
    private var isTranslating = false
    private var generation = 0
    private var emit: ((Value) -> Void)?

    public init?(_ message: HistoryMessage, translation: ChatTranslation, canCopy: Bool = true) {
        guard let text = message.formattedText else { return nil }
        self.translation = translation
        self.message = message
        self.canCopy = canCopy
        source = text
        from = Language.detect(ChatTranslation.plain(text))
        let app = translation.appLanguage
        // A text already in the app's language goes to English.
        let wanted = translation.pair(message.chatId)?.to ?? app
        to = from.map { Language.same($0, wanted) } == true ? (Language.same(wanted, "en") ? "ru" : "en") : wanted
        tone = translation.settings.string("translate.tone") ?? "neutral"
        revealed = false
    }

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("translate.state") { [weak self] _, _, emit in
            self?.emit = emit
            self?.publish()
            // Asked once, however often the document takes the source up.
            if self?.generation == 0 { self?.start() }
            return { self?.emit = nil }
        }
        libraries.implement("translate.languageMenu") { [weak self] args in
            guard let self else { return .list([]) }
            return Self.languageMenu(self.translation, selected: args.first?.asString ?? "")
        }
        func action(_ name: String, _ body: @escaping (TranslateSession, String) -> Void) {
            libraries.implementAction("translate." + name) { [weak self] args, call in
                if let self { body(self, args.first?.text ?? "") }
                call.reply()
            }
        }
        action("setFrom") { $0.from = $1; $0.publish() }
        action("setTo") { session, code in
            guard session.to != code else { return }
            session.to = code
            session.start()
        }
        action("setTone") { session, tone in
            guard session.tone != tone else { return }
            session.tone = tone
            session.translation.settings.set("translate.tone", tone)
            session.start()
        }
        action("revealFrom") { session, _ in session.revealed = true; session.publish() }
        action("copyTranslation") { session, _ in
            if session.canCopy, let text = session.translated?.string("text") { session.onCopy?(text) }
        }
        action("translateEntireChat") { session, _ in session.translation.turnOn(session.message.chatId, to: session.to, tone: session.tone) }
    }

    static func languageMenu(_ translation: ChatTranslation, selected: String) -> Value {
        .list(translation.sorted(first: [selected]).map { language in
            .record(["id": .string(language.code), "title": .string(translation.strings(language.key, fallback: language.name)), "checked": .bool(Language.same(language.code, selected))])
        })
    }

    /// Asks TDLib for the translation; a later choice drops an earlier answer.
    func start() {
        generation += 1
        let asked = generation
        isTranslating = true
        failure = ""
        publish()
        translation.account.client.send(TDObject("translateMessageText", ["chat_id": message.chatId, "message_id": message.id, "to_language_code": to,
                                                                          "tone": tone == "neutral" ? "" : tone])) { [weak self] result in
            guard let self, self.generation == asked else { return }
            self.isTranslating = false
            if result.type == "formattedText" { self.translated = result } else {
                self.translated = nil
                self.failure = result.string("message") ?? "error"
                self.translation.onToast?(self.translation.strings("UnknownError", fallback: "An error occurred. Please try again later."))
                print("alkugram: translation failed: \(self.failure)")
            }
            self.publish()
        }
    }

    /// More than two lines of the card's text, roughly: the Mac measures them.
    private var isLong: Bool {
        let text = source.string("text") ?? ""
        return text.count > 90 || text.filter { $0 == "\n" }.count > 1
    }

    func publish() {
        let strings = translation.strings, chat = message.chatId
        let offersChat = translation.pair(chat) != nil && !translation.isOn(chat)
        let restriction = canCopy ? "" : ChatHistoryLibrary.isBroadcast(translation.account.store.chats[chat]) ? "channel"
            : ChatHistoryLibrary.isGroup(translation.account.store.chats[chat]) ? "group" : "chat"
        func key(_ code: String?) -> Value { code.flatMap(Language.find).map { .string($0.key) } ?? .null }
        let tones: [(String, String)] = [("formal", "Formal"), ("neutral", "Neutral"), ("casual", "Casual")]
        emit?(.record([
            "ready": .bool(true), "isInputMode": .bool(false), "dismissOnly": .bool(offersChat || !canCopy), "hasSend": .bool(false), "hasTranslateEntireChat": .bool(offersChat),
            "isRich": .bool(false), "mode": .string("translate"), "copyRestrictionKind": .string(restriction), "canCopy": .bool(canCopy),
            "fromCode": .string(from ?? ""), "fromLanguageKey": key(from), "fromBodySpans": .null, "fromMoreSpans": .null, "fromBodyWidth": .null, "fromMoreHeight": .num(18),
            "fromSpans": RichSpans.spans(source), "fromRichKey": .string(""), "fromRevealed": .bool(revealed || !isLong), "fromCanReveal": .bool(!revealed && isLong),
            "toCode": .string(to), "toLanguageKey": key(to), "toneId": .string(tone), "isDefaultTone": .bool(tone == "neutral"), "savedTone": .null,
            "tones": .list(tones.map { id, name in .record(["id": .string(id), "title": .string(strings("ChatHeader.Tone." + name, fallback: name))]) }),
            "styles": .list([]), "styleId": .string(""), "selectedAuthor": .string(""), "customPrompt": .string(""), "emojify": .bool(false), "limitExceeded": .bool(false),
            "isTranslating": .bool(isTranslating), "hasTranslated": .bool(translated != nil), "translatedSpans": RichSpans.spans(translated), "translatedRichKey": .string(""),
            "loadingSpans": RichSpans.spans(translated ?? source, oneLine: true),
            "hasAlwaysUse": .bool(false), "alwaysUse": .bool(false), "canToggleAlwaysUse": .bool(false),
        ]))
    }
}

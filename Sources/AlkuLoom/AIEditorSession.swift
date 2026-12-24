import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The AI editor of the composer: the Mac's translate.modal.loom in input mode (TranslateLoomLibrary.Session with `onUse`).
/// It opens with the text as it is; a text goes to Telegram only when a tab, a style, a language or "emojify" is pressed.
public final class AIEditorSession {
    enum Mode: String { case translate, style, fix }
    struct Key: Hashable { var mode: Mode, to = "", style = "", emoji = false }

    let account: Account, strings: Strings, translation: ChatTranslation, styles: TextStyles
    /// What was in the field; given back untouched when nothing was changed.
    let draft: FormattedText
    /// The chat "Always use in this chat" is for; nil without that switch (an edited message, a room).
    let chat: Int64?
    /// The text for the field, and whether it is sent at once.
    public var onApply: ((FormattedText, _ send: Bool) -> Void)?
    public var onCopy: ((String) -> Void)?
    public var onNotice: ((_ title: String, _ text: String) -> Void)?
    public var onPremium: (() -> Void)?
    public var onAbout: (() -> Void)?
    public var onShare: ((_ link: String) -> Void)?
    /// Opens the style's form; nil: a new one.
    public var onEditStyle: ((TextStyles.Style?) -> Void)?
    public var onTooltip: ((_ element: String, _ text: String) -> Void)?
    public var onAlwaysUseFailed: (() -> Void)?

    private let source: FormattedText
    private(set) var mode = Mode.style
    private(set) var from: String?
    private(set) var to: String
    private(set) var tone = "neutral"
    private(set) var style = ""
    private(set) var emojify = false
    private(set) var result: FormattedText?
    private(set) var isLoading = false
    private(set) var limitExceeded = false
    private(set) var alwaysUse = false
    private var revealed: Bool
    private var cache: [Key: FormattedText] = [:]
    private var generation = 0
    private var emit: ((Value) -> Void)?
    private var unobserve: (() -> Void)?
    private var started = false

    static let languageKey = "translate.input.to"

    public init(_ draft: FormattedText, account: Account, translation: ChatTranslation, styles: TextStyles, chat: Int64?) {
        self.account = account
        self.translation = translation
        self.styles = styles
        self.draft = draft
        self.chat = chat
        strings = translation.strings
        source = FormattedText(draft.text, entities: draft.entities.filter { $0.object("type")?.type != "textEntityTypeDateTime" })
        from = Language.detect(draft.text)
        to = translation.settings.string(Self.languageKey) ?? translation.appLanguage
        revealed = false
        guard let chat, let saved = Self.parameters(chat, account) else { return }
        alwaysUse = true
        emojify = saved.bool("add_emojis")
        let name = saved.string("style_name") ?? "", language = saved.string("translate_to_language_code") ?? ""
        if saved.bool("fix_text") { mode = .fix } else if !language.isEmpty { mode = .translate; to = language; tone = name.isEmpty ? "neutral" : name } else { style = name }
    }

    deinit { unobserve?() }

    static func parameters(_ chat: Int64, _ account: Account) -> TDObject? { account.store.chats[chat]?.raw.object("text_composition_parameters") }

    private var key: Key {
        switch mode {
        case .translate: return Key(mode: mode, to: to, style: tone == "neutral" ? "" : tone, emoji: emojify)
        case .style: return Key(mode: mode, style: style, emoji: emojify)
        case .fix: return Key(mode: mode)
        }
    }

    /// The request for a text: fixTextWithAi or composeTextWithAi.
    static func request(_ text: FormattedText, fix: Bool, to: String, style: String, emoji: Bool) -> TDObject {
        if fix { return TDObject("fixTextWithAi", ["text": text.td]) }
        return TDObject("composeTextWithAi", ["text": text.td, "translate_to_language_code": to, "style_name": style, "add_emojis": emoji])
    }

    /// The answer's text; nil when it failed.
    static func answer(_ answer: TDObject) -> FormattedText? {
        let text = answer.type == "fixedText" ? answer.object("text") : answer.type == "formattedText" ? answer : nil
        return text.map { FormattedText($0) }
    }

    static func isLimit(_ answer: TDObject) -> Bool { answer.string("message")?.hasPrefix("AICOMPOSE_FLOOD_PREMIUM") == true }

    func ask() {
        guard !limitExceeded else { return }
        generation += 1
        let key = key, asked = generation
        // No style and no emoji: the text as it is.
        if key == Key(mode: .style) { isLoading = false; result = source; return publish() }
        if let known = cache[key] { isLoading = false; result = known; return publish() }
        isLoading = true
        publish()
        account.client.send(Self.request(source, fix: mode == .fix, to: key.to, style: key.style, emoji: key.emoji)) { [weak self] answer in
            guard let self, self.generation == asked else { return }
            self.isLoading = false
            if let text = Self.answer(answer) {
                self.result = text.isEmpty ? self.source : text
                self.cache[key] = self.result
            } else {
                self.result = self.source
                if Self.isLimit(answer) { self.limitExceeded = true } else {
                    self.onNotice?("", self.strings("UnknownError", fallback: "An error occurred. Please try again later."))
                }
            }
            self.publish()
        }
    }

    // MARK: Always use in this chat

    private var parameters: [String: Any]? {
        var fields: [String: Any] = ["@type": "textCompositionParameters", "translate_to_language_code": "", "style_name": "", "add_emojis": emojify, "fix_text": false]
        switch mode {
        case .translate: fields["translate_to_language_code"] = to; fields["style_name"] = tone == "neutral" ? "" : tone
        case .style:
            guard !style.isEmpty || emojify else { return nil }
            fields["style_name"] = style
        case .fix: fields["add_emojis"] = false; fields["fix_text"] = true
        }
        return fields
    }

    /// Tells Telegram; when it refuses, the switch goes back.
    private func saveAlwaysUse(was: Bool) {
        guard let chat, alwaysUse ? parameters != nil : was else { return }
        let on = alwaysUse, fields: Any = on ? parameters ?? [:] : NSNull(), store = account.store
        account.client.send(TDObject("setChatTextCompositionParameters", ["chat_id": chat, "text_composition_parameters": fields])) { [weak self] answer in
            guard answer.type == "error" else {
                store.apply(TDObject("updateChatTextCompositionParameters", ["chat_id": chat, "text_composition_parameters": fields]))
                return
            }
            guard let self, self.alwaysUse == on else { return }
            self.alwaysUse = was
            self.publish()
            self.onAlwaysUseFailed?()
        }
    }

    /// A choice of the user's: asks for its text, and becomes the chat's when the chat always uses it.
    private func choose(_ change: () -> Void) {
        let before = key
        change()
        ask()
        if alwaysUse, key != before { saveAlwaysUse(was: true) }
    }

    // MARK: The document

    private var actions: [String: (AIEditorSession, [Value]) -> Void] = [:]
    func perform(_ name: String, _ args: [Value] = []) { actions[name]?(self, args) }

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("translate.state") { [weak self] _, _, emit in
            guard let self else { return {} }
            self.emit = emit
            if self.unobserve == nil { self.unobserve = self.styles.observe { [weak self] in self?.publish() } }
            if self.started { self.publish() } else { self.started = true; self.ask() }
            return { [weak self] in self?.emit = nil }
        }
        libraries.implement("translate.languageMenu") { [weak self] args in
            guard let self else { return .list([]) }
            return TranslateSession.languageMenu(self.translation, selected: args.first?.asString ?? "")
        }
        func action(_ name: String, _ body: @escaping (AIEditorSession, [Value]) -> Void) {
            actions[name] = body
            libraries.implementAction("translate." + name) { [weak self] args, call in
                self?.perform(name, args)
                call.reply()
            }
        }
        action("setMode") { me, args in if let mode = Mode(rawValue: args.first?.text ?? "") { me.choose { me.mode = mode } } }
        action("setFrom") { me, args in me.from = args.first?.text; me.publish() }
        action("setTo") { me, args in
            guard let code = args.first?.asString else { return }
            me.translation.settings.set(Self.languageKey, code)
            me.choose { me.to = code }
        }
        action("setTone") { me, args in me.choose { me.tone = args.first?.text ?? "neutral" } }
        action("setStyle") { me, args in me.choose { me.style = args.first?.text ?? "" } }
        action("toggleEmojify") { me, _ in me.choose { me.emojify.toggle() } }
        action("setCustomPrompt") { _, _ in } // only for rich texts, which the composer has not
        action("revealFrom") { me, _ in me.revealed = true; me.publish() }
        action("copyTranslation") { me, _ in if let text = me.result?.text { me.onCopy?(text) } }
        action("translateEntireChat") { _, _ in }
        action("toggleAlwaysUse") { me, _ in
            guard me.alwaysUse || me.parameters != nil else { return }
            me.alwaysUse.toggle()
            me.publish()
            me.saveAlwaysUse(was: !me.alwaysUse)
        }
        action("apply") { me, args in
            guard let result = me.result, !me.isLoading else { return }
            me.onApply?(result == me.source ? me.draft : result, args.first?.isTruthy == true)
        }
        action("openAboutCocoon") { me, _ in me.onAbout?() }
        action("openPremium") { me, _ in me.onPremium?() }
        action("createStyle") { me, _ in me.onEditStyle?(nil) }
        action("editStyle") { me, args in if let style = me.styles.style(args.first?.text ?? ""), style.isOwn { me.onEditStyle?(style) } }
        action("shareStyle") { me, args in if let id = args.first?.asString { me.onShare?("https://t.me/addstyle/" + id) } }
        action("deleteStyle") { me, args in
            guard args.count > 1 else { return }
            let id = args[0].text
            me.styles.delete(id, forAll: args[1].isTruthy)
            if me.style == id { me.choose { me.style = "" } }
        }
        action("showStyleTooltip") { me, args in if args.count > 1 { me.onTooltip?(args[0].text, args[1].text) } }
        action("showLimitNotice") { me, _ in
            me.onNotice?(me.strings("Translate.DailyLimitReached", fallback: "Daily limit reached"),
                         me.strings("Translate.DailyLimitInfo", fallback: "Get Telegram Premium for 50x more text edits per day."))
        }
    }

    private func author(_ style: TextStyles.Style) -> String { style.author == 0 ? "" : account.store.users[style.author]?.username ?? "" }

    func publish() {
        func key(_ code: String?) -> Value { code.flatMap(Language.find).map { .string($0.key) } ?? .null }
        let shown = styles.all, tones = styles.official, text = TDObject("formattedText", source.td), result = result.map { TDObject("formattedText", $0.td) }
        let isLong = source.text.count > 90 || source.text.contains("\n")
        let savedTone = tone != "neutral" && !tones.contains { $0.id == tone }
        emit?(.record([
            "ready": .bool(true), "isInputMode": .bool(true), "dismissOnly": .bool(false), "hasSend": .bool(true), "hasTranslateEntireChat": .bool(false),
            "isRich": .bool(false), "mode": .string(mode.rawValue), "copyRestrictionKind": .string(""), "canCopy": .bool(true),
            "fromCode": .string(from ?? ""), "fromLanguageKey": key(from), "fromBodySpans": .null, "fromMoreSpans": .null, "fromBodyWidth": .null, "fromMoreHeight": .num(18),
            "fromSpans": RichSpans.spans(text, oneLine: !revealed), "fromRichKey": .string(""), "fromRevealed": .bool(revealed || !isLong), "fromCanReveal": .bool(!revealed && isLong),
            "toCode": .string(to), "toLanguageKey": key(to), "toneId": .string(tone), "isDefaultTone": .bool(tone == "neutral"),
            "savedTone": savedTone ? .record(["title": styles.style(tone)?.title.map(Value.string) ?? .null]) : .null,
            "tones": .list(tones.map { .record(["id": .string($0.id), "title": $0.title.map(Value.string) ?? .null]) }),
            "styles": .list(shown.map { style in
                .record(["id": .string(style.id), "title": style.title.map(Value.string) ?? .null, "fileId": .string(style.emoji == 0 ? "" : "\(style.emoji)"), "isCustom": .bool(style.isCustom),
                         "isAuthor": .bool(style.isOwn), "slug": .string(style.isCustom ? style.id : ""), "authorUsername": .string(author(style))])
            }),
            "styleId": .string(style), "selectedAuthor": .string(mode == .style ? styles.style(style).map(author) ?? "" : ""), "customPrompt": .string(""),
            "emojify": .bool(emojify), "limitExceeded": .bool(limitExceeded),
            "isTranslating": .bool(isLoading), "hasTranslated": .bool(self.result != nil), "translatedSpans": RichSpans.spans(result), "translatedRichKey": .string(""),
            "loadingSpans": isLoading ? RichSpans.spans(result ?? text, oneLine: true) : .list([]),
            "hasAlwaysUse": .bool(chat != nil), "alwaysUse": .bool(alwaysUse), "canToggleAlwaysUse": .bool(alwaysUse || parameters != nil),
        ]))
    }
}

/// The form of a text style (ai.style.edit.loom, AIStyleLoomLibrary).
public final class AIStyleEditor {
    let styles: TextStyles, style: TextStyles.Style?, strings: Strings
    /// Opens the emoji panel at an element of the form; the answer is a custom emoji.
    public var pickEmoji: ((_ element: String, _ picked: @escaping (Int64) -> Void) -> Void)?
    public var onNotice: ((_ text: String, _ premium: Bool) -> Void)?
    public var isPremium: () -> Bool = { false }
    /// Runs one of the form's events.
    public var send: ((_ event: String, _ args: [Value]) -> Void)?

    public init(_ style: TextStyles.Style?, styles: TextStyles, strings: Strings) {
        self.style = style
        self.styles = styles
        self.strings = strings
    }

    public var state: [String: Value] {
        var state: [String: Value] = ["titleMax": .int(styles.titleMax), "promptMax": .int(styles.promptMax), "canDelete": .bool(style != nil),
                                      "button": .record(["title": .string(style == nil ? "AIStyleModal.Create" : "AIStyleModal.Save")])]
        if let style {
            state["name"] = .string(style.title ?? "")
            state["instructions"] = .string(style.prompt)
            state["displayAuthor"] = .bool(style.author != 0)
            state["fileId"] = .string(style.emoji == 0 ? "" : "\(style.emoji)")
        }
        return state
    }

    public func install(into libraries: LoomLibraries) {
        libraries.implementAction("aiStyle.pickEmoji") { [weak self] args, call in
            if args.count > 1 { self?.pickEmoji?(args[1].text) { self?.send?(args[0].text, [.string("\($0)")]) } }
            call.reply()
        }
        libraries.implementAction("aiStyle.save") { [weak self] args, call in
            defer { call.reply() }
            guard let self, args.count > 4, let emoji = Int64(args[4].text) else { return }
            self.styles.save(self.style?.id, title: args[1].text, emoji: emoji, prompt: args[2].text, showsAuthor: args[3].isTruthy) { failure in
                self.send?(args[0].text, [.bool(failure == nil)])
                switch failure {
                case nil: break
                case .savedLimit?:
                    let most = self.styles.savedMax
                    // The Mac names the limit with Premium too; TDLib tells only the user's own, 20 is the Mac's default.
                    self.onNotice?(self.isPremium() ? self.strings.plural("AIStyleModal.SavedLimitReached", most)
                        : self.strings.pluralTemplate("AIStyleModal.SavedLimitPremium", most).replacingOccurrences(of: "%1$d", with: "\(most)").replacingOccurrences(of: "%2$d", with: "20"), !self.isPremium())
                case .other?: self.onNotice?(self.strings("UnknownError", fallback: "An error occurred. Please try again later."), false)
                }
            }
        }
        libraries.implementAction("aiStyle.delete") { [weak self] args, call in
            if let self, let style = self.style { self.styles.delete(style.id, forAll: args.first?.isTruthy == true) }
            call.reply()
        }
    }
}

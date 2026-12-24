import AlkuCore
import Foundation
import LoomCore
import TDClient

/// Translating a whole chat, as Telegram for macOS does (ChatLiveTranslateContext, ChatTranslationMenu): the bar under
/// the header when the chat is mostly in another language, the messages on screen translated as they appear, and the
/// bar's menu with the language, the tone, "do not translate" and Hide. Translating one message opens TranslateSession.
///
/// What each chat was found to be in and the user's choices stay in the local settings; TDLib does the translating
/// (translateMessageText). Turning a chat's translation on needs Telegram Premium, like everywhere in Telegram.
public final class ChatTranslation {
    struct State: Equatable {
        var from = ""
        var to: String?
        var enabled = false
        var tone = ""
    }

    let account: Account
    let history: ChatHistoryLibrary
    let strings: Strings
    let settings: LocalSettings
    /// The messages on screen (the only ones translated).
    public var visible: (() -> [Int64])?
    /// The bar appeared, changed or went.
    public var onChange: (() -> Void)?
    public var onToast: ((String) -> Void)?
    /// Turned on without Premium.
    public var onPremium: (() -> Void)?
    /// Whether the user may translate whole chats.
    public lazy var isPremium: () -> Bool = { [account] in account.store.myId.flatMap { account.store.users[$0]?.isPremium } ?? false }

    private var states: [Int64: State] = [:]
    /// Chats whose language was looked for, by how many messages were there then.
    private var looked: [Int64: Int] = [:]
    /// Translations by message, edit, language and tone; nil while asked for or when it failed.
    private var results: [String: TDObject?] = [:]
    private var running = 0
    private var languages: [String: String?] = [:]
    private var scheduled = false

    public init(account: Account, history: ChatHistoryLibrary, strings: Strings, settings: LocalSettings = .shared) {
        self.account = account
        self.history = history
        self.strings = strings
        self.settings = settings
        for (id, value) in settings.value("translate.states") as? [String: [String: Any]] ?? [:] {
            guard let id = Int64(id), let from = value["from"] as? String else { continue }
            states[id] = State(from: from, to: value["to"] as? String, enabled: value["on"] as? Bool ?? false, tone: value["tone"] as? String ?? "")
        }
        history.display = { [weak self] in self?.display($0) ?? $0 }
    }

    // MARK: - Settings (Settings ▸ Language)

    var appLanguage: String { Language.normalize(strings.language) }
    /// "Translate entire chats": on unless turned off.
    public var translatesChats: Bool {
        get { settings.value("translate.chats") as? Bool ?? true }
        set { settings.set("translate.chats", newValue); changed() }
    }
    /// Languages the user reads; the app's own until they choose.
    public var ignored: [String] { (settings.value("translate.ignore") as? [String])?.nonEmpty ?? [appLanguage] }
    public func toggleIgnored(_ code: String) {
        var list = ignored
        if let index = list.firstIndex(where: { Language.same($0, code) }) { list.remove(at: index) } else { list.append(Language.normalize(code)) }
        settings.set("translate.ignore", list)
        changed()
    }
    func isIgnored(_ code: String) -> Bool { ignored.contains { Language.same($0, code) } }

    // MARK: - The chat

    private func save(_ chat: Int64, _ change: (inout State) -> Void) {
        guard var state = states[chat] else { return }
        change(&state)
        states[chat] = state
        settings.set("translate.states", Dictionary(uniqueKeysWithValues: states.map { id, state -> (String, Any) in
            var value: [String: Any] = ["from": state.from, "on": state.enabled, "tone": state.tone]
            if let to = state.to { value["to"] = to }
            return (String(id), value)
        }))
    }

    /// The language a chat is translated from and to, when it can be: mostly another language than the user reads.
    public func pair(_ chatId: Int64) -> (from: String, to: String)? {
        guard translatesChats, !HistoryStore.isSecret(chatId), let chat = account.store.chats[chatId], chat.id != account.store.myId, let state = states[chatId], !state.from.isEmpty, !isIgnored(state.from) else { return nil }
        let to = state.to ?? appLanguage
        return Language.same(state.from, to) ? nil : (state.from, to)
    }
    /// The bar is there: the chat can be translated and the bar was not hidden (chat.is_translatable).
    public func hasBar(_ chatId: Int64) -> Bool { pair(chatId) != nil && account.store.chats[chatId]?.raw.fields["is_translatable"] as? Bool != false }

    public func isOn(_ chatId: Int64) -> Bool {
        guard pair(chatId) != nil else { return false }
        if states[chatId]?.enabled == true { return isPremium() }
        // A channel's owner may have turned automatic translation on.
        guard states[chatId]?.to == nil, let id = account.store.chats[chatId]?.raw.object("type")?.int("supergroup_id") else { return false }
        return account.store.supergroups[id]?.bool("has_automatic_translation") == true && !turnedOff.contains(chatId)
    }
    private var turnedOff: Set<Int64> = []

    /// What an open chat is translated to at the moment; nil: it is shown as it is.
    func target(_ chatId: Int64) -> (code: String, tone: String)? {
        guard isOn(chatId), let pair = pair(chatId) else { return nil }
        return (pair.to, states[chatId]?.tone ?? "")
    }

    /// The bar's words for the open chat; nil: no bar.
    public func title(_ chatId: Int64) -> String? { hasBar(chatId) ? words(chatId) : nil }
    func words(_ chatId: Int64) -> String? {
        guard let pair = pair(chatId) else { return nil }
        if isOn(chatId) { return strings("Chat.Translate.ShowOriginal", fallback: "Show Original") }
        return strings("Chat.Translate.To", fallback: "Translate to %1$@").replacingOccurrences(of: "%1$@", with: name(pair.to)).replacingOccurrences(of: "%@", with: name(pair.to))
    }
    func name(_ code: String) -> String { Language.find(code).map { strings($0.key, fallback: $0.name) } ?? code }

    public func toggle(_ chatId: Int64) {
        if isOn(chatId) {
            turnedOff.insert(chatId)
            save(chatId) { $0.enabled = false }
        } else {
            guard isPremium() else { onPremium?(); return }
            turnedOff.remove(chatId)
            save(chatId) { $0.enabled = true }
        }
        changed()
    }

    /// Translate Entire Chat from a message's translation: the language picked there counts.
    func turnOn(_ chatId: Int64, to code: String, tone: String) {
        guard isPremium() else { onPremium?(); return }
        save(chatId) { $0.to = code; $0.tone = tone; $0.enabled = true }
        if account.store.chats[chatId]?.raw.fields["is_translatable"] as? Bool == false { setBar(chatId, true) }
        changed()
    }

    /// Hides (or brings back) the bar for this chat, on all of the user's devices.
    func setBar(_ chatId: Int64, _ shown: Bool) {
        account.client.send(TDObject("toggleChatIsTranslatable", ["chat_id": chatId, "is_translatable": shown])) { [weak self] result in
            guard let self else { return }
            if result.type == "error" { self.onToast?(result.string("message") ?? ""); return }
            self.account.store.apply(TDObject("updateChatIsTranslatable", ["chat_id": chatId, "is_translatable": shown]))
            self.changed()
        }
    }

    private func changed() {
        history.setNeedsUpdate()
        onChange?()
        setNeedsUpdate()
    }

    /// Looks at the open chat again soon: its language, and what on screen is to be translated.
    public func setNeedsUpdate() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.scheduled = false
            self?.update()
        }
    }

    public func update() {
        guard let chatId = history.chatId else { return }
        detect(chatId)
        translateVisible(chatId)
    }

    /// The commonest language of the newest 32 messages, when more than ten are there and five say something
    /// (chatTranslationState, mostFrequentLanguage). Found once and kept.
    private func detect(_ chatId: Int64) {
        guard translatesChats, !HistoryStore.isSecret(chatId), states[chatId] == nil else { return }
        let messages = account.history.messages(chatId)
        guard messages.count > 10, looked[chatId] != messages.count else { return }
        looked[chatId] = messages.count
        guard let language = Self.commonest(messages) else { return }
        states[chatId] = State(from: language)
        save(chatId) { _ in }
        if hasBar(chatId) { onChange?() }
    }

    static func commonest(_ messages: [HistoryMessage]) -> String? {
        var counts: [String: Int] = [:], total = 0
        for message in messages.suffix(32) where total < 16 && !message.isService {
            guard let text = message.formattedText.map(plain), text.count >= 10, let language = Language.detect(text) else { continue }
            counts[language, default: 0] += 1
            total += 1
        }
        guard total >= 5 else { return nil }
        return counts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    /// A text without its code, which is in no language.
    static func plain(_ formatted: TDObject) -> String {
        let text = NSMutableString(string: formatted.string("text") ?? "")
        let code = formatted.objects("entities").filter { ["textEntityTypeCode", "textEntityTypePre", "textEntityTypePreCode"].contains($0.object("type")?.type ?? "") }
        for entity in code.reversed() {
            let range = NSRange(location: Int(entity.int("offset") ?? 0), length: Int(entity.int("length") ?? 0))
            if NSMaxRange(range) <= text.length { text.deleteCharacters(in: range) }
        }
        return text as String
    }

    // MARK: - Messages

    /// Translate in a message's menu: it has text, not surely in a language the user reads (ChatMessageMenuItems).
    /// Never in a secret chat: Telegram's servers translate.
    public func offers(_ message: HistoryMessage) -> Bool {
        guard message.id > 0, !HistoryStore.isSecret(message.chatId), message.poll == nil, message.formattedText?.string("text")?.contains(where: \.isLetter) == true else { return false }
        return language(message).map { !isIgnored($0) } ?? true
    }

    private func key(_ message: HistoryMessage, _ to: String, _ tone: String) -> String { "\(message.chatId):\(message.id):\(message.editDate):\(to):\(tone)" }

    private func language(_ message: HistoryMessage) -> String? {
        let key = "\(message.chatId):\(message.id):\(message.editDate)"
        if let known = languages[key] { return known }
        let found = message.formattedText.flatMap { Language.detect(Self.plain($0)) }
        languages[key] = .some(found)
        return found
    }

    /// Own messages are translated only when they are surely in another language; others' unless they are in it already.
    func wants(_ message: HistoryMessage, to: String) -> Bool {
        guard !message.isService, message.id > 0, !HistoryStore.isSecret(message.chatId), message.deletedAt == nil, let text = message.formattedText,
              (text.string("text") ?? "").contains(where: \.isLetter) else { return false }
        let language = language(message)
        return message.isIncoming ? language.map { !Language.same($0, to) } ?? true : language.map { !Language.same($0, to) } ?? false
    }

    /// The message as it is drawn: translated once the translation is there.
    func display(_ message: HistoryMessage) -> HistoryMessage {
        guard isOn(message.chatId), let pair = pair(message.chatId), let text = results[key(message, pair.to, states[message.chatId]?.tone ?? "")] ?? nil else { return message }
        return message.withText(text)
    }

    private func translateVisible(_ chatId: Int64) {
        guard isOn(chatId), let pair = pair(chatId) else { return }
        let tone = states[chatId]?.tone ?? "", shown = Set(visible?() ?? [])
        // What replies on screen quote is translated too.
        let all = account.history.messages(chatId), quoted = Set(all.filter { shown.contains($0.id) }.compactMap(\.replyTo))
        for message in all.reversed() where running < 6 && (shown.contains(message.id) || quoted.contains(message.id)) {
            let key = key(message, pair.to, tone)
            guard results[key] == nil, wants(message, to: pair.to) else { continue }
            results[key] = .some(nil)
            running += 1
            account.client.send(TDObject("translateMessageText", ["chat_id": chatId, "message_id": message.id, "to_language_code": pair.to, "tone": tone])) { [weak self] result in
                guard let self else { return }
                self.running -= 1
                if result.type == "formattedText" {
                    self.results[key] = .some(result)
                    self.history.setNeedsUpdate()
                }
                self.setNeedsUpdate()
            }
        }
    }

    // MARK: - Menus

    /// The bar's ⋯ (chatTranslationSettingsMenu). "Powered by Cocoon" is left out: its page is not on Linux.
    public func menu(_ chatId: Int64) -> (items: [MenuItem], submenu: (MenuItem) -> MenuSubmenu?) {
        let hide = MenuItem("translate.hide", "Chat.Translate.Menu.Hide", "Hide", icon: "menu_clear_history")
        guard isPremium(), let pair = pair(chatId) else { return ([hide], { _ in nil }) }
        var items = [MenuItem("translate.to", "Chat.Translate.Menu.To", "Choose Another Language", icon: "menu_translate", submenu: true),
                     MenuItem("translate.tone", "ChatHeader.Tone", "Tone", icon: "menu_tune_fork", submenu: true)]
        items.append(MenuItem("translate.ignore", "", strings("Chat.Translate.Menu.DoNotTranslate", fallback: "Do Not Translate %@").replacingOccurrences(of: "%@", with: name(pair.from)), icon: "menu_restrict"))
        items.append(hide)
        return (items, { [weak self] item in self?.submenu(item.id, chatId) })
    }

    func submenu(_ id: String, _ chatId: Int64) -> MenuSubmenu? {
        switch id {
        case "translate.to":
            guard let pair = pair(chatId) else { return nil }
            let items = sorted(first: [appLanguage, pair.to]).map { MenuItem($0.code, "", strings($0.key, fallback: $0.name), icon: Language.same($0.code, pair.to) ? "menu_check_selected" : "") }
            return MenuSubmenu(items: items, title: { $0.fallback }) { [weak self] code in
                self?.save(chatId) { $0.to = code }
                self?.changed()
            }
        case "translate.tone":
            let tone = states[chatId]?.tone ?? ""
            let items = [("formal", "Formal"), ("neutral", "Neutral"), ("casual", "Casual")].map { id, name in
                MenuItem(id, "", strings("ChatHeader.Tone." + name, fallback: name), icon: (tone.isEmpty ? "neutral" : tone) == id ? "menu_check_selected" : "")
            }
            return MenuSubmenu(items: items, title: { $0.fallback }) { [weak self] tone in
                self?.save(chatId) { $0.tone = tone }
                self?.changed()
            }
        default: return nil
        }
    }

    /// Every language by its name, with these first.
    func sorted(first codes: [String]) -> [Language] {
        var list = Language.all.sorted { strings($0.key, fallback: $0.name).localizedStandardCompare(strings($1.key, fallback: $1.name)) == .orderedAscending }
        for code in codes.reversed() {
            guard let index = list.firstIndex(where: { Language.same($0.code, code) }) else { continue }
            list.insert(list.remove(at: index), at: 0)
        }
        return list
    }

    public func pick(_ item: String, _ chatId: Int64) {
        switch item {
        case "translate.hide":
            setBar(chatId, false)
            // The Mac's text points to the profile; here the chat menu's Translate brings the bar back.
            onToast?(strings("AlkuGram.Translate.Hidden", fallback: "The translation bar is hidden. Translate in the chat's ⋯ menu brings it back."))
        case "translate.ignore":
            if let from = pair(chatId)?.from, !isIgnored(from) { toggleIgnored(from) }
        case "translate.toggle":
            if account.store.chats[chatId]?.raw.fields["is_translatable"] as? Bool == false { setBar(chatId, true) }
            toggle(chatId)
        default: break
        }
    }

    /// Translate in the chat's ⋯ menu (chatTranslationMenuItem).
    public func chatMenuItems(_ chatId: Int64) -> [MenuItem] {
        pair(chatId) == nil ? [] : [MenuItem("translate", "VoiceOver.Common.Translate", "Translate", icon: "menu_translate", submenu: true)]
    }
    public func chatMenuSubmenu(_ item: String, _ chatId: Int64) -> MenuSubmenu? {
        guard item == "translate", let words = words(chatId) else { return nil }
        let menu = menu(chatId), shown = hasBar(chatId)
        let items = [MenuItem("translate.toggle", "", words, icon: "menu_translate"), .separator] + menu.items.filter { shown || $0.id != "translate.hide" }
        return MenuSubmenu(items: items, title: { [strings] in $0.key.isEmpty ? $0.fallback : strings($0.key, fallback: $0.fallback) }, submenu: menu.submenu) { [weak self] in self?.pick($0, chatId) }
    }
}

// MARK: - For AI tools (docs/mcp.md)

extension ChatTranslation {
    /// A chat's translation: nil while its language is not known, or it is one the user reads.
    public func state(_ chatId: Int64) -> (from: String, to: String, isOn: Bool, tone: String, isBarHidden: Bool)? {
        guard let pair = pair(chatId) else { return nil }
        let tone = states[chatId]?.tone ?? ""
        return (pair.from, pair.to, isOn(chatId), tone.isEmpty ? "neutral" : tone, !hasBar(chatId))
    }

    public func set(_ chatId: Int64, isOn: Bool?, to: String?, tone: String?, hidesBar: Bool?) {
        guard pair(chatId) != nil else { return }
        save(chatId) { state in
            if let to { state.to = Language.normalize(to) }
            if let tone { state.tone = tone }
        }
        if let isOn, isOn != self.isOn(chatId) { toggle(chatId) }
        if let hidesBar, hidesBar == hasBar(chatId) { setBar(chatId, !hidesBar) }
        changed()
    }

    public func setIgnored(_ codes: [String]) {
        guard !codes.isEmpty else { return }
        settings.set("translate.ignore", codes.map(Language.normalize))
        changed()
    }
}

extension Array {
    var nonEmpty: Self? { isEmpty ? nil : self }
}

import AlkuCore
import Foundation
import TDClient

/// AlkuGram's hidden messages (AlkuGramHidden on the Mac): this computer's key for the account, in the desktop's keyring; its
/// public half in AlkuGram's directory; other people's keys, and the ones seen first of each person, to warn when they change;
/// the chats whose texts are hidden. What is sent is an ordinary cover text with the sealed one behind it (AlkuGramHiddenCrypto).
@MainActor public final class HiddenMessages {
    /// The one of the open account; nil while AlkuGram's servers may not be asked: then every message shows its cover.
    nonisolated(unsafe) public static var shared: HiddenMessagesReader?

    static let registrationInterval: Double = 3 * 24 * 3600, retry: Double = 15 * 60
    /// UTF-16 units of a sealed message, under Telegram's 4096.
    static let lengthLimit = 4000
    private static let modeKey = "alkugram.hidden.modePeers", registeredKey = "alkugram.hidden.registeredAt.", pinnedKey = "alkugram.hidden.pinned."

    private let account: Account, service: AlkuGramService, settings: LocalSettings, keyring: Keyring?
    private let proof: () async -> String?
    let covers: HiddenCovers
    var now: () -> Double = { Date().timeIntervalSince1970 }
    private var key: Data?
    private var failedAt = -Double.infinity
    private var isPublishing = false
    /// Told when what is shown may have changed.
    public var onChange: (() -> Void)?
    /// Why this computer has no key, or the directory does not have it.
    public private(set) var problem: String?

    init(_ account: Account, service: AlkuGramService, settings: LocalSettings = .shared, keyring: Keyring?, proof: @escaping () async -> String?) {
        self.account = account
        self.service = service
        self.settings = settings
        self.keyring = keyring
        self.proof = proof
        covers = HiddenCovers(settings)
    }

    public var isOn: Bool { service.isOpen && AlkuGramSwitch.hiddenEnabled.isOn(in: settings) }
    private var me: Int64 { account.store.myId ?? 0 }
    var publicKey: Data? { key.flatMap(AlkuGramHiddenCrypto.publicKey) }

    // MARK: This computer's key

    /// `prompt`: the desktop may ask to unlock its keyring. A key is made only when the keyring says that it has none, and used
    /// only once it is kept: one that is lost takes the messages sealed for it along.
    private func loadKey(prompt: Bool) async -> Bool {
        if key != nil { return true }
        guard me != 0 else { return false }
        guard let keyring else { problem = Self.noKeyring; return false }
        let id = "hidden-\(me)"
        var found: Data?
        do {
            do { found = try await keyring.load(id: id, prompt: prompt) } catch KeyringError.notFound {
                guard let made = AlkuGramHiddenCrypto.newKey() else { return false }
                try await keyring.save(made, id: id, prompt: prompt)
                found = try await keyring.load(id: id, prompt: prompt)
            }
        } catch KeyringError.locked {
            problem = alkuL("Связка ключей закрыта: скрытые сообщения не прочитать и не отправить.", "The keyring is locked: hidden messages can be neither read nor sent.")
            return false
        } catch KeyringError.absent {
            problem = Self.noKeyring
            return false
        } catch {
            problem = "\(error)"
            return false
        }
        guard let found, AlkuGramHiddenCrypto.publicKey(of: found) != nil else { problem = alkuL("Ключ в связке ключей повреждён.", "The key in the keyring is damaged."); return false }
        key = found
        problem = nil
        reader = HiddenMessagesReader(key: found, blurs: AlkuGramSwitch.hiddenRevealOnHold.isOn(in: settings))
        onChange?()
        return true
    }
    private static var noKeyring: String {
        alkuL("Скрытым сообщениям нужна связка ключей рабочего стола (GNOME Keyring, KWallet или KeePassXC): ключ хранится только в ней.",
              "Hidden messages need the desktop’s keyring (GNOME Keyring, KWallet or KeePassXC): the key is kept only there.")
    }

    /// What opens messages while they are drawn.
    public private(set) var reader: HiddenMessagesReader?

    /// A setting changed.
    public func settingsChanged() {
        guard let key, isOn else { reader = nil; onChange?(); return }
        reader = HiddenMessagesReader(key: key, blurs: AlkuGramSwitch.hiddenRevealOnHold.isOn(in: settings))
        onChange?()
    }

    // MARK: The directory

    /// Loads (or makes) the key and publishes it, at most every three days; with the switch off takes it out again.
    public func update(force: Bool = false) async {
        guard service.isOpen, me != 0, !isPublishing, force || now() - failedAt > Self.retry else { return }
        isPublishing = true
        defer { isPublishing = false }
        failedAt = await publish() ? -.infinity : now()
        onChange?()
    }

    /// Whether this account's key has to be published, or taken out again.
    static func isDue(_ user: Int64, _ settings: LocalSettings, now: Double) -> Bool {
        let kept = settings.value(registeredKey + "\(user)") as? [String: Any]
        guard AlkuGramSwitch.hiddenEnabled.isOn(in: settings) else { return kept != nil }
        return now - ((kept?["time"] as? NSNumber)?.doubleValue ?? 0) >= registrationInterval
    }

    private func publish() async -> Bool {
        let place = Self.registeredKey + "\(me)", kept = settings.value(place) as? [String: Any]
        guard isOn else {
            guard kept != nil else { return true }
            guard await loadKey(prompt: false), await tell("/keys/remove", 204) else { return false }
            settings.set(place, nil)
            return true
        }
        guard await loadKey(prompt: false), let text = publicKey?.base64EncodedString() else { return false }
        if kept?["key"] as? String == text, now() - ((kept?["time"] as? NSNumber)?.doubleValue ?? 0) < Self.registrationInterval { return true }
        guard await tell("/keys/register", 204) else { return false }
        settings.set(place, ["key": text, "time": now()] as [String: Any])
        problem = nil
        return true
    }

    /// The public key and the proof of the account.
    private func tell(_ path: String, _ status: Int) async -> Bool {
        guard let text = publicKey?.base64EncodedString() else { return false }
        guard let initData = await proof() else {
            problem = alkuL("Telegram не подтвердил аккаунт через @\(AlkuGramProof.bot).", "Telegram did not confirm the account through @\(AlkuGramProof.bot).")
            return false
        }
        switch await service.request("POST", path, body: ["initData": initData, "publicKey": text]) {
        case let .failure(failure): problem = failure.description; return false
        case let .success(answer):
            if answer.status == status { return true }
            problem = "HTTP \(answer.status)"
            return false
        }
    }

    /// The published keys of these people. Those without hidden messages are absent; a directory that does not answer is an error.
    private func lookup(_ ids: [Int64]) async -> Result<[Int64: [Data]], AlkuGramService.Failure> {
        switch await service.request("POST", "/keys/lookup", body: ["ids": Set(ids).sorted().map(String.init)]) {
        case let .failure(failure): return .failure(failure)
        case let .success(answer):
            guard answer.status == 200 else { return .failure(.refused(answer.status, "")) }
            guard let json = answer.json as? [String: [String]] else { return .failure(.invalid) }
            var found: [Int64: [Data]] = [:]
            for (id, keys) in json {
                guard let id = Int64(id), ids.contains(id) else { continue }
                let keys = keys.compactMap { Data(base64Encoded: $0) }.filter { $0.count == 32 }
                if !keys.isEmpty { found[id] = keys }
            }
            return .success(found)
        }
    }

    // MARK: Keys seen before

    private var pinned: [String: [String]] {
        get { settings.value(Self.pinnedKey + "\(me)") as? [String: [String]] ?? [:] }
        set { settings.set(Self.pinnedKey + "\(me)", newValue) }
    }
    /// The keys never seen of this person; at first sight they are taken as they are.
    func newKeys(_ user: Int64, _ keys: [Data]) -> [Data] {
        guard let known = pinned["\(user)"], !known.isEmpty else { trust(user, keys); return [] }
        return keys.filter { !known.contains($0.base64EncodedString()) }
    }
    func trust(_ user: Int64, _ keys: [Data]) { pinned["\(user)"] = keys.map { $0.base64EncodedString() } }

    // MARK: Hidden mode

    /// A person, not a bot, and not oneself.
    public func canHide(_ chat: Int64) -> Bool {
        guard isOn, let summary = account.store.chats[chat], summary.type == "chatTypePrivate", let user = summary.userId, user != me else { return false }
        return account.store.users[user]?.type == "userTypeRegular"
    }
    /// Whether what is typed in this chat is hidden. It stays true when the servers do not answer: nothing goes in the clear then.
    public func isHidden(_ chat: Int64) -> Bool { canHide(chat) && hidden.contains("\(me):\(chat)") }
    private var hidden: [String] { settings.value(Self.modeKey) as? [String] ?? [] }
    public func setHidden(_ chat: Int64, _ on: Bool) {
        guard canHide(chat) else { return }
        let name = "\(me):\(chat)"
        settings.set(Self.modeKey, hidden.filter { $0 != name } + (on ? [name] : []))
    }

    // MARK: Writing

    public enum Sealed {
        case text(String)
        /// Someone's keys (the other side's, or this account's) are not the ones known so far: sent only once the user agrees.
        case changed(user: Int64, agree: () -> Void)
        case refused(String)
    }

    /// The message to send: a cover and the text sealed for the other side's devices and this account's own.
    public func seal(_ text: String, chat: Int64) async -> Sealed {
        guard isHidden(chat), let user = account.store.chats[chat]?.userId else { return .refused(alkuL("Скрытый режим в этом чате выключен.", "Hidden mode is off in this chat.")) }
        guard await loadKey(prompt: true), let own = publicKey else { return .refused(problem ?? alkuL("Нет ключа.", "There is no key.")) }
        let me = me, keys: [Int64: [Data]]
        switch await lookup([user, me]) {
        case let .failure(failure): return .refused(alkuL("Не удалось узнать ключи собеседника: ", "The other side’s keys could not be looked up: ") + failure.description)
        case let .success(found): keys = found
        }
        guard let theirs = keys[user] else {
            return .refused(alkuL("У собеседника нет AlkuGram со скрытыми сообщениями — он не сможет прочитать текст. Выключите скрытый режим в меню «…» ▸ «Правила чата», чтобы отправить обычное сообщение.",
                                  "The other side has no AlkuGram with hidden messages and couldn't read it. Turn hidden mode off in the … menu ▸ Chat Rules to send a regular message."))
        }
        if !newKeys(user, theirs).isEmpty { return .changed(user: user) { [weak self] in self?.trust(user, theirs) } }
        // The directory could as well name a stranger's key as one of this account's.
        let mine = (keys[me] ?? []).filter { $0 != own }
        if pinned["\(me)"] == nil { trust(me, [own]) }
        if !newKeys(me, mine).isEmpty { return .changed(user: me) { [weak self] in self?.trust(me, [own] + mine) } }
        let recipients = Array((theirs + [own] + mine).prefix(AlkuGramHiddenCrypto.maxRecipients))
        guard let payload = AlkuGramHiddenCrypto.seal(text, for: recipients) else { return .refused(alkuL("Ключ собеседника испорчен.", "The other side’s key is damaged.")) }
        let message = covers.cover(for: text, chat: chat) + HiddenCarrier.invisible(payload)
        guard message.utf16.count <= Self.lengthLimit else { return .refused(alkuL("Текст слишком длинный для скрытого сообщения.", "The text is too long for a hidden message.")) }
        return .text(message)
    }

    // MARK: Verify Keys

    public struct Verification {
        /// Four emoji, the same on both sides when nobody put in another key.
        public var emoji: [String], devices: Int, hasChanged: Bool
        public var agree: () -> Void
    }

    public func verification(_ chat: Int64) async -> Result<Verification, AlkuGramService.Failure> {
        guard canHide(chat), let user = account.store.chats[chat]?.userId else { return .failure(.switchedOff) }
        guard await loadKey(prompt: true), let own = publicKey else { return .failure(.network(problem ?? "")) }
        let me = me
        switch await lookup([user, me]) {
        case let .failure(failure): return .failure(failure)
        case let .success(keys):
            guard let theirs = keys[user] else {
                return .failure(.network(alkuL("Собеседник не пользуется скрытыми сообщениями AlkuGram (или у него старая версия).", "This person doesn't use AlkuGram hidden messages (or has an old version).")))
            }
            var mine = keys[me] ?? []
            if !mine.contains(own) { mine.append(own) }
            return .success(Verification(emoji: AlkuGramHiddenCrypto.fingerprint(mine, theirs), devices: theirs.count, hasChanged: !newKeys(user, theirs).isEmpty) { [weak self] in self?.trust(user, theirs) })
        }
    }

    // MARK: Lists

    /// The chat list's line: the hidden text, or only that there is one when it is blurred.
    nonisolated static func preview(_ text: String) -> String {
        guard let shared, let shown = shared.reveal(text) else { return HiddenCarrier.coverOnly(text) }
        return "🤫 " + (shared.blurs ? alkuL("Скрытое сообщение", "Hidden message") : shown.hidden)
    }
}

/// Opens hidden messages with one key, for the views: each text once.
public final class HiddenMessagesReader {
    private let key: Data
    let blurs: Bool
    private var cache: [String: String?] = [:]

    init(key: Data, blurs: Bool) { self.key = key; self.blurs = blurs }

    func reveal(_ text: String) -> (cover: String, hidden: String)? {
        // Most texts do not even end like one.
        guard let last = text.unicodeScalars.last, (0xFE00...0xFE0F).contains(last.value) || (0xE0100...0xE01EF).contains(last.value), let (cover, payload) = HiddenCarrier.split(text) else { return nil }
        if let known = cache[text] { return known.map { (cover, $0) } }
        if cache.count > 2000 { cache.removeAll() }
        let hidden = AlkuGramHiddenCrypto.open(payload, with: key)
        cache[text] = .some(hidden)
        return hidden.map { (cover, $0) }
    }

    /// The message as the chat draws it (`ChatCompactTextEntry.replacementText`); nil when nothing of it can be read here.
    public func shown(_ message: HistoryMessage) -> HistoryMessage? {
        guard message.contentType == "messageText", let hidden = reveal(message.text)?.hidden else { return nil }
        let text = "🤫 " + hidden, spoiler: [String: Any] = ["@type": "textEntity", "offset": 3, "length": hidden.utf16.count, "type": ["@type": "textEntityTypeSpoiler"]]
        return message.withText(TDObject("formattedText", ["text": text, "entities": blurs ? [spoiler] : []]))
    }
}

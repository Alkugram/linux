import AlkuGramBase
import ContentDigest
import Foundation
import PlatformServices

public final class AlkuGramHidden {
    static let service = "alkugram.hidden.identity", registrationInterval: TimeInterval = 3 * 24 * 3600, retry: TimeInterval = 15 * 60, lengthLimit = 4000
    private static let registeredKey = "alkugram.hidden.registeredAt.", pinnedKey = "alkugram.hidden.pinned.", modeKey = "alkugram.hidden.modePeers"

    public enum Sealed {
        case text(String), refused(String)
        case changed(isOwn: Bool, agree: () -> Void)
    }

    public struct Verification { public let emoji: [String], devices: Int, hasChanged: Bool, agree: () -> Void }

    private let server: AlkuGramService, store: AlkuGramSettingsStore, defaults: UserDefaults, secrets: () -> PlatformSecrets, now: () -> Date, covers: AlkuGramCovers
    private let queue = DispatchQueue(label: "alkugram.hidden", qos: .userInitiated), lock = NSLock()
    private var keys: [Int64: [UInt8]] = [:], revealed: [String: String?] = [:]
    private var accounts: [AlkuGramAccount] = [], failedAt: [Int64: Date] = [:], working = Set<Int64>(), refusedKeys = Set<Int64>(), following: (() -> Void)?
    public private(set) var problem: String?

    public init(service: AlkuGramService = .shared, store: AlkuGramSettingsStore = .shared, defaults: UserDefaults = .settings, secrets: @escaping () -> PlatformSecrets = { Platform.current.secrets }, now: @escaping () -> Date = Date.init) {
        (server, self.store, self.defaults, self.secrets, self.now) = (service, store, defaults, secrets, now)
        covers = AlkuGramCovers(defaults: defaults, store: store)
    }

    deinit { following?() }

    public var blurs: Bool { store.current.hiddenRevealOnHold }

    public func reveal(_ text: String) -> String? {
        guard let (_, payload) = AlkuGramHiddenCarrier.split(text) else { return nil }
        let (known, keys) = lock.withLock { (revealed[text], Array(self.keys.values)) }
        if let known { return known }
        let hidden = keys.lazy.compactMap { AlkuGramHiddenCrypto.open(payload, with: $0) }.first
        lock.withLock {
            guard keys.count == self.keys.count else { return }
            if revealed.count > 2000 { revealed.removeAll() }
            revealed[text] = .some(hidden)
        }
        return hidden
    }

    private static func mode(_ account: Int64, _ peer: Int64) -> String { String(peer ^ (account &* Int64(bitPattern: 0x9E37_79B9_7F4A_7C15))) }

    public func isHidden(account: Int64, peer: Int64) -> Bool { (defaults.stringArray(forKey: Self.modeKey) ?? []).contains(Self.mode(account, peer)) }

    public func setHidden(_ isOn: Bool, account: Int64, peer: Int64) {
        let mode = Self.mode(account, peer)
        defaults.set((defaults.stringArray(forKey: Self.modeKey) ?? []).filter { $0 != mode } + (isOn ? [mode] : []), forKey: Self.modeKey)
    }

    private func key(_ account: Int64, _ done: @escaping ([UInt8]?) -> Void) {
        if let key = lock.withLock({ keys[account] }) { return done(key) }
        let secrets = secrets()
        queue.async { [weak self] in
            let result = Result { try Self.stored(account, secrets) }
            DispatchQueue.main.async {
                guard let self else { return done(nil) }
                switch result {
                case let .success(key):
                    self.lock.withLock {
                        self.keys[account] = key
                        self.revealed.removeAll()
                    }
                    (self.problem, _) = (nil, self.refusedKeys.remove(account))
                    done(key)
                case let .failure(error):
                    self.problem = Self.words(error)
                    self.refusedKeys.insert(account)
                    done(nil)
                }
            }
        }
    }

    private struct Damaged: Error {}

    private static func stored(_ account: Int64, _ secrets: PlatformSecrets) throws -> [UInt8] {
        let name = String(account)
        if try secrets.read(service: service, account: name) == nil { try secrets.add(Data(AlkuGramHiddenCrypto.random(X25519.keyLength)), service: service, account: name) }
        guard let kept = try secrets.read(service: service, account: name) else { throw PlatformSecretsError.failed }
        guard kept.count == X25519.keyLength else { throw Damaged() }
        return [UInt8](kept)
    }

    private static func words(_ error: Error) -> String {
        if error is Damaged { return alkuL("Ключ в связке ключей повреждён.", "The key in the keyring is damaged.") }
        if error as? PlatformSecretsError == .cancelled { return alkuL("Связка ключей закрыта: скрытые сообщения не прочитать и не отправить.", "The keyring is locked: hidden messages can be neither read nor sent.") }
        return alkuL("Скрытым сообщениям нужна связка ключей рабочего стола (GNOME Keyring, KWallet или KeePassXC): ключ хранится только в ней.",
                     "Hidden messages need the desktop’s keyring (GNOME Keyring, KWallet or KeePassXC): the key is kept only there.")
    }

    public func setAccounts(_ accounts: [AlkuGramAccount]) {
        self.accounts = accounts
        lock.withLock {
            let gone = keys.keys.filter { id in !accounts.contains { $0.id == id } }
            gone.forEach { keys[$0] = nil }
            if !gone.isEmpty { revealed.removeAll() }
        }
        if following == nil {
            var last = store.current.hiddenEnabled
            following = store.observe { [weak self] settings in
                DispatchQueue.main.async {
                    guard last != settings.hiddenEnabled else { return }
                    last = settings.hiddenEnabled
                    self?.failedAt = [:]
                    self?.update()
                }
            }
        }
        update()
    }

    public func update() { accounts.forEach(update) }

    private func update(_ account: AlkuGramAccount) {
        let id = account.id, place = Self.registeredKey + String(id), kept = defaults.dictionary(forKey: place), isOn = store.current.hiddenEnabled
        guard server.isOpen, !working.contains(id), !refusedKeys.contains(id), isOn || kept != nil, now().timeIntervalSince(failedAt[id] ?? .distantPast) > Self.retry else { return }
        working.insert(id)
        key(id) { [weak self] secret in
            guard let self else { return }
            guard let secret, let key = X25519.publicKey(of: secret).map({ Data($0) }) else { return finish(id, false) }
            let encoded = key.base64EncodedString(), age = now().timeIntervalSince1970 - (kept?["time"] as? Double ?? 0)
            if isOn, kept?["key"] as? String == encoded, age >= 0, age < Self.registrationInterval { return finish(id, true) }
            account.proof(key.map { String(format: "%02x", $0) }.joined()) { proof in
                guard let proof else { return self.finish(id, false) }
                self.server.request("POST", isOn ? "/keys/register" : "/keys/remove", body: ["initData": proof, "publicKey": encoded]) { result in
                    guard case let .success(answer) = result, answer.status == 204 else { return self.finish(id, false) }
                    if isOn { self.defaults.set(["key": encoded, "time": self.now().timeIntervalSince1970] as [String: Any], forKey: place) } else { self.defaults.removeObject(forKey: place) }
                    self.finish(id, true)
                }
            }
        }
    }

    private func finish(_ id: Int64, _ isDone: Bool) {
        working.remove(id)
        failedAt[id] = isDone ? nil : now()
    }

    private func lookup(_ ids: Set<Int64>, _ done: @escaping (Result<[Int64: [Data]], AlkuGramService.Failure>) -> Void) {
        server.request("POST", "/keys/lookup", body: ["ids": ids.sorted().map(String.init)]) { result in
            done(result.flatMap { answer in
                guard answer.status == 200 else { return .failure(.refused(answer.status, "")) }
                guard let found = answer.json as? [String: [String]] else { return .failure(.invalid) }
                let pairs = found.compactMap { id, keys in Int64(id).flatMap { ids.contains($0) ? ($0, keys.compactMap { Data(base64Encoded: $0) }.filter { $0.count == X25519.keyLength }) : nil } }
                return .success(Dictionary(pairs, uniquingKeysWith: +).filter { !$0.value.isEmpty })
            })
        }
    }

    private func pinned(_ account: Int64) -> [String: [String]] { defaults.dictionary(forKey: Self.pinnedKey + String(account)) as? [String: [String]] ?? [:] }

    private func trust(_ user: Int64, _ keys: [Data], account: Int64) {
        var pinned = pinned(account)
        pinned[String(user)] = keys.map { $0.base64EncodedString() }
        defaults.set(pinned, forKey: Self.pinnedKey + String(account))
    }

    private func hasNewKeys(_ user: Int64, _ keys: [Data], account: Int64) -> Bool {
        let known = pinned(account)[String(user)] ?? []
        if known.isEmpty { trust(user, keys, account: account) }
        return !known.isEmpty && keys.contains { !known.contains($0.base64EncodedString()) }
    }

    private func people(_ account: Int64, _ peer: Int64, _ done: @escaping (Result<(own: Data, mine: [Data], theirs: [Data]), AlkuGramService.Failure>) -> Void) {
        key(account) { [weak self] secret in
            guard let self, let secret, let own = X25519.publicKey(of: secret).map({ Data($0) }) else { return done(.failure(.network(self?.problem ?? ""))) }
            lookup([account, peer]) { done($0.map { keys in (own, (keys[account] ?? []).filter { $0 != own }, keys[peer] ?? []) }) }
        }
    }

    public func seal(_ text: String, account: Int64, peer: Int64, done: @escaping (Sealed) -> Void) {
        people(account, peer) { [weak self] result in
            guard let self else { return done(.refused("")) }
            guard case let .success((own, mine, theirs)) = result else {
                guard case let .failure(failure) = result else { return }
                return done(.refused(alkuL("Скрытое сообщение не отправлено. ", "The hidden message was not sent. ") + failure.description))
            }
            guard !theirs.isEmpty else {
                return done(.refused(alkuL("У собеседника нет AlkuGram со скрытыми сообщениями — он не сможет прочитать текст. Выключите скрытый режим в меню «…» ▸ «Правила чата», чтобы отправить обычное сообщение.",
                                           "The other side has no AlkuGram with hidden messages and couldn't read it. Turn hidden mode off in the … menu ▸ Chat Rules to send a regular message.")))
            }
            if hasNewKeys(peer, theirs, account: account) { return done(.changed(isOwn: false) { [weak self] in self?.trust(peer, theirs, account: account) }) }
            if pinned(account)[String(account)] == nil { trust(account, [own], account: account) }
            if hasNewKeys(account, mine, account: account) { return done(.changed(isOwn: true) { [weak self] in self?.trust(account, [own] + mine, account: account) }) }
            guard let payload = AlkuGramHiddenCrypto.seal(text, for: Array((theirs + [own] + mine).prefix(AlkuGramHiddenCrypto.maxRecipients))) else { return done(.refused(alkuL("Ключ собеседника испорчен.", "The other side’s key is damaged."))) }
            let message = covers.cover(for: text, peer: peer) + AlkuGramHiddenCarrier.invisible(payload)
            done(message.utf16.count > Self.lengthLimit ? .refused(alkuL("Текст слишком длинный для скрытого сообщения.", "The text is too long for a hidden message.")) : .text(message))
        }
    }

    public func verify(account: Int64, peer: Int64, done: @escaping (Result<Verification, AlkuGramService.Failure>) -> Void) {
        people(account, peer) { [weak self] result in
            done(result.flatMap { own, mine, theirs in
                guard let self, !theirs.isEmpty else {
                    return .failure(.network(alkuL("Собеседник не пользуется скрытыми сообщениями AlkuGram (или у него старая версия).", "This person doesn't use AlkuGram hidden messages (or has an old version).")))
                }
                return .success(Verification(emoji: AlkuGramHiddenCrypto.fingerprint([own] + mine, theirs), devices: theirs.count, hasChanged: self.hasNewKeys(peer, theirs, account: account)) { [weak self] in self?.trust(peer, theirs, account: account) })
            })
        }
    }
}

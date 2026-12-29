import AlkuGramBase
import Foundation
import PlatformServices
import TelegramRust

public struct AlkuGramAccount {
    public typealias Proof = (_ startParameter: String?, _ completion: @escaping (String?) -> Void) -> Void
    public let id: Int64
    let proof: Proof

    public init(id: Int64, proof: @escaping Proof) { (self.id, self.proof) = (id, proof) }
}

public final class AlkuGramPresence {
    public static let didChange = Notification.Name("AlkuGramPresenceDidChange")
    static let path = "/presence", sessionPath = "/presence/session"
    static let refreshInterval: TimeInterval = 3 * 3600, registrationInterval: TimeInterval = 24 * 3600, tokenReserve: TimeInterval = 24 * 3600, retry: TimeInterval = 15 * 60
    static let listLimit = 16 << 20

    private struct Kept: Codable {
        var list: [String] = [], etag: String?, fetchedAt = 0.0, registered: [String: Double] = [:], token: String?, tokenExpires = 0.0
    }

    private enum Action: String { case register, unregister, readOnly }

    private let service: AlkuGramService, store: AlkuGramSettingsStore, file: URL?, key: () -> Result<AlkuGramServiceKey, AlkuGramServiceKey.Problem>, now: () -> Date
    private let queue = DispatchQueue(label: "alkugram.presence", qos: .utility), lock = NSLock()
    private var kept = Kept(), accounts: [AlkuGramAccount] = [], isWorking = false, isAskedAgain = false, failedAt = Date.distantPast, following: (() -> Void)?
    private var hashes = Set<String>(), known: [Int64: String] = [:], asked = Set<Int64>(), isTelling = false
    public private(set) var problem: String?

    public init(service: AlkuGramService = .shared, store: AlkuGramSettingsStore = .shared, file: URL?, key: @escaping () -> Result<AlkuGramServiceKey, AlkuGramServiceKey.Problem> = { AlkuGramServiceKey.load() },
                now: @escaping () -> Date = Date.init) {
        (self.service, self.store, self.file, self.key, self.now) = (service, store, file, key, now)
        guard service.isOpen, let file, let bytes = PlatformFiles.contents(file, maximumLength: Self.listLimit * 2), let saved = try? JSONDecoder().decode(Kept.self, from: Data(bytes)) else { return }
        kept = saved
        hashes = Set(saved.list.filter(Self.isHash))
    }

    deinit { following?() }

    public func uses(_ id: Int64) -> Bool {
        guard id > 0, service.isOpen, store.current.showAlkBadges else { return false }
        let (answer, isNew) = lock.withLock { () -> (Bool, Bool) in
            guard !hashes.isEmpty else { return (false, false) }
            if let hash = known[id] { return (hashes.contains(hash), false) }
            return (false, asked.insert(id).inserted)
        }
        if isNew { queue.async { [weak self] in self?.learn(id) } }
        return answer
    }

    private func learn(_ id: Int64) {
        let hash = Self.hash(of: id)
        let isUser = lock.withLock { () -> Bool in
            asked.remove(id)
            known[id] = hash
            return hash.map(hashes.contains) ?? false
        }
        if isUser { tell() }
    }

    private func tell() {
        guard lock.withLock({ isTelling ? false : { isTelling = true; return true }() }) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            lock.withLock { self.isTelling = false }
            NotificationCenter.default.post(name: Self.didChange, object: nil)
        }
    }

    static func hash(of id: Int64) -> String? {
        let password = Array("alkugram-presence-v2:\(id)".utf8), salt = Array("alkugram-presence-v2".utf8)
        var input = [19456, 2, 1, password.count, salt.count, 0, 0].flatMap { value in (0 ..< 4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
        input += password + salt
        var output = [UInt8](repeating: 0, count: 32)
        guard telegram_password_key_argon2id(0, input, input.count, &output, output.count) == TELEGRAM_RUST_DONE else { return nil }
        return output.map { String(format: "%02x", $0) }.joined()
    }

    static func isHash(_ text: String) -> Bool { text.utf8.count == 64 && text.utf8.allSatisfy { (48 ... 57).contains($0) || (97 ... 102).contains($0) } }

    public func setAccounts(_ accounts: [AlkuGramAccount]) {
        let isNew = accounts.contains { account in !self.accounts.contains { $0.id == account.id } }
        self.accounts = accounts
        if following == nil {
            var last = store.current
            following = store.observe { [weak self] settings in
                DispatchQueue.main.async {
                    defer { last = settings }
                    guard last.showAlkuGramPresence != settings.showAlkuGramPresence || last.showAlkBadges != settings.showAlkBadges else { return }
                    self?.update(force: true)
                    self?.tell()
                }
            }
        }
        if isNew { update() }
    }

    public func update(force: Bool = false) {
        guard service.isOpen, !accounts.isEmpty else { return }
        guard !isWorking else { return isAskedAgain = isAskedAgain || force }
        guard force || now().timeIntervalSince(failedAt) > Self.retry else { return }
        let tasks = due()
        guard !tasks.isEmpty || needsList else { return }
        switch key() {
        case let .failure(missing): problem = missing.words
        case let .success(key):
            isWorking = true
            perform(tasks[...], key, isFresh: false)
        }
    }

    private var token: String? { kept.token.flatMap { kept.tokenExpires - now().timeIntervalSince1970 > Self.tokenReserve ? $0 : nil } }
    private var needsList: Bool { store.current.showAlkBadges && abs(now().timeIntervalSince1970 - kept.fetchedAt) > Self.refreshInterval }

    private func due() -> [(AlkuGramAccount, Action)] {
        let settings = store.current, time = now().timeIntervalSince1970
        let tasks = accounts.compactMap { account -> (AlkuGramAccount, Action)? in
            let last = kept.registered[String(account.id)]
            if settings.showAlkuGramPresence { return time - (last ?? 0) > Self.registrationInterval ? (account, .register) : nil }
            return last == nil ? nil : (account, .unregister)
        }
        return tasks.isEmpty && settings.showAlkBadges && token == nil ? accounts.prefix(1).map { ($0, .readOnly) } : tasks
    }

    private func perform(_ tasks: ArraySlice<(AlkuGramAccount, Action)>, _ key: AlkuGramServiceKey, isFresh: Bool) {
        guard let (account, action) = tasks.first else { return refresh(key, force: isFresh) }
        account.proof(nil) { [self] proof in
            guard let proof else {
                problem = alkuL("Telegram не подтвердил аккаунт через @\(AlkuGramProof.bot).", "Telegram did not confirm the account through @\(AlkuGramProof.bot).")
                return finish(false)
            }
            let body: [String: Any] = action == .readOnly ? ["initData": proof] : ["initData": proof, action.rawValue: true]
            service.request("POST", Self.sessionPath, headers: ["X-Alk-Sig": key.signature("POST", Self.sessionPath, time: Int(now().timeIntervalSince1970))], body: body, timeout: 30) { [self] result in
                guard case let .success(answer) = result, answer.status == 200, let token = answer.object["token"] as? String, !token.isEmpty else { return fail(result) }
                kept.token = token
                kept.tokenExpires = now().timeIntervalSince1970 + ((answer.object["expires"] as? NSNumber)?.doubleValue ?? 0)
                if action != .readOnly { kept.registered[String(account.id)] = action == .register ? now().timeIntervalSince1970 : nil }
                save()
                perform(tasks.dropFirst(), key, isFresh: true)
            }
        }
    }

    private func refresh(_ key: AlkuGramServiceKey, force: Bool) {
        guard store.current.showAlkBadges, force || needsList, let token else { return finish(true) }
        var headers = ["X-Alk-Sig": key.signature("GET", Self.path, time: Int(now().timeIntervalSince1970)), "Authorization": "Bearer " + token]
        if let etag = kept.etag, !lock.withLock({ hashes.isEmpty }) { headers["If-None-Match"] = etag }
        service.request("GET", Self.path, headers: headers, limit: Self.listLimit) { [self] result in
            guard case let .success(answer) = result else { return fail(result) }
            switch answer.status {
            case 304: kept.fetchedAt = now().timeIntervalSince1970
            case 200:
                guard let list = answer.object["h"] as? [String] else { return fail(result) }
                (kept.list, kept.etag, kept.fetchedAt) = (list.filter(Self.isHash), answer.headers["etag"], now().timeIntervalSince1970)
                let updated = Set(kept.list)
                if lock.withLock({ () -> Bool in defer { hashes = updated }; return hashes != updated }) { tell() }
            default:
                if answer.status == 401 { kept.token = nil }
                save()
                return fail(result)
            }
            save()
            finish(true)
        }
    }

    private func fail(_ result: Result<AlkuGramService.Answer, AlkuGramService.Failure>) {
        switch result {
        case let .failure(failure): problem = failure.description
        case let .success(answer): problem = "HTTP \(answer.status)"
        }
        finish(false)
    }

    private func finish(_ isDone: Bool) {
        isWorking = false
        failedAt = isDone ? .distantPast : now()
        if isDone { problem = nil }
        guard isAskedAgain else { return }
        isAskedAgain = false
        update(force: true)
    }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(kept) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = PlatformFiles.save([UInt8](data), to: file)
    }
}

public enum AlkuGramProof {
    public static let bot = "AlkuHelperbot", page = AlkuGramService.address + "/keys/auth"

    public static func initData(in address: String) -> String? {
        guard let fragment = URLComponents(string: address)?.percentEncodedFragment, let items = URLComponents(string: "?" + fragment)?.queryItems,
              let data = items.first(where: { $0.name == "tgWebAppData" })?.value, !data.isEmpty else { return nil }
        return data
    }
}

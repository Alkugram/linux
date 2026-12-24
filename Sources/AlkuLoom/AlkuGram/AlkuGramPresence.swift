import AlkuCore
import CAlkuCloud
import Foundation

/// Which people use AlkuGram (AlkuGramPresence of iOS and the Mac, registry v3): the "Alk" badge.
///
/// The registry holds an Argon2id hash of each registered id. The whole list is downloaded and people are looked up here, so the
/// server never learns whose profile or chat is open. To read it, or to be in it, an account proves who it is (AlkuGramProof) and
/// gets a token; every request is signed with the client key.
@MainActor public final class AlkuGramPresence {
    static let path = "/presence", sessionPath = "/presence/session"
    static let refreshInterval: Double = 3 * 3600, registrationInterval: Double = 24 * 3600, tokenReserve: Double = 24 * 3600
    /// After a failure, before the next try.
    static let retry: Double = 15 * 60
    /// 200 000 hashes of 64 letters.
    static let listLimit = 16 << 20

    /// Kept in the account's own folder (mode 600): the token belongs to this account.
    private struct Kept: Codable {
        var list: [String] = []
        var etag: String?
        var fetchedAt = 0.0
        var registeredAt: Double?
        var token: String?
        var tokenExpires = 0.0
    }

    private let service: AlkuGramService, settings: LocalSettings, file: URL?
    private let clientKey: () -> Result<AlkuGramClientKey, AlkuGramClientKey.Problem>
    private let proof: () async -> String?
    private var kept = Kept() { didSet { save() } }
    private var hashes: Set<String> = []
    private var known: [Int64: Bool] = [:]
    private var asked: Set<Int64> = []
    private var isWorking = false, again = false
    private var failedAt = -Double.infinity
    var now: () -> Double = { Date().timeIntervalSince1970 }

    /// Told when a badge may have come or gone.
    public var onChange: (() -> Void)?
    /// Why the last try did not work, for the settings page.
    public private(set) var problem: String?

    /// False for an account that is not open: it registers, and the open one reads the list.
    private let readsList: Bool

    init(service: AlkuGramService, settings: LocalSettings = .shared, file: URL?, readsList: Bool = true, clientKey: @escaping () -> Result<AlkuGramClientKey, AlkuGramClientKey.Problem>, proof: @escaping () async -> String?) {
        self.service = service
        self.settings = settings
        self.file = file
        self.readsList = readsList
        self.clientKey = clientKey
        self.proof = proof
        // While nothing may be sent nothing is shown either.
        if service.isOpen, let file, let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode(Kept.self, from: data) {
            self.kept = kept
            hashes = Set(kept.list.filter(Self.isHash))
        }
    }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(kept) else { return }
        try? SafeFile.write(data, to: file)
    }

    private var shows: Bool { readsList && AlkuGramSwitch.showAlkBadges.isOn(in: settings) }
    /// Whether the account whose file this is has to be registered, or taken out again.
    static func isDue(_ file: URL, _ settings: LocalSettings, now: Double) -> Bool {
        let last = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) }?.registeredAt
        guard AlkuGramSwitch.showAlkuGramPresence.isOn(in: settings) else { return last != nil }
        return now - (last ?? 0) > registrationInterval
    }
    private var registers: Bool { AlkuGramSwitch.showAlkuGramPresence.isOn(in: settings) }
    public var isRegistered: Bool { kept.registeredAt != nil }

    // MARK: Who uses it

    /// Whether this person uses AlkuGram, as far as it is known: false until the id was hashed once, then `onChange`.
    public func uses(_ id: Int64) -> Bool {
        guard !hashes.isEmpty, id > 0, shows else { return false }
        if let known = known[id] { return known }
        guard asked.insert(id).inserted else { return false }
        let time = ProcessInfo.processInfo.systemUptime
        if waiting.isEmpty || time - askedAt > 0.1 { waiting.insert([], at: 0) }
        waiting[0].append(id)
        askedAt = time
        hashNext()
        return false
    }

    /// One at a time: a hash takes 19 MiB and some tens of milliseconds.
    private nonisolated static let queue = DispatchQueue(label: "alkugram.presence", qos: .utility)
    /// Whose hash is still to come. Asked together, they come in that order (a list from its top); what was asked last comes
    /// first, so an open chat does not wait for a list of thousands.
    private var waiting: [[Int64]] = []
    private var askedAt = 0.0, isHashing = false, hashedInARow = 0
    /// So many come at once; after them each is followed by a rest of four times its own length, or a long chat list would
    /// keep a processor busy for minutes.
    static let atOnce = 60, rest = 4.0

    private func hashNext() {
        guard !isHashing else { return }
        guard !waiting.isEmpty else { hashedInARow = 0; return }
        let id = waiting[0].removeFirst()
        if waiting[0].isEmpty { waiting.removeFirst() }
        isHashing = true
        hashedInARow += 1
        let rests = hashedInARow > Self.atOnce
        Self.queue.async { [weak self] in
            let start = ProcessInfo.processInfo.systemUptime
            let hash = Self.hash(of: id)
            let pause = rests ? (ProcessInfo.processInfo.systemUptime - start) * Self.rest : 0
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.hashed(id, hash) } }
            DispatchQueue.main.asyncAfter(deadline: .now() + pause) { MainActor.assumeIsolated { self?.isHashing = false; self?.hashNext() } }
        }
    }

    private var hashOf: [Int64: String] = [:]
    private var tells = false

    private func hashed(_ id: Int64, _ hash: String?) {
        asked.remove(id)
        guard let hash else { return }
        hashOf[id] = hash
        let isUser = hashes.contains(hash)
        known[id] = isUser
        if isUser { tell() }
    }

    /// Many come one after another: the lists are drawn again twice a second at most.
    private func tell() {
        guard !tells else { return }
        tells = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated { self?.tells = false; self?.onChange?() }
        }
    }

    nonisolated static func hash(of id: Int64) -> String? {
        let password = Array("alkugram-presence-v2:\(id)".utf8), salt = Array("alkugram-presence-v2".utf8)
        var out = [UInt8](repeating: 0, count: 32)
        return alkucloud_argon2id(2, 19456, password, password.count, salt, salt.count, &out, out.count) == 0 ? out.hex : nil
    }

    static func isHash(_ text: String) -> Bool { text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }

    // MARK: The registry

    private var token: String? {
        guard let token = kept.token, kept.tokenExpires - now() > Self.tokenReserve else { return nil }
        return token
    }

    /// Does what is due: registers this account or takes it out, gets a token, reads the list. On launch, when AlkuGram comes to
    /// the front, and (`force`) when a switch was moved.
    public func update(force: Bool = false) async {
        guard service.isOpen else { return }
        guard !isWorking else { again = again || force; return }
        guard force || now() - failedAt > Self.retry else { return }
        isWorking = true
        repeat {
            again = false
            let done = await work()
            failedAt = done ? -.infinity : now()
        } while again
        isWorking = false
    }

    private func work() async -> Bool {
        // The switch may have been moved with the badges left off: then only a registered account has anything to ask.
        guard shows || registers || isRegistered else { return true }
        let key: AlkuGramClientKey
        switch clientKey() {
        case let .success(found): key = found
        case let .failure(missing): problem = missing.words; onChange?(); return false
        }
        var fresh = false
        if registers, now() - (kept.registeredAt ?? 0) > Self.registrationInterval {
            guard await session(["register": true], key) else { return false }
            kept.registeredAt = now()
            fresh = true
        } else if !registers, isRegistered {
            guard await session(["unregister": true], key) else { return false }
            kept.registeredAt = nil
            fresh = true
        } else if token == nil, shows {
            guard await session([:], key) else { return false }
            fresh = true
        }
        guard shows else { problem = nil; return true }
        return await refresh(key, force: fresh)
    }

    private func session(_ action: [String: Any], _ key: AlkuGramClientKey) async -> Bool {
        guard let initData = await proof() else {
            problem = alkuL("Telegram не подтвердил аккаунт через @\(AlkuGramProof.bot).", "Telegram did not confirm the account through @\(AlkuGramProof.bot).")
            return false
        }
        let answer = await service.request("POST", Self.sessionPath, headers: ["X-Alk-Sig": key.signature("POST", Self.sessionPath, time: Int(now()))], body: action.merging(["initData": initData]) { $1 }, timeout: 30)
        guard case let .success(answer) = answer, answer.status == 200, let token = answer.object["token"] as? String, !token.isEmpty else { return failed(answer) }
        kept.token = token
        kept.tokenExpires = now() + ((answer.object["expires"] as? NSNumber)?.doubleValue ?? 0)
        return true
    }

    private func refresh(_ key: AlkuGramClientKey, force: Bool) async -> Bool {
        guard force || abs(now() - kept.fetchedAt) > Self.refreshInterval, let token else { return true }
        var headers = ["X-Alk-Sig": key.signature("GET", Self.path, time: Int(now())), "Authorization": "Bearer " + token]
        if let etag = kept.etag, !hashes.isEmpty { headers["If-None-Match"] = etag }
        let result = await service.request("GET", Self.path, headers: headers, limit: Self.listLimit)
        guard case let .success(answer) = result else { return failed(result) }
        switch answer.status {
        case 304:
            kept.fetchedAt = now()
        case 401:
            // The token ran out or the server's secret changed: the next pass gets a new one.
            kept.token = nil
            return failed(result)
        case 200:
            guard let list = answer.object["h"] as? [String] else { return failed(result) }
            let accepted = list.filter(Self.isHash)
            var next = kept
            next.list = accepted
            next.etag = answer.headers["etag"]
            next.fetchedAt = now()
            kept = next
            hashes = Set(accepted)
            known = hashOf.mapValues { hashes.contains($0) }
            tell()
        default: return failed(result)
        }
        problem = nil
        return true
    }

    private func failed(_ result: Result<AlkuGramService.Answer, AlkuGramService.Failure>) -> Bool {
        switch result {
        case let .failure(failure): problem = failure.description
        case let .success(answer): problem = "HTTP \(answer.status)"
        }
        return false
    }
}

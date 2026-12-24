import Foundation
import TDClient

/// The key of each account's TDLib database: 32 random bytes, made here, told to TDLib and never printed.
///
/// `<account>/alkugram/database-key.json` (0600) says where the key is kept: in the desktop's keyring, in the file itself
/// (when there is no keyring), or wrapped with the local passcode (AES-256-GCM under the half of scrypt's output that is
/// never stored). Losing the key loses the sign-in and the secret chats, so:
/// - the key is stored and read back before TDLib hears of it, and `stage` is `pending` until TDLib has opened or switched
///   the database with it. While it is pending both the key and none are tried: TDLib refuses a wrong one (401) and
///   replaces its file in one step, so exactly one of them fits after any interruption;
/// - a way to the key is removed only after another one was written and synced;
/// - nothing here deletes a record that cannot be read.
///
/// TDLib writes the database's own key into its binlog, so changing the passcode wraps the same key again and does not
/// touch the database. What the key does not cover: downloaded files, and AlkuGram's own files beside the database.
@MainActor public final class DatabaseKeys {
    public enum Protection: String { case passcode, keyring, file }

    public enum Status: Equatable {
        /// There is no database yet.
        case absent
        /// An account signed in before encryption (or by an older version): TDLib's files are open to whoever reads them.
        case plain
        /// The key is stored, but TDLib has not confirmed it: the encryption was interrupted, or is under way.
        case unfinished
        case encrypted(Protection)
        /// The record is there but cannot be read.
        case damaged
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case passcodeNeeded
        case keyring(KeyringError)
        /// What was read is not the key that was made.
        case wrongKey
        case damaged
        case noSpace
        case cannotWrite(String)
        case tdlib(String)

        public var description: String {
            switch self {
            case .passcodeNeeded: return "the passcode is needed for the database's key"
            case let .keyring(error): return error.description
            case .wrongKey: return "the stored key is not the database's"
            case .damaged: return "the key's record cannot be read"
            case .noSpace: return "there is not enough free space"
            case let .cannotWrite(text): return text
            case let .tdlib(text): return "TDLib: \(text)"
            }
        }
    }

    struct Slot: Codable, Equatable {
        /// The passcode this key is wrapped with (salt, cost, hash): enough to put a lost passcode.json back.
        var passcode: PasscodeStore.Record
        var sealed: Data
    }

    struct Record: Codable, Equatable {
        enum Stage: String, Codable { case preparing, pending, ready }
        var version = 1
        /// Names the key in the keyring; not the account.
        var id = UUID().uuidString
        var stage = Stage.preparing
        var check = Data()
        /// The key itself: anyone who can read this file has it.
        var file: Data?
        var keyring = false
        var passcodes: [Slot] = []

        var protection: Protection { file != nil ? .file : keyring ? .keyring : .passcode }
    }

    private enum Loaded { case none, damaged, record(Record) }

    public let root: URL
    private let keyring: Keyring?
    private let passcode: PasscodeStore?
    /// The half of scrypt's output that wraps keys, with the salt it belongs to, once the passcode was typed.
    private var wrap: (salt: Data, key: Data)?
    /// The keys this process has used, by record id.
    private var known: [String: Data] = [:]
    private var migrating = false
    /// Told when what `status` says may have changed.
    public var onChange: (() -> Void)?
    /// Tests interrupt the work here: throwing is the program ending at that point.
    var step: ((String) throws -> Void)?

    public init(root: URL, keyring: Keyring?, passcode: PasscodeStore?) {
        self.root = root.standardizedFileURL
        self.keyring = keyring
        self.passcode = passcode
        passcode?.keys = self
    }

    // MARK: One at a time

    private var busy = false
    private var queue: [CheckedContinuation<Void, Never>] = []

    /// Everything that changes records runs alone, here and among AlkuGram's windows (a lock file beside the accounts): it
    /// waits for the keyring in the middle, and a passcode that changed meanwhile would leave a key wrapped with neither.
    private func alone<T>(_ body: () async throws -> T) async throws -> T {
        if busy { await withCheckedContinuation { queue.append($0) } } else { busy = true }
        defer { if queue.isEmpty { busy = false } else { queue.removeFirst().resume() } }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let lock = Glibc.open(root.appendingPathComponent(".database-keys.lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw Failure.cannotWrite("the accounts' folder cannot be written") }
        defer { close(lock) }
        let end = Date().addingTimeInterval(lockTime)
        while flock(lock, LOCK_EX | LOCK_NB) != 0 {
            guard Date() < end else { throw Failure.cannotWrite("another window is changing the keys") }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return try await body()
    }
    var lockTime: TimeInterval = 20

    // MARK: The record

    public nonisolated static func recordURL(_ folder: URL) -> URL { folder.appendingPathComponent("alkugram/database-key.json") }

    private nonisolated static func binlogs(_ folder: URL) -> [URL] {
        ["td.binlog", "td.binlog.new", "td_test.binlog", "td_test.binlog.new"].map { folder.appendingPathComponent("db/" + $0) }
    }
    public nonisolated static func hasDatabase(_ folder: URL) -> Bool { binlogs(folder).contains { FileManager.default.fileExists(atPath: $0.path) } }

    private func load(_ folder: URL) -> Loaded {
        let url = Self.recordURL(folder)
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        guard let data = try? Data(contentsOf: url), let record = try? JSONDecoder().decode(Record.self, from: data), record.version == 1 else { return .damaged }
        return .record(record)
    }

    private func save(_ record: Record, _ folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do { try SafeFile.write(try encoder.encode(record), to: Self.recordURL(folder)) } catch { throw Failure.cannotWrite("\(error)") }
        onChange?()
    }

    /// Changes the record as it is on the disk now.
    @discardableResult
    private func update(_ folder: URL, _ body: (inout Record) throws -> Void) throws -> Record {
        guard case var .record(record) = load(folder) else { throw Failure.damaged }
        let before = record
        try body(&record)
        if record != before { try save(record, folder) }
        return record
    }

    public func status(_ folder: URL) -> Status {
        switch load(folder) {
        case .damaged: return .damaged
        case .none: return Self.hasDatabase(folder) ? .plain : .absent
        case let .record(record):
            switch record.stage {
            case .preparing: return Self.hasDatabase(folder) ? .plain : .absent
            case .pending: return .unfinished
            case .ready: return .encrypted(record.protection)
            }
        }
    }

    /// The folders beside this one that have a key.
    private func folders() -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted().map { root.appendingPathComponent($0) }.filter { FileManager.default.fileExists(atPath: Self.recordURL($0).path) }
    }

    // MARK: Getting a key

    private var currentWrap: Data? {
        guard let wrap, let record = passcode?.record, record.salt == wrap.salt else { return nil }
        return wrap.key
    }

    private static func sealName(_ record: Record) -> String { "AlkuGram database key \(record.version) \(record.id)" }

    private func obtain(_ record: Record, prompt: Bool, fresh: Bool = false) async throws -> Data {
        func isRight(_ key: Data) -> Bool { KeySeal.check(key) == record.check }
        if !fresh, let key = known[record.id], isRight(key) { return key }
        if let key = record.file, isRight(key) { return key }
        if let wrap {
            for slot in record.passcodes { if let key = KeySeal.open(slot.sealed, with: wrap.key, name: Self.sealName(record)), isRight(key) { return key } }
        }
        // A wrapped key counts only while there is a passcode: turning it off may have been interrupted.
        let isWrapped = !record.passcodes.isEmpty && passcode?.isSet == true
        if record.keyring {
            do {
                guard let keyring else { throw KeyringError.absent }
                let key = try await keyring.load(id: record.id, prompt: prompt && !isWrapped)
                if isRight(key) { return key }
                if !isWrapped { throw Failure.wrongKey }
            } catch let error as KeyringError {
                if !isWrapped { throw Failure.keyring(error) }
            }
        }
        guard !record.passcodes.isEmpty else { throw Failure.wrongKey }
        throw Failure.passcodeNeeded
    }

    /// What TDLib should be given for this account, the likeliest first; an empty key is a database without one. A new
    /// account gets a key now; one that already has a database without a key keeps it so until `migrate`.
    public func candidates(_ folder: URL, prompt: Bool) async throws -> [Data] {
        let plain = Data()
        switch load(folder) {
        case .damaged: throw Failure.damaged
        case let .record(record) where record.stage != .preparing:
            let key = try await obtain(record, prompt: prompt)
            known[record.id] = key
            return [key, plain]
        default:
            if Self.hasDatabase(folder) { return [plain] }
            return [try await alone { try await prepare(folder, prompt: prompt) }]
        }
    }

    /// Makes and stores a key for this account (or finds the one an interrupted try left). When this returns, the key
    /// has been read back from where it is kept.
    private func prepare(_ folder: URL, prompt: Bool) async throws -> Data {
        switch load(folder) {
        case .damaged: throw Failure.damaged
        case .none:
            try save(Record(), folder)
            try step?("named")
        case let .record(record) where record.stage != .preparing:
            let key = try await obtain(record, prompt: prompt)
            known[record.id] = key
            return key
        case .record: break
        }
        guard case var .record(record) = load(folder) else { throw Failure.damaged }
        let key = KeySeal.random()
        record.check = KeySeal.check(key)
        try await store(key, in: &record, prompt: prompt)
        try step?("stored")
        record.stage = .pending
        try save(record, folder)
        try step?("pending")
        guard case let .record(written) = load(folder), written == record, try await obtain(written, prompt: false, fresh: true) == key else {
            throw Failure.cannotWrite("the key was not read back")
        }
        known[record.id] = key
        return key
    }

    /// Finds the key a place: wrapped with the passcode when there is one, else in the keyring, else in the file.
    private func store(_ key: Data, in record: inout Record, prompt: Bool) async throws {
        if let wrap = currentWrap, let passcode = passcode?.record {
            guard let sealed = KeySeal.seal(key, with: wrap, name: Self.sealName(record)) else { throw Failure.cannotWrite("the key was not wrapped") }
            record.passcodes = [Slot(passcode: passcode.essence, sealed: sealed)]
        } else {
            await keepOpenly(key, in: &record, prompt: prompt)
        }
    }

    private func keepOpenly(_ key: Data, in record: inout Record, prompt: Bool) async {
        if let keyring {
            do {
                try await keyring.save(key, id: record.id, prompt: prompt)
                if try await keyring.load(id: record.id, prompt: false) == key {
                    record.keyring = true
                    return
                }
            } catch {}
        }
        record.file = key
    }

    // MARK: TDLib

    /// TDLib opened the database with `key`.
    public func opened(_ folder: URL, with key: Data) async {
        guard case .record = load(folder) else { return }
        try? await alone { await confirm(folder, key) }
    }

    private func confirm(_ folder: URL, _ key: Data) async {
        do {
            try update(folder) { record in
                if key.isEmpty {
                    // An older copy of the database was put back, or the encryption was interrupted before TDLib switched.
                    if record.stage == .ready { record.stage = .pending }
                } else if record.stage == .pending, KeySeal.check(key) == record.check { record.stage = .ready }
            }
            try step?("confirmed")
            await settle(folder)
        } catch {}
        onChange?()
    }

    /// Encrypts the database of a running account that has none (or finishes what was interrupted).
    public func migrate(_ account: Account) async throws {
        guard !migrating else { return }
        migrating = true
        defer { migrating = false; onChange?() }
        let folder = account.config.directory
        // TDLib writes its binlog anew beside the old one, and ends the program when the disk is full.
        let size = Self.binlogs(folder).reduce(Int64(0)) { $0 + Int64(((try? FileManager.default.attributesOfItem(atPath: $1.path))?[.size] as? Int) ?? 0) }
        if let free = SafeFile.freeSpace(at: folder), free < size * 2 + (32 << 20) { throw Failure.noSpace }
        try await alone { try await encrypt(account, folder) }
    }

    private func encrypt(_ account: Account, _ folder: URL) async throws {
        let key = try await prepare(folder, prompt: true)
        try step?("before TDLib")
        do {
            _ = try await account.client.request(TDObject("setDatabaseEncryptionKey", ["new_encryption_key": key.base64EncodedString()]))
        } catch {
            // The record stays: whatever TDLib did, the key or none opens the database.
            throw Failure.tdlib((error as? TDError)?.message ?? "\(error)")
        }
        try step?("after TDLib")
        await confirm(folder, key)
    }

    // MARK: The passcode

    /// The right passcode was typed. Called on the main thread.
    nonisolated func passcodeRight(_ key: Data) {
        MainActor.assumeIsolated {
            guard let salt = passcode?.record?.salt else { return }
            wrap = (salt, key)
            Task { try? await alone { for folder in folders() { await settle(folder) } } }
        }
    }

    /// Changes the passcode (nil: turns it off) with `write`, which writes or removes passcode.json: that is the moment it
    /// changes. Before it every key gets a second way that fits the new passcode, after it the old ways go.
    func changePasscode(to next: PasscodeStore.Record?, key: Data?, write: () -> Bool) async -> Bool {
        (try? await alone {
            guard await passcodeWillChange(to: next, key: key), write() else { return false }
            await passcodeChanged(key: key)
            return true
        }) ?? false
    }

    /// False: some key would be lost, so the passcode must stay as it is.
    private func passcodeWillChange(to next: PasscodeStore.Record?, key wrapKey: Data?) async -> Bool {
        for folder in folders() {
            guard case let .record(record) = load(folder) else { continue }
            if record.stage == .preparing { continue }
            do {
                let key = try await obtain(record, prompt: true)
                if let next, let wrapKey {
                    guard let sealed = KeySeal.seal(key, with: wrapKey, name: Self.sealName(record)) else { return false }
                    try update(folder) { $0.passcodes.append(Slot(passcode: next.essence, sealed: sealed)) }
                } else if record.file == nil, !record.keyring {
                    var open = record
                    await keepOpenly(key, in: &open, prompt: true)
                    try update(folder) { $0.file = open.file; $0.keyring = open.keyring }
                }
                try step?("rewrapped")
            } catch {
                // A key that is not wrapped at all stays where it is, and is wrapped once it can be read.
                if next != nil, record.keyring, error is Failure, case .keyring? = error as? Failure { continue }
                return false
            }
        }
        do { try step?("before passcode") } catch { return false }
        return true
    }

    private func passcodeChanged(key: Data?) async {
        do { try step?("after passcode") } catch { return }
        wrap = nil
        if let key, let salt = passcode?.record?.salt { wrap = (salt, key) }
        for folder in folders() { await settle(folder) }
        onChange?()
    }

    /// Leaves one way to the key, the one that fits the passcode as it is now. Only the ways that are no longer needed go, and
    /// only once the remaining one is on the disk.
    private func settle(_ folder: URL) async {
        guard case let .record(record) = load(folder), record.stage != .preparing else { return }
        do {
            if passcode?.isSet == true {
                guard let wrap = currentWrap, let current = passcode?.record else { return }
                func fits(_ slot: Slot) -> Bool {
                    slot.passcode.salt == current.salt && KeySeal.open(slot.sealed, with: wrap, name: Self.sealName(record)).map { KeySeal.check($0) == record.check } == true
                }
                if !record.passcodes.contains(where: fits) {
                    let key = try await obtain(record, prompt: false)
                    guard let sealed = KeySeal.seal(key, with: wrap, name: Self.sealName(record)) else { return }
                    try update(folder) { $0.passcodes.append(Slot(passcode: current.essence, sealed: sealed)) }
                }
                try step?("wrapped")
                // From the keyring first: a record that no longer names it would leave the key there for good.
                if record.keyring {
                    guard let keyring else { return }
                    try await keyring.remove(id: record.id)
                }
                try update(folder) { $0.passcodes.removeAll { !fits($0) }; $0.file = nil; $0.keyring = false }
            } else if !record.passcodes.isEmpty, record.file != nil || record.keyring {
                _ = try await obtain(record, prompt: false, fresh: true)
                try update(folder) { $0.passcodes = [] }
            }
        } catch {} // tried again at the next unlock
    }

    /// Before the window decides whether to lock: when passcode.json is lost or damaged but a key can only be had with the
    /// passcode, the file comes back from the copy beside that key.
    public func repairPasscode() {
        guard let passcode, passcode.record == nil else { return }
        for folder in folders() {
            guard case let .record(record) = load(folder), record.stage != .preparing, record.file == nil, !record.keyring, let slot = record.passcodes.last else { continue }
            if passcode.restore(slot.passcode) { return }
        }
    }

    /// Whether this account's key can be had only with the passcode, which has not been typed.
    public func needsPasscode(_ folder: URL) -> Bool {
        guard case let .record(record) = load(folder), record.stage != .preparing else { return false }
        return record.file == nil && !record.keyring && known[record.id] == nil && currentWrap == nil
    }

    // MARK: Starting again

    /// For the AlkuGram that starts in this one's place (another account): what it needs to stay unlocked.
    public var handover: Data? { currentWrap }

    public func take(handover key: Data) {
        guard key.count == 32, let salt = passcode?.record?.salt else { return }
        wrap = (salt, key)
    }

    // MARK: Giving up

    /// The account's folder is about to be deleted (it logged out, or its key cannot be had): its key leaves the keyring.
    public func discard(_ folder: URL) async {
        guard case let .record(record) = load(folder) else { return }
        known[record.id] = nil
        if record.keyring || record.stage == .preparing { try? await keyring?.remove(id: record.id) }
    }
}

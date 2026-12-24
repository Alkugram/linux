import CCrypto
import Foundation

/// The local passcode: one for every account on this computer, in `passcode.json` next to the accounts' folders (0600). Only a
/// salted scrypt hash is kept, never the passcode.
///
/// What it protects: AlkuGram's window, and the keys of the encrypted databases (DatabaseKeys). scrypt gives 64 bytes, of which
/// the file keeps the first half; the second half is never stored. `check` hands it out (`.right(databaseKey:)`) and `keys`
/// gets it to wrap each account's key. An account whose database is not encrypted is only covered, not protected: whoever can
/// read this user's files can read it.
public final class PasscodeStore {
    public enum Answer: Equatable {
        case right(databaseKey: Data)
        case wrong
        /// Too many wrong ones: nothing is checked for so many seconds.
        case wait(Int)
    }

    struct Record: Codable, Equatable {
        var version = 1
        var kdf = "scrypt"
        var n: UInt64 = 1 << 16, r: UInt64 = 8, p: UInt64 = 1
        var salt = Data()
        var hash = Data()
        /// Auto-lock after so many seconds without input; nil: off.
        var timeout: Int?
        /// Wrong passcodes since the last right one, and when the next may be tried (seconds since 1970).
        var failures = 0
        var blockedUntil: Double = 0
        /// The hash of the one-time pass an unlocked AlkuGram leaves to the one it starts in its place.
        var pass: Data?
        var passUntil: Double = 0

        var isUsable: Bool { version == 1 && kdf == "scrypt" && hash.count == 32 && salt.count >= 16 }
        /// What tells whether a typed passcode is the right one, without the counters: kept beside each wrapped key too.
        var essence: Record {
            var copy = Record()
            (copy.version, copy.kdf, copy.n, copy.r, copy.p, copy.salt, copy.hash, copy.timeout) = (version, kdf, n, r, p, salt, hash, timeout)
            return copy
        }
    }

    /// The Mac's auto-lock of a new passcode: five minutes.
    public static let defaultTimeout = 300
    static let longestWait = 300.0

    public let url: URL
    public var now: () -> Date = Date.init
    /// Told when the passcode or its auto-lock changed.
    public var onChange: (() -> Void)?
    /// The databases' keys, which are wrapped with the passcode: told before and after it changes.
    /// Kept strongly (both live as long as the app): a passcode changed without them would lock their keys away.
    public var keys: DatabaseKeys?
    private let queue = DispatchQueue(label: "alkugram.passcode", qos: .userInitiated)

    public init(url: URL) {
        self.url = url
    }

    /// Read each time: another window of AlkuGram (another account) may have changed it.
    var record: Record? {
        guard let r = (try? Data(contentsOf: url)).flatMap({ try? JSONDecoder().decode(Record.self, from: $0) }), r.isUsable else { return nil }
        return r
    }

    /// A file that cannot be read counts: the app stays locked then (Log Out is the way out), it does not open by itself.
    public var isSet: Bool { FileManager.default.fileExists(atPath: url.path) }

    public var timeout: Int? {
        get { record?.timeout }
        set {
            guard var next = record else { return }
            next.timeout = newValue
            if save(next) { onChange?() }
        }
    }

    // MARK: Changing it

    /// Sets the passcode, or replaces it (after `check`). `done(false)`: the file could not be written.
    public func set(_ passcode: String, done: @escaping (Bool) -> Void) {
        let before = record
        var next = Record()
        next.timeout = before == nil ? Self.defaultTimeout : before?.timeout
        next.salt = Self.random(16)
        queue.async {
            let key = Self.derive(passcode, next)
            DispatchQueue.main.async {
                guard let key else { done(false); return }
                next.hash = Data(key.prefix(32))
                // The databases' keys are wrapped with the new passcode first: if that fails, the old one stays.
                self.change(to: next, key: Data(key.suffix(32)), write: { self.save(next) }, done: done)
            }
        }
    }

    /// Turns the passcode off (after `check`): the databases' keys are first kept without it. `done(false)`: it stays on.
    public func turnOff(done: @escaping (Bool) -> Void) {
        change(to: nil, key: nil, write: { self.remove() }, done: done)
    }

    private func change(to next: Record?, key: Data?, write: @escaping () -> Bool, done: @escaping (Bool) -> Void) {
        guard let keys else {
            let saved = write()
            if saved, next != nil { onChange?() }
            done(saved)
            return
        }
        Task { @MainActor in
            let changed = await keys.changePasscode(to: next, key: key, write: write)
            if changed, next != nil { self.onChange?() }
            done(changed)
        }
    }

    /// Puts back a lost or damaged file from the copy kept beside a wrapped key.
    func restore(_ copy: Record) -> Bool { copy.isUsable && save(copy) }

    /// Removes the file (the last account logged out; `turnOff` is for a passcode that still wraps keys).
    @discardableResult
    public func remove() -> Bool {
        do { try FileManager.default.removeItem(at: url) } catch {
            if FileManager.default.fileExists(atPath: url.path) { return false }
        }
        onChange?()
        return true
    }

    // MARK: Checking

    /// Seconds until the next passcode may be tried.
    public var wait: Int {
        guard let record else { return 0 }
        return Int(min(max(0, record.blockedUntil - now().timeIntervalSince1970), Self.longestWait).rounded(.up))
    }

    /// Checks a passcode off the main thread and answers on it. The try is counted before the check, so quitting meanwhile
    /// does not give it back.
    public func check(_ passcode: String, done: @escaping (Answer) -> Void) {
        let seconds = wait
        if seconds > 0 { done(.wait(seconds)); return }
        // Turned off meanwhile, in another window.
        guard isSet else { done(.right(databaseKey: Data())); return }
        guard var tried = record, !passcode.isEmpty else { done(.wrong); return }
        tried.failures += 1
        // The first four are free, then 5 s, 10 s, 20 s… up to five minutes.
        if tried.failures >= 5 { tried.blockedUntil = now().timeIntervalSince1970 + min(5 * pow(2, Double(min(tried.failures - 5, 10))), Self.longestWait) }
        _ = save(tried)
        let checked = tried
        queue.async {
            let key = Self.derive(passcode, checked)
            DispatchQueue.main.async {
                guard let key, Self.equal(key.prefix(32), checked.hash) else { done(.wrong); return }
                if var right = self.record, right.hash == checked.hash {
                    right.failures = 0
                    right.blockedUntil = 0
                    _ = self.save(right)
                }
                let wrap = Data(key.suffix(32))
                self.keys?.passcodeRight(wrap)
                done(.right(databaseKey: wrap))
            }
        }
    }

    // MARK: Starting again unlocked

    /// The name of the environment variable the one-time pass travels in (switching accounts starts the app again).
    public static let passVariable = "ALKUGRAM_PASSCODE_PASS"

    /// A pass for the AlkuGram about to start in this one's place: good once, for half a minute.
    public func makePass() -> String? {
        guard var next = record else { return nil }
        let pass = Self.random(32)
        next.pass = Self.sha256(pass)
        next.passUntil = now().timeIntervalSince1970 + 30
        return save(next) ? pass.base64EncodedString() : nil
    }

    /// Whether `pass` is the one `makePass` left; it is used up either way.
    public func takePass(_ pass: String?) -> Bool {
        guard var next = record, let expected = next.pass else { return false }
        let left = next.passUntil - now().timeIntervalSince1970
        next.pass = nil
        next.passUntil = 0
        guard save(next), let given = pass.flatMap({ Data(base64Encoded: $0) }) else { return false }
        return left > 0 && left <= 30 && Self.equal(Self.sha256(given), expected)
    }

    // MARK: The file and the hash

    private func save(_ next: Record) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(next) else { return false }
        do { try SafeFile.write(data, to: url) } catch { return false }
        return true
    }

    static func derive(_ passcode: String, _ record: Record) -> Data? {
        // The same characters typed as one or as letter and accent are the same passcode.
        let secret = Array(passcode.precomposedStringWithCanonicalMapping.utf8), salt = [UInt8](record.salt)
        guard record.n <= 1 << 20, record.r <= 32, record.p <= 16 else { return nil }
        var key = [UInt8](repeating: 0, count: 64)
        let done = secret.withUnsafeBufferPointer { bytes in
            bytes.withMemoryRebound(to: CChar.self) {
                EVP_PBE_scrypt($0.baseAddress, secret.count, salt, salt.count, record.n, record.r, record.p, 512 << 20, &key, key.count)
            }
        }
        return done == 1 ? Data(key) : nil
    }

    private static func random(_ count: Int) -> Data { KeySeal.random(count) }

    private static func sha256(_ data: Data) -> Data {
        var out = [UInt8](repeating: 0, count: 32), length: UInt32 = 0
        _ = EVP_Digest([UInt8](data), data.count, &out, &length, EVP_sha256(), nil)
        return Data(out)
    }

    private static func equal(_ a: Data, _ b: Data) -> Bool {
        a.count == b.count && CRYPTO_memcmp([UInt8](a), [UInt8](b), a.count) == 0
    }
}

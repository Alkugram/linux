import AlkuCore
import CCrypto
import Foundation

/// A password while an export needs it: kept in memory only, never written or logged, wiped when the export ends.
public final class ExportPassword: CustomStringConvertible, CustomReflectable {
    public static let shortest = 8
    private var bytes: [UInt8]
    public init(_ text: String) { bytes = Array(text.precomposedStringWithCanonicalMapping.utf8) }
    public func wipe() {
        bytes.withUnsafeMutableBytes { if let start = $0.baseAddress { OPENSSL_cleanse(start, $0.count) } }
        bytes = []
    }
    deinit { wipe() }
    var isEmpty: Bool { bytes.isEmpty }
    func with<T>(_ body: ([UInt8]) -> T) -> T { body(bytes) }
    public var description: String { "ExportPassword" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// An export as a zip that 7-Zip, WinZip, Keka, The Unarchiver and libarchive open with its password: AES-256 as WinZip defines it (AE-2:
/// PBKDF2-HMAC-SHA1, AES in counter mode, HMAC-SHA1 over what is encrypted).
///
/// A zip shows the names of its files to everyone, and here these are the names of chats. So the export is first one plain zip, and
/// that is the only file of the encrypted one. The inner zip exists only as a stream; each file of the export is deleted as soon as it is in.
struct EncryptedArchive {
    enum Problem: Error { case cancelled, file(String), crypto }
    private struct Entry { var url: URL, name: [UInt8], size: UInt64, crc: UInt32 = 0, offset: UInt64 = 0 }

    /// Packs the folder (its own name included) into `destination`, readable by the user only. Written beside it as `.part` and renamed at the end.
    static func pack(_ folder: URL, into destination: URL, password: ExportPassword, isCancelled: () -> Bool = { false }, progress: (Double) -> Void = { _ in }) throws {
        guard !password.isEmpty else { throw Problem.crypto }
        var entries = try files(folder)
        let innerName = Array((folder.lastPathComponent + ".zip").utf8)
        // The length first, so that every header is right from the start.
        var length: UInt64 = 0
        try writeZip(&entries, dry: true, isCancelled: isCancelled) { length += UInt64($0.count) } skip: { length += $0 }

        let part = destination.deletingLastPathComponent().appendingPathComponent("." + destination.lastPathComponent + ".part")
        let fd = open(part.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Problem.file(String(cString: strerror(errno))) }
        var isDone = false
        defer {
            close(fd)
            if !isDone { unlink(part.path) }
        }
        var output = Output(fd)
        guard let cipher = Cipher(password) else { throw Problem.crypto }
        let stored = length + 16 + 2 + 10, big = stored >= 0xFFFF_FFFF
        let (time, date) = dosTime(Date())
        // Method 99, AE-2 (no checksum of the contents is given away), 256 bits, stored.
        let aes: [UInt8] = le(UInt16(0x9901)) + le(UInt16(7)) + le(UInt16(2)) + Array("AE".utf8) + [3] + le(UInt16(0))
        func sizes() -> [UInt8] { big ? le(UInt32.max) + le(UInt32.max) : le(UInt32(stored)) + le(UInt32(length)) }
        let wide = big ? le(UInt16(1)) + le(UInt16(16)) + le(length) + le(stored) : []
        let common = le(UInt16(51)) + le(UInt16(0x0801)) + le(UInt16(99)) + le(time) + le(date) + le(UInt32(0)) + sizes() + le(UInt16(innerName.count)) + le(UInt16(aes.count + wide.count))
        try output.write(le(UInt32(0x0403_4b50)) + common + innerName + wide + aes)
        try output.write(cipher.salt + cipher.check)
        var done: UInt64 = 0, told = -1
        try writeZip(&entries, dry: false, isCancelled: isCancelled) { bytes in
            guard var sealed = cipher.seal(bytes) else { throw Problem.crypto }
            try output.write(sealed)
            sealed.removeAll()
            done += UInt64(bytes.count)
            let percent = Int(Double(done) / Double(max(1, length)) * 100)
            if percent != told { told = percent; progress(Double(done) / Double(max(1, length))) }
        } skip: { _ in }
        guard done == length, let mac = cipher.finish() else { throw Problem.crypto }
        try output.write(mac)
        let start = output.written
        try output.write(le(UInt32(0x0201_4b50)) + le(UInt16(0x033F)) + common + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt32(0o100600) << 16) + le(UInt32(0)) + innerName + wide + aes)
        try output.write(end(count: 1, start: start, size: output.written - start))
        try output.flush()
        guard fsync(fd) == 0 else { throw Problem.file(String(cString: strerror(errno))) }
        // Never over a file that came meanwhile (`link` refuses that); a drive without hard links gets a rename.
        if link(part.path, destination.path) == 0 { unlink(part.path) } else {
            let why = errno
            guard why != EEXIST, rename(part.path, destination.path) == 0 else { throw Problem.file(String(cString: strerror(why))) }
        }
        isDone = true
    }

    private static func files(_ folder: URL) throws -> [Entry] {
        var found: [Entry] = []
        let root = folder.standardizedFileURL.path, top = folder.lastPathComponent
        guard let walk = FileManager.default.enumerator(atPath: root) else { throw Problem.file(top) }
        for case let path as String in walk {
            var info = stat()
            guard lstat(root + "/" + path, &info) == 0 else { throw Problem.file(path) }
            guard info.st_mode & S_IFMT == S_IFREG else { continue }
            found.append(Entry(url: URL(fileURLWithPath: root + "/" + path), name: Array((top + "/" + path).utf8), size: UInt64(info.st_size)))
        }
        return found.sorted { $0.name.lexicographicallyPrecedes($1.name) }
    }

    /// The plain zip, its files stored as they are. `dry`: only as long as it will be, through `write` and `skip`.
    private static func writeZip(_ entries: inout [Entry], dry: Bool, isCancelled: () -> Bool, write: ([UInt8]) throws -> Void, skip: (UInt64) -> Void) throws {
        var at: UInt64 = 0
        func put(_ bytes: [UInt8]) throws { at += UInt64(bytes.count); try write(bytes) }
        let (time, date) = dosTime(Date())
        func head(_ e: Entry, extra: Int) -> [UInt8] {
            let size = e.size >= 0xFFFF_FFFF ? UInt32.max : UInt32(e.size)
            return le(UInt16(45)) + le(UInt16(0x0800)) + le(UInt16(0)) + le(time) + le(date) + le(e.crc) + le(size) + le(size) + le(UInt16(e.name.count)) + le(UInt16(extra))
        }
        for i in entries.indices {
            entries[i].offset = at
            if !dry { entries[i].crc = try checksum(entries[i], isCancelled) }
            let e = entries[i], wide = e.size >= 0xFFFF_FFFF ? le(UInt16(1)) + le(UInt16(16)) + le(e.size) + le(e.size) : []
            try put(le(UInt32(0x0403_4b50)) + head(e, extra: wide.count) + e.name + wide)
            if dry { skip(e.size); at += e.size; continue }
            var left = e.size
            try read(e.url, isCancelled) { bytes in
                guard UInt64(bytes.count) <= left else { throw Problem.file(e.url.lastPathComponent) }
                left -= UInt64(bytes.count)
                try put(bytes)
            }
            guard left == 0 else { throw Problem.file(e.url.lastPathComponent) }
            unlink(e.url.path)
        }
        let start = at
        for e in entries {
            var wide: [UInt8] = []
            if e.size >= 0xFFFF_FFFF { wide += le(e.size) + le(e.size) }
            if e.offset >= 0xFFFF_FFFF { wide += le(e.offset) }
            if !wide.isEmpty { wide = le(UInt16(1)) + le(UInt16(wide.count)) + wide }
            try put(le(UInt32(0x0201_4b50)) + le(UInt16(0x032D)) + head(e, extra: wide.count) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt32(0o100600) << 16)
                    + le(e.offset >= 0xFFFF_FFFF ? UInt32.max : UInt32(e.offset)) + e.name + wide)
        }
        try put(end(count: UInt64(entries.count), start: start, size: at - start))
    }

    private static func end(count: UInt64, start: UInt64, size: UInt64) -> [UInt8] {
        var bytes: [UInt8] = []
        if count >= 0xFFFF || start >= 0xFFFF_FFFF || size >= 0xFFFF_FFFF {
            bytes += le(UInt32(0x0606_4b50)) + le(UInt64(44)) + le(UInt16(45)) + le(UInt16(45)) + le(UInt32(0)) + le(UInt32(0)) + le(count) + le(count) + le(size) + le(start)
            bytes += le(UInt32(0x0706_4b50)) + le(UInt32(0)) + le(start + size) + le(UInt32(1))
        }
        let short = UInt16(clamping: count)
        return bytes + le(UInt32(0x0605_4b50)) + le(UInt16(0)) + le(UInt16(0)) + le(short) + le(short) + le(UInt32(clamping: size)) + le(UInt32(clamping: start)) + le(UInt16(0))
    }

    private static func read(_ url: URL, _ isCancelled: () -> Bool, _ body: ([UInt8]) throws -> Void) throws {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw Problem.file(url.lastPathComponent) }
        defer { close(fd) }
        var buffer = [UInt8](repeating: 0, count: 1 << 18)
        while true {
            if isCancelled() { throw Problem.cancelled }
            let count = Foundation.read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { throw Problem.file(url.lastPathComponent) }
            if count == 0 { return }
            try body(count == buffer.count ? buffer : Array(buffer[..<count]))
        }
    }
    private static func checksum(_ entry: Entry, _ isCancelled: () -> Bool) throws -> UInt32 {
        var crc = UInt32.max
        try read(entry.url, isCancelled) { bytes in
            bytes.withUnsafeBufferPointer { bytes in crcTable.withUnsafeBufferPointer { table in
                for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
            } }
        }
        return ~crc
    }
    private static let crcTable: [UInt32] = (0..<256).map { n in (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 } }

    private static func le<T: FixedWidthInteger>(_ value: T) -> [UInt8] { withUnsafeBytes(of: value.littleEndian) { Array($0) } }
    private static func dosTime(_ date: Date) -> (UInt16, UInt16) {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return (UInt16(c.hour! << 11 | c.minute! << 5 | c.second! / 2), UInt16(max(0, c.year! - 1980) << 9 | c.month! << 5 | c.day!))
    }

    private struct Output {
        let fd: Int32
        private(set) var written: UInt64 = 0
        private var waiting: [UInt8] = []
        init(_ fd: Int32) { self.fd = fd }
        mutating func write(_ bytes: [UInt8]) throws {
            waiting += bytes
            written += UInt64(bytes.count)
            if waiting.count >= 1 << 20 { try flush() }
        }
        mutating func flush() throws {
            var at = 0
            while at < waiting.count {
                let count = waiting.withUnsafeBytes { Foundation.write(fd, $0.baseAddress! + at, $0.count - at) }
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw Problem.file(String(cString: strerror(errno))) }
                at += count
            }
            waiting.removeAll(keepingCapacity: true)
        }
    }

    /// WinZip's AES: the counter is little-endian and begins with 1, so its blocks are made here and encrypted one by one (ECB).
    private final class Cipher {
        let salt: [UInt8], check: [UInt8]
        private let aes: OpaquePointer, mac: OpaquePointer
        private var counter: UInt64 = 0
        private var pad: [UInt8] = [], used = 0

        init?(_ password: ExportPassword) {
            var salt = [UInt8](repeating: 0, count: 16), keys = [UInt8](repeating: 0, count: 66)
            defer { OPENSSL_cleanse(&keys, keys.count) }
            guard RAND_bytes(&salt, 16) == 1 else { return nil }
            let made = password.with { bytes in
                bytes.withUnsafeBytes { PKCS5_PBKDF2_HMAC_SHA1($0.bindMemory(to: CChar.self).baseAddress, Int32($0.count), salt, 16, 1000, 66, &keys) }
            }
            guard made == 1, let aes = EVP_CIPHER_CTX_new() else { return nil }
            guard let mac = HMAC_CTX_new() else { EVP_CIPHER_CTX_free(aes); return nil }
            self.aes = aes
            self.mac = mac
            self.salt = salt
            check = Array(keys[64...])
            guard EVP_EncryptInit_ex(aes, EVP_aes_256_ecb(), nil, keys, nil) == 1, EVP_CIPHER_CTX_set_padding(aes, 0) == 1,
                  keys.withUnsafeBytes({ HMAC_Init_ex(mac, $0.baseAddress! + 32, 32, EVP_sha1(), nil) }) == 1 else { return nil }
        }
        deinit { EVP_CIPHER_CTX_free(aes); HMAC_CTX_free(mac) }

        private func more() -> Bool {
            var blocks = [UInt8](repeating: 0, count: 1 << 16)
            blocks.withUnsafeMutableBytes { raw in
                for at in stride(from: 0, to: raw.count, by: 16) { counter += 1; raw.storeBytes(of: counter.littleEndian, toByteOffset: at, as: UInt64.self) }
            }
            var next = [UInt8](repeating: 0, count: blocks.count + 16), length: Int32 = 0
            guard EVP_EncryptUpdate(aes, &next, &length, blocks, Int32(blocks.count)) == 1, Int(length) == blocks.count else { return false }
            pad = next
            used = 0
            return true
        }

        func seal(_ bytes: [UInt8]) -> [UInt8]? {
            var out = bytes, at = 0
            while at < out.count {
                if pad.isEmpty || used == 1 << 16 { guard more() else { return nil } }
                let count = min(out.count - at, 1 << 16 - used)
                out.withUnsafeMutableBufferPointer { out in pad.withUnsafeBufferPointer { pad in for i in 0..<count { out[at + i] ^= pad[used + i] } } }
                at += count
                used += count
            }
            return HMAC_Update(mac, out, out.count) == 1 ? out : nil
        }

        func finish() -> [UInt8]? {
            var code = [UInt8](repeating: 0, count: 20), length: UInt32 = 0
            return HMAC_Final(mac, &code, &length) == 1 && length == 20 ? Array(code[..<10]) : nil
        }
    }
}

/// Runs an export into a private folder of the account and packs it from there: no plain copy is ever where the user looks for the
/// export. The folder goes when the run ends, whatever its end, and what a crash left goes at the next launch.
@MainActor
final class EncryptedExport {
    let password: ExportPassword
    private let account: URL, destination: String
    private(set) var staging: URL
    private let flag = Flag()
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        func set() { lock.lock(); on = true; lock.unlock() }
        var isSet: Bool { lock.lock(); defer { lock.unlock() }; return on }
    }

    private static func root(_ account: URL) -> URL { account.appendingPathComponent("alkugram/export-staging", isDirectory: true) }
    static func sweep(_ account: URL) { try? FileManager.default.removeItem(at: root(account)) }

    init(_ password: ExportPassword, account: URL, destination: String) throws {
        self.password = password
        self.account = account
        self.destination = destination
        staging = Self.root(account).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(Self.root(account).path, 0o700)
        chmod(staging.path, 0o700)
    }

    func cancel() { flag.set() }

    /// The finished export's folder, which lies in `staging`; the zip's address.
    func pack(_ folder: URL, progress: @escaping @MainActor (Double) -> Void) async throws -> URL {
        let root = URL(fileURLWithPath: destination, isDirectory: true), name = folder.lastPathComponent
        var url = root.appendingPathComponent(name + ".zip"), index = 2
        while FileManager.default.fileExists(atPath: url.path) { url = root.appendingPathComponent("\(name)_\(index).zip"); index += 1 }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        nonisolated(unsafe) let password = password
        let flag = flag, target = url
        try await Task.detached {
            try EncryptedArchive.pack(folder, into: target, password: password, isCancelled: { flag.isSet }) { fraction in
                Task { @MainActor in progress(fraction) }
            }
        }.value
        return url
    }

    func end() {
        password.wipe()
        try? FileManager.default.removeItem(at: staging)
    }

    static func words(_ error: Error) -> String? {
        switch error as? EncryptedArchive.Problem {
        case let .file(why): return Strings.shared("EncryptedExport.CreationFailed", fallback: "Couldn't create the encrypted export.") + " " + why
        case .crypto: return Strings.shared("EncryptedExport.CreationFailed", fallback: "Couldn't create the encrypted export.")
        case .cancelled, nil: return nil
        }
    }
}

/// alkugram.export.password.loom: the password of an encrypted export, typed twice.
@MainActor
public enum ExportPasswordPage {
    /// What is wrong with it, and in which field; nil when it will do.
    static func problem(_ first: String, _ second: String, _ strings: Strings) -> (field: String, text: String)? {
        if first.count < ExportPassword.shortest { return ("password", strings("AlkuGram.Export.Password.Short").replacingOccurrences(of: "%d", with: "\(ExportPassword.shortest)")) }
        return first == second ? nil : ("again", strings("AlkuGram.Export.Password.Different"))
    }

    /// Deletes what a run that was killed left.
    public static func sweep(_ account: Account) { EncryptedExport.sweep(account.config.directory) }

    /// nil: given up.
    public static func ask(_ modals: ModalHost, _ strings: Strings, done: @escaping (ExportPassword?) -> Void) {
        weak var modal: Modal?
        var password: ExportPassword?
        modal = modals.open("alkugram.export.password") { _ in
            for name in ["export.password", "export.again"] { modal?.view.secretField(name).clear() }
            done(password)
        }
        modal?.onEmit = { name, _ in
            guard name == "check", let modal else { return }
            let first = modal.view.secretField("export.password").text
            if let problem = problem(first, modal.view.secretField("export.again").text, strings) {
                modal.view.handle("wrong", [.string(problem.field), .string(problem.text)])
            } else {
                password = ExportPassword(first)
                modal.finish(.null)
            }
        }
    }
}

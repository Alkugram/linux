import AlkuCore
import Foundation

/// The spaces behind phrases, byte for byte as the Mac keeps them (HiddenSpace): a folder with 32 places, all of which look
/// used. `header` is a salt, 32 records and noise; the record of a phrase opens with Argon2id of it and holds the key of
/// the place's files. Without the phrase nothing says which places are used, or what is in them.
struct HiddenSpaceHeader {
    static let size = 8192, saltSize = 32, slotCount = 32, slotSize = 128, nonceSize = 16
    static let sealedSize = slotSize - nonceSize - HiddenSpaceCrypto.tagSize
    static let paddingOffset = saltSize + slotCount * slotSize
    private static let version: UInt8 = 1

    private(set) var bytes: Data

    init?(bytes: Data) {
        guard bytes.count == Self.size else { return nil }
        self.bytes = Data(bytes)
    }

    static func random() -> HiddenSpaceHeader { HiddenSpaceHeader(bytes: HiddenSpaceCrypto.random(size))! }

    var salt: Data { Data(bytes[0..<Self.saltSize]) }
    /// Changes with every record, not with the noise.
    var revision: Data { HiddenSpaceCrypto.sha256(Data(bytes[0..<Self.paddingOffset])) }

    static func range(_ index: Int) -> Range<Int> { saltSize + index * slotSize ..< saltSize + (index + 1) * slotSize }
    func record(_ index: Int) -> Data { Data(bytes[Self.range(index)]) }
    mutating func setRecord(_ record: Data, at index: Int) { bytes.replaceSubrange(Self.range(index), with: record) }
    mutating func randomizePadding() { bytes.replaceSubrange(Self.paddingOffset..<Self.size, with: HiddenSpaceCrypto.random(Self.size - Self.paddingOffset)) }

    static func number(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }

    static func directoryName(salt: Data, index: Int) -> String {
        HiddenSpaceCrypto.sha256(Data("TGHS v1 directory".utf8) + salt + number(index)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    static func keys(master: SecretBytes, salt: Data, index: Int) -> HiddenSpaceKeys {
        HiddenSpaceKeys(HiddenSpaceCrypto.hkdf(master, salt: salt, info: Data("TGHS v1 slot".utf8) + number(index), length: 64))
    }

    private static func tag(_ keys: HiddenSpaceKeys, _ index: Int, _ nonce: Data, _ ciphertext: Data) -> SecretBytes {
        HiddenSpaceCrypto.hmac(keys.authentication, Data("TGHS v1 record".utf8) + number(index) + nonce + ciphertext)
    }

    static func seal(root: SecretBytes, keys: HiddenSpaceKeys, index: Int) throws -> Data {
        let plain = SecretBytes(count: sealedSize)
        plain.withUnsafeMutableBytes { bytes in
            bytes[0] = version
            root.withUnsafeBytes { (bytes.baseAddress! + 1).copyMemory(from: $0.baseAddress!, byteCount: 32) }
        }
        let nonce = HiddenSpaceCrypto.random(nonceSize)
        var ciphertext = Data(count: sealedSize)
        try plain.withUnsafeBytes { from in try ciphertext.withUnsafeMutableBytes { try HiddenSpaceCrypto.ctr(key: keys.encryption, counter: nonce, from, into: $0) } }
        return nonce + ciphertext + tag(keys, index, nonce, ciphertext).copyData()
    }

    static func open(_ record: Data, keys: HiddenSpaceKeys, index: Int) -> SecretBytes? {
        let nonce = Data(record.prefix(nonceSize)), ciphertext = Data(record.dropFirst(nonceSize).prefix(sealedSize))
        let authentic = tag(keys, index, nonce, ciphertext).isEqual(to: HiddenSpaceCrypto.secret(Data(record.suffix(HiddenSpaceCrypto.tagSize))))
        // Decrypted in any case, so that a wrong phrase takes as long as a right one.
        let plain = SecretBytes(count: sealedSize)
        let decrypted: Void? = ciphertext.withUnsafeBytes { from in plain.withUnsafeMutableBytes { try? HiddenSpaceCrypto.ctr(key: keys.encryption, counter: nonce, from, into: $0) } }
        guard authentic, decrypted != nil, plain.withUnsafeBytes({ $0[0] }) == version else { return nil }
        return plain.slice(1..<33)
    }
}

struct HiddenSpaceKeys {
    let encryption: SecretBytes
    let authentication: SecretBytes
    init(_ material: SecretBytes) {
        encryption = material.slice(0..<32)
        authentication = material.slice(32..<64)
    }
}

/// An opened space: its place in the store and the key of its files.
public final class HiddenSpaceSlot {
    static let chunk = 8192
    static let smallestFile = HiddenSpaceHeader.nonceSize + chunk + HiddenSpaceCrypto.tagSize

    public let index: Int
    let directory: URL
    let salt: Data
    let root: SecretBytes
    let keys: HiddenSpaceKeys

    init(index: Int, directory: URL, salt: Data, root: SecretBytes, keys: HiddenSpaceKeys) {
        self.index = index
        self.directory = directory
        self.salt = salt
        self.root = root
        self.keys = keys
    }

    private func fileKeys(_ label: String) -> HiddenSpaceKeys {
        HiddenSpaceKeys(HiddenSpaceCrypto.hkdf(root, salt: Data(), info: Data("TGHS v1 key sealed \(label)".utf8), length: 64))
    }

    private static func tag(_ keys: HiddenSpaceKeys, _ label: String, _ nonce: Data, _ ciphertext: Data) -> SecretBytes {
        HiddenSpaceCrypto.hmac(keys.authentication, Data("TGHS v1 sealed".utf8) + Data(label.utf8) + HiddenSpaceHeader.number(ciphertext.count) + nonce + ciphertext)
    }

    /// Sealed, with noise after it up to a multiple of 8 KB: the size says little of what is inside.
    func write(_ data: Data, name: String, label: String) throws {
        let size = max(Self.chunk, (data.count + 4 + Self.chunk - 1) / Self.chunk * Self.chunk)
        let plain = HiddenSpaceHeader.number(data.count) + data + HiddenSpaceCrypto.random(size - 4 - data.count)
        let keys = fileKeys(label), nonce = HiddenSpaceCrypto.random(HiddenSpaceHeader.nonceSize)
        let ciphertext = try HiddenSpaceCrypto.ctr(key: keys.encryption, counter: nonce, plain)
        let sealed = nonce + ciphertext + Self.tag(keys, label, nonce, ciphertext).copyData()
        try HiddenSpaceStore.locked(directory.deletingLastPathComponent()) { try SafeFile.write(sealed, to: directory.appendingPathComponent(name)) }
    }

    func read(name: String, label: String) -> Data? {
        guard let sealed = try? Data(contentsOf: directory.appendingPathComponent(name)), sealed.count >= Self.smallestFile else { return nil }
        let keys = fileKeys(label), nonce = Data(sealed.prefix(HiddenSpaceHeader.nonceSize))
        let ciphertext = Data(sealed.dropFirst(HiddenSpaceHeader.nonceSize).dropLast(HiddenSpaceCrypto.tagSize))
        guard Self.tag(keys, label, nonce, ciphertext).isEqual(to: HiddenSpaceCrypto.secret(Data(sealed.suffix(HiddenSpaceCrypto.tagSize)))),
              let plain = try? HiddenSpaceCrypto.ctr(key: keys.encryption, counter: nonce, ciphertext) else { return nil }
        let length = plain.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        return length <= plain.count - 4 ? Data(plain.dropFirst(4).prefix(length)) : nil
    }
}

/// The folder of all spaces, shared by the accounts of this computer. Its methods take a while (Argon2id over 64 MB): call
/// those with a phrase off the main thread.
public final class HiddenSpaceStore: @unchecked Sendable {
    public enum Creation { case created(HiddenSpaceSlot), existing(HiddenSpaceSlot)
        public var slot: HiddenSpaceSlot { switch self { case let .created(slot), let .existing(slot): return slot } }
    }

    public let directory: URL
    let parameters: HiddenSpaceKDFParameters
    /// How often a phrase was derived, for tests.
    private(set) var derivations = 0
    private var headerURL: URL { directory.appendingPathComponent("header") }
    /// Which places are used, readable without a phrase (as the Mac keeps it with its settings): a new phrase must not take
    /// the place of another.
    private var occupiedURL: URL { directory.appendingPathComponent("occupied") }

    public convenience init(directory: URL) { self.init(directory: directory, parameters: .standard) }
    init(directory: URL, parameters: HiddenSpaceKDFParameters) {
        self.directory = directory
        self.parameters = parameters
    }

    public var isPrepared: Bool { FileManager.default.fileExists(atPath: headerURL.path) }
    var revision: Data? { header()?.revision }

    func header() -> HiddenSpaceHeader? { (try? Data(contentsOf: headerURL)).flatMap(HiddenSpaceHeader.init) }
    private func folder(_ salt: Data, _ index: Int) -> URL { directory.appendingPathComponent(HiddenSpaceHeader.directoryName(salt: salt, index: index), isDirectory: true) }

    /// Makes the folder with all its places. A header that is there but cannot be read is left alone: it holds the keys.
    public func prepare() throws {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try locked {
            if header() == nil {
                guard !files.fileExists(atPath: headerURL.path) else { throw HiddenSpaceError.headerUnavailable }
                try SafeFile.write(HiddenSpaceHeader.random().bytes, to: headerURL)
            }
            guard let salt = header()?.salt else { throw HiddenSpaceError.headerUnavailable }
            for index in 0..<HiddenSpaceHeader.slotCount {
                try files.createDirectory(at: folder(salt, index), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
        }
    }

    /// Every place gets a file for each account, filled with noise where nothing is sealed, and all are written
    /// again: which place was changed last does not show in the files' dates.
    public func refresh(names: [String] = []) throws {
        try locked {
            guard var header = header() else { throw HiddenSpaceError.headerUnavailable }
            let files = FileManager.default
            var sizes: [String: [Int]] = [:]
            for name in names { sizes[name] = [] }
            let folders = (0..<HiddenSpaceHeader.slotCount).map { folder(header.salt, $0) }
            for folder in folders {
                for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] {
                    let url = folder.appendingPathComponent(name)
                    if name.hasPrefix(".") { try? files.removeItem(at: url); continue }
                    sizes[name, default: []].append(((try? files.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? HiddenSpaceSlot.smallestFile)
                }
            }
            for folder in folders {
                for (name, known) in sizes.sorted(by: { $0.key < $1.key }) {
                    let url = folder.appendingPathComponent(name)
                    if files.fileExists(atPath: url.path) {
                        if let data = try? Data(contentsOf: url) { try SafeFile.write(data, to: url) }
                    } else {
                        try SafeFile.write(HiddenSpaceCrypto.random(known.randomElement() ?? HiddenSpaceSlot.smallestFile), to: url)
                    }
                }
            }
            header.randomizePadding()
            try SafeFile.write(header.bytes, to: headerURL)
        }
    }

    // MARK: Phrases

    public func unlock(phrase: String) -> HiddenSpaceSlot? { HiddenSpacePhrase.bytes(phrase).flatMap { evaluate($0).slot } }

    /// The space of a phrase, and the header it was looked for in (nil when nothing could be looked for).
    func evaluate(_ password: SecretBytes) -> (slot: HiddenSpaceSlot?, revision: Data?) {
        guard let header = header(), let master = try? derive(password, header.salt) else { return (nil, nil) }
        return (match(master, header), header.revision)
    }

    public func create(phrase: String) throws -> Creation {
        guard let password = HiddenSpacePhrase.bytes(phrase) else { throw HiddenSpaceError.phraseTooShort }
        guard let salt = header()?.salt else { throw HiddenSpaceError.headerUnavailable }
        let master = try derive(password, salt)
        return try locked {
            guard var header = header(), header.salt == salt else { throw HiddenSpaceError.slotChanged }
            if let existing = match(master, header) { return .existing(existing) }
            let used = occupied()
            guard let index = (0..<HiddenSpaceHeader.slotCount).filter({ !used.contains($0) }).randomElement() else { throw HiddenSpaceError.noFreeSlot }
            // Noted first: a place counted as used for nothing is better than one written over.
            try note(used.union([index]))
            let root = HiddenSpaceCrypto.randomSecret(32), keys = HiddenSpaceHeader.keys(master: master, salt: salt, index: index)
            try scrub(folder(salt, index))
            header.setRecord(try HiddenSpaceHeader.seal(root: root, keys: keys, index: index), at: index)
            header.randomizePadding()
            try SafeFile.write(header.bytes, to: headerURL)
            return .created(HiddenSpaceSlot(index: index, directory: folder(salt, index), salt: salt, root: root, keys: keys))
        }
    }

    public func changePhrase(of slot: HiddenSpaceSlot, to phrase: String) throws -> HiddenSpaceSlot {
        guard let password = HiddenSpacePhrase.bytes(phrase) else { throw HiddenSpaceError.phraseTooShort }
        let master = try derive(password, slot.salt)
        return try locked {
            var header = try owned(slot)
            if let other = match(master, header) {
                guard other.index == slot.index else { throw HiddenSpaceError.phraseInUse }
                return other
            }
            let keys = HiddenSpaceHeader.keys(master: master, salt: slot.salt, index: slot.index)
            header.setRecord(try HiddenSpaceHeader.seal(root: slot.root, keys: keys, index: slot.index), at: slot.index)
            header.randomizePadding()
            try SafeFile.write(header.bytes, to: headerURL)
            return HiddenSpaceSlot(index: slot.index, directory: slot.directory, salt: slot.salt, root: slot.root, keys: keys)
        }
    }

    /// Forgets a space for good: its record and files become noise.
    public func remove(_ slot: HiddenSpaceSlot) throws {
        try locked {
            var header = try owned(slot)
            header.setRecord(HiddenSpaceCrypto.random(HiddenSpaceHeader.slotSize), at: slot.index)
            header.randomizePadding()
            try SafeFile.write(header.bytes, to: headerURL)
            try scrub(slot.directory)
            try note(occupied().subtracting([slot.index]))
        }
    }

    private func owned(_ slot: HiddenSpaceSlot) throws -> HiddenSpaceHeader {
        guard let header = header(), header.salt == slot.salt,
              HiddenSpaceHeader.open(header.record(slot.index), keys: slot.keys, index: slot.index)?.isEqual(to: slot.root) == true else { throw HiddenSpaceError.slotChanged }
        return header
    }

    private func scrub(_ folder: URL) throws {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] {
            try SafeFile.write(HiddenSpaceCrypto.random(HiddenSpaceSlot.smallestFile), to: folder.appendingPathComponent(name))
        }
    }

    private func derive(_ password: SecretBytes, _ salt: Data) throws -> SecretBytes {
        derivations += 1
        return try HiddenSpaceCrypto.argon2id(password, salt: salt, parameters)
    }

    /// Tries all places, also after the right one.
    private func match(_ master: SecretBytes, _ header: HiddenSpaceHeader) -> HiddenSpaceSlot? {
        var found: HiddenSpaceSlot?
        for index in 0..<HiddenSpaceHeader.slotCount {
            let keys = HiddenSpaceHeader.keys(master: master, salt: header.salt, index: index)
            let root = HiddenSpaceHeader.open(header.record(index), keys: keys, index: index)
            if let root, found == nil { found = HiddenSpaceSlot(index: index, directory: folder(header.salt, index), salt: header.salt, root: root, keys: keys) }
        }
        return found
    }

    private func occupied() -> Set<Int> { Set(((try? Data(contentsOf: occupiedURL)) ?? Data()).map(Int.init)) }
    private func note(_ slots: Set<Int>) throws { try SafeFile.write(Data(slots.sorted().map(UInt8.init)), to: occupiedURL) }

    private func locked<R>(_ body: () throws -> R) throws -> R { try Self.locked(directory, body) }

    /// One program at a time: accounts run as programs of their own while they are switched.
    static func locked<R>(_ directory: URL, _ body: () throws -> R) throws -> R {
        let file = open(directory.appendingPathComponent("lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw HiddenSpaceError.lockUnavailable }
        defer { close(file) }
        while flock(file, LOCK_EX) != 0 { guard errno == EINTR else { throw HiddenSpaceError.lockUnavailable } }
        return try body()
    }
}

// MARK: - What a space holds

extension HiddenSpaceSlot {
    private static let chatsLabel = "hidden chats", prefsLabel = "hidden chats prefs"
    public static func files(of user: Int64) -> [String] { ["chats-u\(user)", "prefs-u\(user)"] }

    /// The chats an account keeps in this space.
    public func chats(of user: Int64) -> Set<Int64> {
        guard let data = read(name: Self.files(of: user)[0], label: Self.chatsLabel), data.count % 8 == 0 else { return [] }
        let bytes = [UInt8](data)
        return Set(stride(from: 0, to: bytes.count, by: 8).map { start in Int64(bitPattern: (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[start + $1]) << (8 * UInt64($1)) }) })
    }

    public func setChats(_ chats: Set<Int64>, of user: Int64) throws {
        let data = chats.sorted().reduce(into: Data()) { data, id in withUnsafeBytes(of: id.littleEndian) { data.append(contentsOf: $0) } }
        try write(data, name: Self.files(of: user)[0], label: Self.chatsLabel)
    }

    /// The line over the list that says to choose chats was closed.
    public func hintDismissed(of user: Int64) -> Bool { read(name: Self.files(of: user)[1], label: Self.prefsLabel)?.first == 1 }
    public func dismissHint(of user: Int64) { try? write(Data([1]), name: Self.files(of: user)[1], label: Self.prefsLabel) }
}

extension HiddenSpaceStore {
    /// An account leaves a space for good; the space goes with the last account in it.
    public func remove(_ slot: HiddenSpaceSlot, user: Int64) throws {
        let own = HiddenSpaceSlot.files(of: user)
        let others = ((try? FileManager.default.contentsOfDirectory(atPath: slot.directory.path)) ?? []).filter { name in
            name.hasPrefix("chats-u") && !own.contains(name) && Int64(name.dropFirst("chats-u".count)).map { !slot.chats(of: $0).isEmpty } == true
        }
        guard !others.isEmpty else { try remove(slot); return }
        try slot.setChats([], of: user)
    }
}

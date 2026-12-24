import Foundation

public enum KeyringError: Error, Equatable, CustomStringConvertible {
    /// There is no Secret Service here (no session bus, no GNOME Keyring, KWallet or KeePassXC).
    case absent
    /// It is locked, and was not unlocked.
    case locked
    /// It is there and unlocked, but has no such key.
    case notFound
    case failed(String)

    public var description: String {
        switch self {
        case .absent: return "there is no keyring"
        case .locked: return "the keyring is locked"
        case .notFound: return "the keyring does not have the key"
        case let .failed(text): return "the keyring failed: \(text)"
        }
    }
}

/// Where the desktop keeps programs' secrets (SecretService in AlkuDesktop). `prompt`: the desktop may ask the user to
/// unlock it, which can take as long as they like.
@MainActor public protocol Keyring: AnyObject {
    /// Keeps `key` under `id`, in place of an older one.
    func save(_ key: Data, id: String, prompt: Bool) async throws
    func load(id: String, prompt: Bool) async throws -> Data
    /// Fine when it is not there.
    func remove(id: String) async throws
}

/// A keyring in memory, for tests and demo mode.
@MainActor public final class MemoryKeyring: Keyring {
    public var items: [String: Data] = [:]
    public var isAbsent = false
    public var isLocked = false
    /// Whether the user unlocks it when asked.
    public var unlocks = true
    public private(set) var prompts = 0

    nonisolated public init() {}

    private func use(prompt: Bool) throws {
        if isAbsent { throw KeyringError.absent }
        guard isLocked else { return }
        guard prompt else { throw KeyringError.locked }
        prompts += 1
        guard unlocks else { throw KeyringError.locked }
        isLocked = false
    }

    public func save(_ key: Data, id: String, prompt: Bool) async throws { try use(prompt: prompt); items[id] = key }
    public func load(id: String, prompt: Bool) async throws -> Data {
        try use(prompt: prompt)
        guard let key = items[id] else { throw KeyringError.notFound }
        return key
    }
    public func remove(id: String) async throws { try use(prompt: false); items[id] = nil }
}

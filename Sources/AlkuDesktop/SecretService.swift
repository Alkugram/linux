import AlkuCore
import Foundation

/// The desktop's keyring over D-Bus (org.freedesktop.Secret.Service: GNOME Keyring, KWallet, KeePassXC), as libsecret talks to
/// it. The key travels over the session bus as it is (algorithm "plain"): only this user's programs are on that bus, and they
/// could ask the keyring for it as well.
@MainActor public final class SecretService: Keyring {
    static let name = "org.freedesktop.secrets", root = "/org/freedesktop/secrets"
    static let service = "org.freedesktop.Secret.Service", collection = "org.freedesktop.Secret.Collection"
    static let item = "org.freedesktop.Secret.Item", prompt = "org.freedesktop.Secret.Prompt"

    private let bus: DBusConnection
    private var session: String?

    public init(bus: DBusConnection) { self.bus = bus }

    /// Nil where there is no session bus.
    public static func onSessionBus() -> SecretService? {
        guard case let .success(bus) = DBusConnection.session() else { return nil }
        return SecretService(bus: bus)
    }

    // MARK: Keyring

    public func save(_ key: Data, id: String, prompt: Bool) async throws {
        let session = try await openSession()
        guard let collection = try await call(Self.root, Self.service, "ReadAlias", [.string("default")])[0]?.asString, collection != "/" else { throw KeyringError.absent }
        try await unlock([collection], prompt: prompt)
        let properties = DBusValue.dict([(Self.item + ".Label", .string(id.hasPrefix("hidden-") ? "AlkuGram: hidden messages key" : id.hasPrefix("webapp-") ? "AlkuGram: a mini app's secrets" : "AlkuGram: database key")), (Self.item + ".Attributes", .texts(Self.attributes(id)))])
        let secret = DBusValue.tuple([.objectPath(session), .bytes([]), .bytes([UInt8](key.base64EncodedString().utf8)), .string("text/plain")])
        let reply = try await call(collection, Self.collection, "CreateItem", [properties, secret, .bool(true)])
        if let path = reply[1]?.asString, path != "/" { _ = try await ask(path, prompt: prompt) }
    }

    public func load(id: String, prompt: Bool) async throws -> Data {
        let session = try await openSession()
        var found = try await search(id)
        if found.open.isEmpty, !found.locked.isEmpty {
            try await unlock([found.locked[0]], prompt: prompt)
            found.open = [found.locked[0]]
        }
        if found.open.isEmpty {
            // Some keyrings do not list what is in a locked collection.
            guard let collection = try await call(Self.root, Self.service, "ReadAlias", [.string("default")])[0]?.asString, collection != "/" else { throw KeyringError.absent }
            try await unlock([collection], prompt: prompt)
            found.open = try await search(id).open
        }
        guard let path = found.open.first else { throw KeyringError.notFound }
        let reply = try await call(path, Self.item, "GetSecret", [.objectPath(session)])
        guard case let .bytes(bytes)? = reply[0]?[2], let key = Data(base64Encoded: Data(bytes)) else { throw KeyringError.failed("not a key") }
        return key
    }

    public func remove(id: String) async throws {
        let found = try await search(id)
        if !found.locked.isEmpty { throw KeyringError.locked }
        for path in found.open {
            let reply = try await call(path, Self.item, "Delete", [])
            if let prompt = reply[0]?.asString, prompt != "/" { _ = try await ask(prompt, prompt: false) }
        }
    }

    // MARK: The service

    /// `xdg:schema` is what libsecret and Seahorse look at.
    private static func attributes(_ id: String) -> [(String, String)] { [("application", "org.alkugram.AlkuGram"), ("database-key", id), ("xdg:schema", "org.alkugram.AlkuGram.DatabaseKey")] }

    private func openSession() async throws -> String {
        if let session { return session }
        guard let path = try await call(Self.root, Self.service, "OpenSession", [.string("plain"), .variant(.string(""))])[1]?.asString else { throw KeyringError.failed("no session") }
        session = path
        return path
    }

    private func search(_ id: String) async throws -> (open: [String], locked: [String]) {
        let reply = try await call(Self.root, Self.service, "SearchItems", [.texts(Self.attributes(id))])
        return (reply[0]?.asObjectPaths ?? [], reply[1]?.asObjectPaths ?? [])
    }

    private func unlock(_ paths: [String], prompt: Bool) async throws {
        let reply = try await call(Self.root, Self.service, "Unlock", [.objectPaths(paths)])
        if reply[0]?.asObjectPaths?.isEmpty == false { return }
        guard let path = reply[1]?.asString, path != "/" else { throw KeyringError.locked }
        guard try await ask(path, prompt: prompt) else { throw KeyringError.locked }
    }

    /// Lets the desktop ask the user; false: they said no.
    private func ask(_ path: String, prompt: Bool) async throws -> Bool {
        guard prompt else {
            _ = try? await call(path, Self.prompt, "Dismiss", [])
            throw KeyringError.locked
        }
        let bus = bus
        let answer = Answer()
        // The keyring may also go away while it asks.
        bus.subscribe(sender: Self.name, path: path, interface: Self.prompt, signal: "Completed") { _, args in answer.finish(args[0] == .bool(false)) }
        bus.subscribe(sender: "org.freedesktop.DBus", path: "/org/freedesktop/DBus", interface: "org.freedesktop.DBus", signal: "NameOwnerChanged") { _, args in
            if args[0]?.asString == Self.name, args[2]?.asString == "" { answer.finish(false) }
        }
        _ = try await call(path, Self.prompt, "Prompt", [.string("")])
        return await answer.value()
    }

    /// The first answer, whether it comes before or after somebody waits for it.
    private final class Answer {
        private var result: Bool?
        private var waiting: CheckedContinuation<Bool, Never>?
        func finish(_ value: Bool) {
            guard result == nil else { return }
            result = value
            waiting?.resume(returning: value)
            waiting = nil
        }
        @MainActor func value() async -> Bool {
            if let result { return result }
            return await withCheckedContinuation { waiting = $0 }
        }
    }

    private func call(_ path: String, _ interface: String, _ method: String, _ arguments: [DBusValue]) async throws -> DBusValue {
        // The first call may have to start the keyring.
        let result = await withCheckedContinuation { done in
            bus.call(Self.name, path: path, interface: interface, method: method, arguments: .tuple(arguments), timeout: 25000) { done.resume(returning: $0) }
        }
        switch result {
        case let .success(value): return value
        case let .failure(error):
            if ["org.freedesktop.DBus.Error.ServiceUnknown", "org.freedesktop.DBus.Error.NameHasNoOwner"].contains(error.name) || error.name?.hasPrefix("org.freedesktop.DBus.Error.Spawn.") == true {
                session = nil
                throw KeyringError.absent
            }
            if error.name == "org.freedesktop.Secret.Error.IsLocked" { throw KeyringError.locked }
            if error.name == "org.freedesktop.Secret.Error.NoSession" { session = nil }
            throw KeyringError.failed("\(method): \(error.message)")
        }
    }
}

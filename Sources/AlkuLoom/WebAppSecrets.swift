import AlkuCore
import Foundation

/// SecureStorage of the mini apps: ten texts for each bot and account, in one item of the desktop's keyring. A file named
/// "secure" in the bot's folder says that there is one, so that signing out can take it from the keyring.
@MainActor
public final class WebAppSecrets {
    public enum Problem: String, Error { case unsupported = "UNSUPPORTED", key = "KEY_INVALID", value = "VALUE_INVALID", quota = "QUOTA_EXCEEDED", unknown = "UNKNOWN_ERROR", unavailable = "RESTORE_UNAVAILABLE" }
    static let most = 10, longestKey = 1024, largest = 1 << 20

    private let keyring: Keyring?
    private let folder: URL
    private let user: () -> Int64?
    /// One at a time: every change reads the item and writes it whole.
    private var last: Task<Void, Never>?
    /// The user did not unlock the keyring: no page makes the desktop ask again until AlkuGram starts anew.
    private var refused = false

    public init(keyring: Keyring?, folder: URL, user: @escaping () -> Int64?) {
        self.keyring = keyring
        self.folder = folder
        self.user = user
    }

    private func id(_ bot: Int64) throws -> String {
        guard let user = user() else { throw Problem.unknown }
        return "webapp-\(user)-\(bot)"
    }
    private func mark(_ bot: Int64) -> URL { folder.appendingPathComponent(String(bot), isDirectory: true).appendingPathComponent("secure") }

    private func use<T>(_ body: @escaping @MainActor (Keyring) async throws -> T) async throws -> T {
        guard let keyring else { throw Problem.unsupported }
        let before = last
        let task = Task { @MainActor () throws -> T in
            await before?.value
            do { return try await body(keyring) } catch let error as Problem { throw error } catch KeyringError.absent { throw Problem.unsupported } catch {
                if case KeyringError.locked = error { self.refused = true }
                throw Problem.unknown
            }
        }
        last = Task { _ = try? await task.value }
        return try await task.value
    }

    private func read(_ bot: Int64, _ keyring: Keyring) async throws -> [String: String] {
        do { return try JSONDecoder().decode([String: String].self, from: await keyring.load(id: id(bot), prompt: !refused)) } catch KeyringError.notFound { return [:] }
    }

    public func get(_ bot: Int64, _ key: String) async throws -> String? {
        // What was never written needs no keyring, and no question of the desktop's.
        guard keyring != nil else { throw Problem.unsupported }
        guard FileManager.default.fileExists(atPath: mark(bot).path) || last != nil else { return nil }
        return try await use { try await self.read(bot, $0)[key] }
    }

    public func set(_ bot: Int64, _ key: String, _ value: String?) async throws {
        guard !key.isEmpty, key.utf8.count <= Self.longestKey else { throw Problem.key }
        guard (value?.utf8.count ?? 0) <= Self.largest else { throw Problem.value }
        try await use { keyring in
            var kept = try await self.read(bot, keyring)
            kept[key] = value
            guard kept.count <= Self.most, kept.reduce(0, { $0 + $1.key.utf8.count + $1.value.utf8.count }) <= Self.largest else { throw Problem.quota }
            if kept.isEmpty { return try await self.drop(bot, keyring) }
            let mark = self.mark(bot)
            try FileManager.default.createDirectory(at: mark.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data().write(to: mark)
            try await keyring.save(JSONEncoder().encode(kept), id: self.id(bot), prompt: !self.refused)
        }
    }

    public func clear(_ bot: Int64) async throws { try await use { try await self.drop(bot, $0) } }

    private func drop(_ bot: Int64, _ keyring: Keyring) async throws {
        guard FileManager.default.fileExists(atPath: mark(bot).path) else { return }
        try await keyring.remove(id: id(bot))
        try? FileManager.default.removeItem(at: mark(bot))
    }

    /// The account signs out: everything the apps kept in the keyring goes. Call it before the folder is removed.
    public func forget() {
        guard let keyring, let user = user() else { return }
        let bots = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).appendingPathComponent("secure").path) }
        Task { @MainActor in for bot in bots { try? await keyring.remove(id: "webapp-\(user)-\(bot)") } }
    }
}

extension WebAppSession {
    /// SecureStorage's events. Other clients can bring over what a signed-out account left behind; nothing is left here.
    func secrets(_ event: String, _ data: [String: Any], _ id: String, _ sender: String) {
        guard let secrets = apps.secrets else { refuse(event, data, to: sender); return }
        let bot = request.bot
        Task { @MainActor in
            do {
                if event == "web_app_secure_storage_clear" {
                    try await secrets.clear(bot)
                    send("secure_storage_cleared", ["req_id": id], to: sender)
                    return
                }
                guard let key = data["key"] as? String else { throw WebAppSecrets.Problem.key }
                switch event {
                case "web_app_secure_storage_get_key":
                    send("secure_storage_key_received", ["req_id": id, "value": try await secrets.get(bot, key) ?? NSNull(), "can_restore": false], to: sender)
                case "web_app_secure_storage_save_key":
                    guard let value = data["value"], value is String || value is NSNull else { throw WebAppSecrets.Problem.value }
                    try await secrets.set(bot, key, value as? String)
                    send("secure_storage_key_saved", ["req_id": id], to: sender)
                default: throw WebAppSecrets.Problem.unavailable
                }
            } catch {
                send("secure_storage_failed", ["req_id": id, "error": (error as? WebAppSecrets.Problem ?? .unknown).rawValue], to: sender)
            }
        }
    }

    /// The camera opens in the main window after the user's click; what the code says goes to the page, which closes the
    /// scanner or waits for the next one.
    func scan(_ data: [String: Any], _ sender: String) async {
        let words = String((data["text"] as? String ?? "").prefix(64))
        let text = strings.filled("AlkuGram.Bot.App.Scan", [name], fallback: "Let %@ scan a QR code with the camera?") + (words.isEmpty ? "" : "\n\n" + words)
        guard let scan = apps.scanCode, await ask(name, text, ok: strings("AlkuGram.Bot.App.OpenCamera", fallback: "Open Camera")) else {
            send("scan_qr_popup_closed", [:], to: sender)
            return
        }
        apps.showMain()
        scanning = true
        await scan { [weak self] text in
            guard let self, self.scanning, !self.ended, !self.apps.isLocked else { return }
            self.send("qr_text_received", ["data": text], to: sender)
        }
        // The page closed it itself: it does not hear of that.
        if scanning { send("scan_qr_popup_closed", [:], to: sender) }
        scanning = false
    }
}

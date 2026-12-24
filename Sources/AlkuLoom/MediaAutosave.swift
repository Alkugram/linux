import AlkuCore
import Foundation
import LoomCore
import TDClient

/// Autosave: photos and videos that arrive and are downloaded are copied into a folder the user chose. Which chats, is the
/// account's setting (TDLib's autosaveSettings, as on phones); the folder is this device's. Without a folder nothing is
/// written. Nothing is downloaded for it.
public final class MediaAutosave {
    public static let folderKey = "data.autosave.folder"
    static let cacheKey = "data.autosave"
    static let scopes: [(id: String, field: String, type: String)] = [("private", "private_chat_settings", "autosaveSettingsScopePrivateChats"), ("groups", "group_settings", "autosaveSettingsScopeGroupChats"),
                                                                      ("channels", "channel_settings", "autosaveSettingsScopeChannelChats")]
    /// The slider's steps: TDLib takes 512 KB…4000 MB.
    static let sizes: [Int64] = [5, 10, 50, 100, 300, 500, 1000, 2000, 4000].map { $0 << 20 }

    private let account: Account, settings: LocalSettings
    private var rules: TDObject?
    private var asked = false
    /// Files on their way, the oldest first.
    private var waiting: [(file: Int64, message: HistoryMessage)] = []
    private var done: Set<String> = []
    private let queue = DispatchQueue(label: "alkugram.autosave", qos: .utility)
    /// A file is in the folder (tests).
    var onSaved: ((String) -> Void)?

    public init(account: Account, settings: LocalSettings) {
        self.account = account
        self.settings = settings
        account.files.onChange { [weak self] id in self?.arrived(id) }
    }

    private var folder: String? { settings.string(Self.folderKey).flatMap { $0.isEmpty ? nil : $0 } }

    /// Every update of TDLib's.
    public func handle(_ update: TDObject) {
        switch update.type {
        case "updateAutosaveSettings": asked = false; rules = nil // asked for again with the next message
        case "updateNewMessage":
            guard folder != nil, let message = update.object("message").flatMap(HistoryMessage.init), !message.isOutgoing, ["messagePhoto", "messageVideo"].contains(message.contentType),
                  message.selfDestruct == nil, account.store.chats[message.chatId]?.raw.object("type")?.type != "chatTypeSecret", let file = message.file, let id = file.int("id") else { return }
            waiting.append((id, message))
            if waiting.count > 500 { waiting.removeFirst() }
            loadRules()
            if account.files.state(file).isLocal { arrived(id) }
        default: break
        }
    }

    private func loadRules() {
        guard !asked else { return }
        asked = true
        account.client.send(TDObject("getAutosaveSettings")) { [weak self] result in
            guard let self else { return }
            guard result.type == "autosaveSettings" else { self.asked = false; return }
            self.rules = result
            for id in Set(self.waiting.map(\.file)) { self.arrived(id) }
        }
    }

    /// Whether the account's settings save this message: the chat's own rule, else its kind's.
    static func saves(_ message: HistoryMessage, size: Int64, in chat: ChatSummary?, _ rules: TDObject) -> Bool {
        let scope: String
        switch chat.map({ Store.notificationScope($0.raw) }) {
        case "notificationSettingsScopeGroupChats": scope = "group_settings"
        case "notificationSettingsScopeChannelChats": scope = "channel_settings"
        case nil: return false
        default: scope = "private_chat_settings"
        }
        let rule = rules.objects("exceptions").first { $0.int("chat_id") == message.chatId }?.object("settings") ?? rules.object(scope)
        guard let rule else { return false }
        return message.contentType == "messagePhoto" ? rule.bool("autosave_photos") : rule.bool("autosave_videos") && size <= rule.int("max_video_file_size") ?? 0
    }

    private func arrived(_ id: Int64) {
        guard let rules, let index = waiting.firstIndex(where: { $0.file == id }) else { return }
        let message = waiting[index].message, state = account.files.state(message.file)
        guard let path = state.path else { return }
        waiting.remove(at: index)
        // A hidden chat leaves nothing in an open folder, also while its space is open.
        guard !account.client.veil.isHidden(message.chatId) else { return }
        guard let folder, Self.saves(message, size: state.size, in: account.store.chats[message.chatId], rules) else { return }
        let unique = message.file?.object("remote")?.string("unique_id") ?? ""
        guard unique.isEmpty || !done.contains(unique) else { return }
        // Protected chats and messages keep what they hold.
        account.client.send(TDObject("getMessageProperties", ["chat_id": message.chatId, "message_id": message.id])) { [weak self] properties in
            guard let self, properties.type == "messageProperties", properties.bool("can_be_saved") else { return }
            if !unique.isEmpty { self.done.insert(unique) }
            let name = Self.safeName(message)
            self.queue.async {
                do {
                    let saved = try Self.copy(path, as: name, into: folder)
                    DispatchQueue.main.async { self.onSaved?(saved) }
                } catch {
                    FileHandle.standardError.write(Data("alkugram: autosave: \(error)\n".utf8))
                    DispatchQueue.main.async { self.done.remove(unique) }
                }
            }
        }
    }

    // MARK: Files

    /// A name a chat cannot misuse: no folder, no hidden file, no control characters, and always a picture's or video's ending.
    static func safeName(_ message: HistoryMessage) -> String { safeName(message.fileName, photo: message.contentType == "messagePhoto") }
    static func safeName(_ name: String, photo: Bool) -> String {
        let bad = CharacterSet.controlCharacters.union(.illegalCharacters).union(CharacterSet(charactersIn: "/\\:\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{200E}\u{200F}"))
        var clean = String(String.UnicodeScalarView(name.unicodeScalars.map { bad.contains($0) ? "_" : $0 })).trimmingCharacters(in: .whitespaces)
        while clean.hasPrefix(".") { clean.removeFirst() }
        let kinds = photo ? ["jpeg", "jpg", "png", "webp"] : ["mp4", "mov", "m4v", "webm", "mkv", "avi"], ending = (clean as NSString).pathExtension.lowercased()
        var stem = kinds.contains(ending) ? (clean as NSString).deletingPathExtension : clean
        // 255 bytes at most, with room for a number.
        while stem.utf8.count > 200 { stem.removeLast() }
        if stem.isEmpty { stem = photo ? "photo" : "video" }
        return stem + "." + (kinds.contains(ending) ? ending : kinds[0])
    }

    /// Copies into the folder under a free name: written beside it first, and linked, which never replaces a file.
    static func copy(_ path: String, as name: String, into folder: String) throws -> String {
        let files = FileManager.default
        var isFolder: ObjCBool = false
        guard files.fileExists(atPath: folder, isDirectory: &isFolder), isFolder.boolValue else { throw CocoaError(.fileNoSuchFile) }
        let root = folder as NSString, part = root.appendingPathComponent(".alkugram-\(UUID().uuidString)")
        defer { unlink(part) }
        try files.copyItem(atPath: path, toPath: part)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: part)
        let stem = (name as NSString).deletingPathExtension, ending = (name as NSString).pathExtension
        for number in 1...999 {
            let target = root.appendingPathComponent(number == 1 ? name : "\(stem) (\(number)).\(ending)")
            if link(part, target) == 0 { return target }
            guard errno != EEXIST else { continue }
            // A disk without links (FAT): copyItem does not replace a file either.
            guard !files.fileExists(atPath: target) else { continue }
            try files.copyItem(atPath: path, toPath: target)
            return target
        }
        throw CocoaError(.fileWriteFileExists)
    }
}

// MARK: - The page

extension SettingsLibrary {
    static let autosaveNames = ["alkuAutosave.state", "dataStorage.state"]

    func installAutosave(_ libraries: LoomLibraries) {
        let names = Self.autosaveNames, key = MediaAutosave.cacheKey
        source(libraries, "alkuAutosave.state", load: { [weak self] in self?.read(key, TDObject("getAutosaveSettings"), inDemo: true, publishing: names) }) { [weak self] _ in
            guard let self, let rules = self.server[key] else { return .record(["ready": .bool(false)]) }
            let folder = self.settings.string(MediaAutosave.folderKey) ?? "", home = NSHomeDirectory()
            let size = MediaAutosave.scopes.compactMap { rules.object($0.field)?.int("max_video_file_size") }.max() ?? 0
            return .record([
                "ready": .bool(true), "folder": .string(folder.hasPrefix(home + "/") ? "~" + folder.dropFirst(home.count) : folder),
                "scopes": .list(MediaAutosave.scopes.map { scope in
                    let rule = rules.object(scope.field)
                    return .record(["id": .string(scope.id), "photos": .bool(rule?.bool("autosave_photos") == true), "videos": .bool(rule?.bool("autosave_videos") == true)])
                }),
                "sizes": .list(MediaAutosave.sizes.map { .string(Self.size($0)) }),
                "size": .int(MediaAutosave.sizes.firstIndex { $0 >= size } ?? MediaAutosave.sizes.count - 1),
                "exceptions": .int(rules.objects("exceptions").count),
            ])
        }
        action(libraries, "alkuAutosave.toggle") { [weak self] args in
            guard args.count > 1, let scope = MediaAutosave.scopes.first(where: { $0.id == args[0].text }) else { return }
            let field = args[1].text == "photos" ? "autosave_photos" : "autosave_videos"
            self?.changeAutosave([scope]) { $0[field] = !$0.bool(field) }
        }
        action(libraries, "alkuAutosave.setSize") { [weak self] args in
            guard let index = args.first?.asInt, MediaAutosave.sizes.indices.contains(index) else { return }
            self?.changeAutosave(MediaAutosave.scopes) { $0["max_video_file_size"] = MediaAutosave.sizes[index] }
        }
        action(libraries, "alkuAutosave.selectFolder") { [weak self] _ in
            self?.pickFolder? { path in
                guard let path else { return }
                self?.settings.set(MediaAutosave.folderKey, path)
                self?.publish(names)
            }
        }
        action(libraries, "alkuAutosave.forgetFolder") { [weak self] _ in
            self?.settings.set(MediaAutosave.folderKey, nil)
            self?.publish(names)
        }
    }

    private func changeAutosave(_ scopes: [(id: String, field: String, type: String)], _ body: (inout TDObject) -> Void) {
        for scope in scopes {
            guard var all = server[MediaAutosave.cacheKey] else { return }
            let before = all.object(scope.field)
            var rule = TDObject("scopeAutosaveSettings", ["autosave_photos": before?.bool("autosave_photos") ?? false, "autosave_videos": before?.bool("autosave_videos") ?? false,
                                                          "max_video_file_size": min(max(before?.int("max_video_file_size") ?? 0, 512 << 10), 4000 << 20)])
            body(&rule)
            guard rule.fields as NSDictionary != (before?.fields ?? [:]) as NSDictionary else { continue }
            all[scope.field] = rule.fields
            serverChange(TDObject("setAutosaveSettings", ["scope": ["@type": scope.type], "settings": rule.fields]), cache: MediaAutosave.cacheKey, value: all, publishing: Self.autosaveNames)
        }
    }
}

extension FakeTDServer {
    /// Demo mode's autosave settings: off, as Telegram's are.
    public func installAutosave() {
        var rules: [String: Any] = ["@type": "autosaveSettings", "exceptions": [Any]()]
        for scope in MediaAutosave.scopes { rules[scope.field] = ["@type": "scopeAutosaveSettings", "autosave_photos": false, "autosave_videos": false, "max_video_file_size": 100 << 20] as [String: Any] }
        on("getAutosaveSettings") { _ in TDObject(rules) }
        on("setAutosaveSettings") { request in
            if let scope = MediaAutosave.scopes.first(where: { $0.type == request.object("scope")?.type }) { rules[scope.field] = request.object("settings")?.fields }
            return TDObject("ok")
        }
    }
}

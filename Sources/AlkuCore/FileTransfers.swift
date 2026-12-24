import Foundation
import TDClient

/// What is known about each file's download and upload: TDLib's `updateFile` over the file object a message carries,
/// which stays as it was when the message was loaded.
public final class FileTransfers {
    public struct State: Equatable {
        public var size: Int64 = 0
        public var downloaded: Int64 = 0
        public var uploaded: Int64 = 0
        public var isDownloading = false
        public var isUploading = false
        /// Where the whole file is, once it is here.
        public var path: String?

        public init() {}

        public init(_ file: TDObject) {
            let local = file.object("local"), remote = file.object("remote")
            size = file.int("size").flatMap { $0 > 0 ? $0 : nil } ?? file.int("expected_size") ?? 0
            downloaded = local?.int("downloaded_size") ?? 0
            isDownloading = local?.bool("is_downloading_active") ?? false
            if local?.bool("is_downloading_completed") == true, let place = local?.string("path"), !place.isEmpty { path = place }
            uploaded = remote?.int("uploaded_size") ?? 0
            isUploading = remote?.bool("is_uploading_active") ?? false
        }

        public var isLocal: Bool { path != nil }
        public var isActive: Bool { isDownloading || isUploading }
        /// 0…1 of the transfer going on.
        public var progress: Double {
            guard size > 0 else { return 0 }
            return min(1, max(0, Double(isUploading ? uploaded : downloaded) / Double(size)))
        }
    }

    private var known: [Int64: State] = [:]
    /// Asked for here, before TDLib says that it started: the row turns into a progress circle at once.
    private var asked: Set<Int64> = []
    /// In TDLib's list of downloads: those go on until they are taken out of it.
    private var listed: Set<Int64> = []
    private var waiting: [Int64: [(String?) -> Void]] = [:]
    private weak var client: TDClient?
    private var observers: [(Int64) -> Void] = []

    public init(client: TDClient?) { self.client = client }

    /// Called with a file's id after its state changed.
    public func onChange(_ body: @escaping (Int64) -> Void) { observers.append(body) }

    public func state(_ file: TDObject?) -> State {
        guard let file else { return State() }
        var state = State(file)
        guard let id = file.int("id") else { return state }
        if let newer = known[id] { state = newer }
        if asked.contains(id), !state.isLocal { state.isDownloading = true }
        return state
    }

    public func path(_ id: Int64) -> String? { known[id]?.path }

    public func apply(_ update: TDObject) {
        if update.type == "updateFile", let file = update.object("file") { take(file) }
    }

    /// Whether somebody waits for the whole file.
    public func isWanted(_ id: Int64) -> Bool { asked.contains(id) }

    private var watchers: [Int64: [UUID: (TDObject) -> Void]] = [:]
    /// Every word TDLib says about a file, with the part of it that is here (a video that plays while it comes). Ends with `unwatch`.
    public func watch(_ id: Int64, _ body: @escaping (TDObject) -> Void) -> UUID {
        let token = UUID()
        watchers[id, default: [:]][token] = body
        return token
    }
    public func unwatch(_ id: Int64, _ token: UUID) {
        watchers[id]?[token] = nil
        if watchers[id]?.isEmpty == true { watchers[id] = nil }
    }

    private func take(_ file: TDObject) {
        guard let id = file.int("id") else { return }
        for body in (watchers[id] ?? [:]).values { body(file) }
        let state = State(file)
        if state.isLocal || state.isDownloading { asked.remove(id) }
        let before = known[id]
        guard before != state else { return }
        known[id] = state
        if let path = state.path {
            finish(id, path)
        } else if before?.isDownloading == true, !state.isDownloading {
            finish(id, nil)
        }
        tell(id)
    }

    private func tell(_ id: Int64) { for body in observers { body(id) } }

    private func finish(_ id: Int64, _ path: String?) {
        let bodies = waiting.removeValue(forKey: id) ?? []
        for body in bodies { body(path) }
    }

    /// The files of the downloads list (Downloads.swift).
    public func setListed(_ ids: [Int64]) { listed = Set(ids) }

    /// `downloadFile` (a read: nothing is marked seen); `done` gets the path, nil when it failed or was cancelled. A file the
    /// user asked for names its message, and joins the downloads list.
    public func download(_ id: Int64, priority: Int = 32, message: (chat: Int64, id: Int64)? = nil, done: ((String?) -> Void)? = nil) {
        if let path = known[id]?.path { done?(path); return }
        if let done { waiting[id, default: []].append(done) }
        guard asked.insert(id).inserted else { return }
        tell(id)
        guard let message else { return start(id, priority) }
        client?.send(TDObject("addFileToDownloads", ["file_id": id, "chat_id": message.chat, "message_id": message.id, "priority": priority])) { [weak self] result in
            guard let self else { return }
            if result.type == "file" {
                self.listed.insert(id)
                self.take(result)
            } else { self.start(id, priority) } // a message that can't be in the list
        }
    }

    private func start(_ id: Int64, _ priority: Int) {
        client?.send(TDObject("downloadFile", ["file_id": id, "priority": priority, "offset": 0, "limit": 0, "synchronous": false])) { [weak self] result in
            guard let self else { return }
            if result.type == "file" {
                self.take(result)
            } else if result.type == "error" {
                self.asked.remove(id)
                self.finish(id, nil)
                self.tell(id)
            }
        }
    }

    public func cancel(_ id: Int64) {
        asked.remove(id)
        known[id]?.isDownloading = false
        finish(id, nil)
        if listed.remove(id) != nil { client?.send(TDObject("removeFileFromDownloads", ["file_id": id, "delete_from_cache": false])) }
        client?.send(TDObject("cancelDownloadFile", ["file_id": id, "only_if_pending": false]))
        tell(id)
    }
}

/// Whether a downloaded file may be handed to the desktop's default application. A program, or a file that says what
/// to run (.desktop, .AppImage, scripts, installers), came from somebody in a chat: it is only shown in its folder.
public enum FileOpening {
    static let programs: Set<String> = [
        "desktop", "appimage", "run", "bin", "elf", "out", "so", "ko", "sh", "bash", "zsh", "fish", "csh", "ksh", "command", "tool",
        "py", "pyc", "pyw", "pyz", "pl", "rb", "lua", "tcl", "php", "js", "mjs", "vbs", "ps1", "jar", "jnlp", "class",
        "exe", "msi", "bat", "cmd", "com", "scr", "pif", "lnk", "reg", "hta", "app", "dmg", "pkg", "apk",
        "deb", "rpm", "snap", "flatpak", "flatpakref", "flatpakrepo", "service", "directory", "url", "webloc", "theme",
    ]

    public static func mayOpen(path: String, name: String? = nil) -> Bool {
        for candidate in [path, name ?? ""] where !candidate.isEmpty {
            let ext = (candidate as NSString).pathExtension.lowercased().trimmingCharacters(in: .whitespaces)
            if programs.contains(ext) { return false }
        }
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        // The executable bit, and what the desktop would recognise whatever the file is called.
        if FileManager.default.isExecutableFile(atPath: path), getuid() != 0 { return false }
        if let mode = (try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber, mode.intValue & 0o111 != 0 { return false }
        let head = (try? handle.read(upToCount: 1024)) ?? Data()
        if head.starts(with: [0x7F, 0x45, 0x4C, 0x46]) || head.starts(with: [0x23, 0x21]) || head.starts(with: [0x4D, 0x5A]) { return false }
        return !String(decoding: head, as: UTF8.self).contains("[Desktop Entry]")
    }
}

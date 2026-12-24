import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The Downloads tab of the list's search (chatlist.downloads.loom, DownloadsLoomLibrary): TDLib's own list of the files
/// the user asked for, running and paused ones first, then those that are here. The list outlives a restart.
public final class Downloads {
    public struct Item {
        /// The file's id.
        public let id: Int64
        public let message: HistoryMessage
        public var isCompleted: Bool
        public var isPaused: Bool
        var added: Int64
    }

    private let account: Account
    private let history: ChatHistoryLibrary
    private let strings: Strings
    public private(set) var items: [Item] = []
    /// The list was asked for and came.
    public private(set) var isReady = false
    private var loading = false
    private var emitters: [UUID: (Value) -> Void] = [:]
    /// The list became empty or stopped being so.
    public var onChange: (() -> Void)?
    /// "open", "finder", "save", "forward" or "goto" of a file's message.
    public var onAction: ((String, HistoryMessage) -> Void)?
    public var onError: ((String) -> Void)?
    /// The search's text: what the names have to begin with.
    public var query = "" { didSet { if query != oldValue { publish() } } }

    public init(account: Account, history: ChatHistoryLibrary, strings: Strings) {
        self.account = account
        self.history = history
        self.strings = strings
        account.files.onChange { [weak self] id in
            if let self, !self.emitters.isEmpty, self.items.contains(where: { $0.id == id }) { self.publish() }
        }
    }

    public var isEmpty: Bool { items.isEmpty }

    // MARK: - The list

    /// Asks for the list (a read), once the account is ready.
    public func load() {
        guard !loading else { return }
        loading = true
        Task { @MainActor in
            var offset = "", all: [Item] = []
            for _ in 0..<5 {
                guard let page = try? await self.account.client.request(TDObject("searchFileDownloads", ["query": "", "only_active": false, "only_completed": false, "offset": offset, "limit": 100])),
                      page.type == "foundFileDownloads" else { break }
                all += page.objects("files").compactMap(Self.item)
                offset = page.string("next_offset") ?? ""
                self.isReady = true
                if offset.isEmpty { break }
            }
            self.loading = false
            guard self.isReady else { return }
            // What was added while the pages came is newer.
            let known = Set(all.map(\.id))
            self.set(self.items.filter { !known.contains($0.id) } + all)
        }
    }

    static func item(_ download: TDObject) -> Item? {
        guard let id = download.int("file_id"), let message = download.object("message") else { return nil }
        return Item(id: id, message: HistoryMessage(message), isCompleted: (download.int("complete_date") ?? 0) > 0, isPaused: download.bool("is_paused"), added: download.int("add_date") ?? 0)
    }

    public func apply(_ update: TDObject) {
        switch update.type {
        case "updateFileAddedToDownloads":
            guard let item = update.object("file_download").flatMap(Self.item) else { return }
            set([item] + items.filter { $0.id != item.id })
        case "updateFileDownload":
            guard let id = update.int("file_id"), let index = items.firstIndex(where: { $0.id == id }) else { return }
            var next = items
            next[index].isCompleted = (update.int("complete_date") ?? 0) > 0
            next[index].isPaused = update.bool("is_paused")
            set(next)
        case "updateFileRemovedFromDownloads":
            guard let id = update.int("file_id") else { return }
            set(items.filter { $0.id != id })
        default: break
        }
    }

    private func set(_ next: [Item]) {
        let had = !items.isEmpty
        items = next
        account.files.setListed(next.map(\.id))
        publish()
        if had == next.isEmpty { onChange?() }
    }

    // MARK: - The document

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("downloads.items") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.emitters[id] = emit
            emit(self.record())
            return { [weak self] in self?.emitters.removeValue(forKey: id) }
        }
        for name in ["control", "finder", "save", "forward", "goto", "delete"] {
            libraries.implementAction("downloads." + name) { [weak self] args, call in
                if let self, let id = args.first.flatMap({ Int64($0.text) }) { self.act(name, id) }
                call.reply()
            }
        }
        libraries.implementAction("downloads.clearRecent") { [weak self] _, call in self?.clearRecent(); call.reply() }
    }

    func act(_ name: String, _ id: Int64) {
        guard let item = items.first(where: { $0.id == id }) else { return }
        switch name {
        case "control":
            let state = account.files.state(item.message.file)
            if state.isLocal { onAction?("open", item.message) }
            else if state.isDownloading || item.isPaused { send("toggleDownloadIsPaused", ["file_id": id, "is_paused": !item.isPaused]) }
            else { Lockdown.download(item.message) { [account] in account.files.download(id, message: (item.message.chatId, item.message.id)) } }
        case "delete":
            // The copy on this computer; the message stays.
            send("removeFileFromDownloads", ["file_id": id, "delete_from_cache": true])
        default:
            if name != "goto", isProtected(item.message) { return }
            onAction?(name, item.message)
        }
    }

    func clearRecent() {
        send("removeAllFilesFromDownloads", ["only_active": false, "only_completed": true, "delete_from_cache": false])
    }

    private func send(_ request: String, _ fields: [String: Any]) {
        account.client.send(TDObject(request, fields)) { [weak self] answer in
            if answer.type == "error" { self?.onError?(answer.string("message") ?? "") }
        }
    }

    private func isProtected(_ message: HistoryMessage) -> Bool { account.store.chats[message.chatId]?.raw.bool("has_protected_content") == true }

    private func publish() {
        guard !emitters.isEmpty else { return }
        let value = record()
        for emit in emitters.values { emit(value) }
    }

    func record() -> Value {
        let needle = query.lowercased()
        let shown = items.filter { item in
            let name = item.message.fileName.lowercased()
            return needle.isEmpty || name.hasPrefix(needle) || name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(needle) }
        }
        return .record([
            "ready": .bool(true), "fileCaptionHeight": .num(15),
            "active": .list(shown.filter { !$0.isCompleted }.map(row)), "recent": .list(shown.filter(\.isCompleted).map(row)),
        ])
    }

    private func row(_ item: Item) -> Value {
        let message = item.message, state = account.files.state(message.file)
        let status = state.isLocal ? "local" : item.isPaused ? "paused" : state.isDownloading ? "fetching" : "remote"
        let content = message.content
        let media = ["document", "video", "audio", "animation", "photo"].lazy.compactMap { content?.object($0) }.first
        let picture = message.contentType == "messagePhoto" ? nil : media.flatMap { history.visualThumbnail($0, key: "\(message.chatId):\(message.id)") }
        let name = message.fileName
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: strings.language)
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        let protected = isProtected(message)
        return .record([
            "id": .string(String(item.id)), "fileName": name.isEmpty ? .null : .string(name),
            "sizeText": .string(ProfileModel.size(Int(state.size))), "date": .string(formatter.string(from: Date(timeIntervalSince1970: Double(message.date)))),
            "thumb": .string(picture ?? ProfileLibrary.tile((name as NSString).pathExtension.lowercased())), "previewCount": .int(picture == nil ? 0 : 1),
            "status": .string(status), "progress": .double(state.progress), "copyProtected": .bool(protected),
            "canForward": .bool(!protected && !HistoryStore.isSecret(message.chatId)),
        ])
    }
}

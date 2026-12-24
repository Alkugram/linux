import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// Storage Usage's Media, Files, Music and Voice (the Mac's StorageUsageMediaListLoomLibrary, `storage.medialist.loom`):
/// the cached files of messages, largest first, to look at, play, show in their chat or delete from the disk.
/// TDLib counts cached files by chat but does not name their messages, so they are looked for among the newest
/// messages with media: `pages` of 100 for every tab, of the one chat or of all.
public final class StorageMedia {
    static let tabs: [(id: String, filters: [String])] = [
        ("media", ["PhotoAndVideo", "Animation"]), ("files", ["Document"]), ("music", ["Audio"]), ("voice", ["VoiceAndVideoNote"]),
    ]
    static let pages = 5

    struct Item {
        let message: HistoryMessage
        let size: Int64
        var key: String { "\(message.chatId):\(message.id)" }
    }

    private(set) var items: [String: [Item]] = [:]
    var picked: Set<String> = []
    private var peer: Int64?
    private var turn = 0
    private var loadedAt = Date.distantPast
    private var emitters: [UUID: (tab: String, emit: (Value) -> Void)] = [:]
    private var audioEmitters: [UUID: (Value) -> Void] = [:]
    private let account: Account
    private let strings: Strings
    /// Told when the lists or the marks changed.
    var onChange: (() -> Void)?
    var isEditing: () -> Bool = { false }
    var setEditing: (Bool) -> Void = { _ in }
    /// The files left the disk.
    var onCleared: (() -> Void)?
    /// Shows a picture or video, opens a file; its path.
    public var onPreview: ((HistoryMessage, String) -> Void)?
    public var onPlay: ((HistoryMessage) -> Void)?
    public var onShow: ((HistoryMessage) -> Void)?
    /// What plays now ("chat:message") and whether it is not paused.
    public var playing: () -> (id: String, isPlaying: Bool)? = { nil }
    /// A picture by the history's name for it.
    public var picture: (String) -> LoomCGImage? = { _ in nil }

    init(account: Account, strings: Strings) {
        self.account = account
        self.strings = strings
    }

    // MARK: Finding the files

    /// The tabs that have something, the Mac's `segments` after the chats.
    var shownTabs: [String] { Self.tabs.map(\.id).filter { !(items[$0] ?? []).isEmpty } }

    func load(_ peer: Int64?) {
        // A page asks each time its source starts, more than once as it opens.
        if peer == self.peer, Date().timeIntervalSince(loadedAt) < 1 { return }
        loadedAt = Date()
        if peer != self.peer { items = [:]; picked = [] }
        self.peer = peer
        turn += 1
        for tab in Self.tabs {
            for filter in tab.filters { page(tab.id, filter, from: "", left: Self.pages, turn) }
        }
    }

    private func page(_ tab: String, _ filter: String, from offset: String, left: Int, _ turn: Int) {
        let kind: [String: Any] = ["@type": "searchMessagesFilter" + filter]
        let request = peer.map { TDObject("searchChatMessages", ["chat_id": $0, "query": "", "from_message_id": Int64(offset) ?? 0, "offset": 0, "limit": 100, "filter": kind]) }
            ?? TDObject("searchMessages", ["query": "", "offset": offset, "limit": 100, "filter": kind, "min_date": 0, "max_date": 0])
        account.client.send(request) { [weak self] result in
            guard let self, turn == self.turn, result.type != "error" else { return }
            self.add(result.objects("messages"), to: tab)
            let next = result.string("next_offset") ?? result.int("next_from_message_id").map { $0 == 0 ? "" : String($0) } ?? ""
            if left > 1, !next.isEmpty { self.page(tab, filter, from: next, left: left - 1, turn) }
        }
    }

    private func add(_ found: [TDObject], to tab: String) {
        var list = items[tab] ?? []
        for raw in found {
            let message = HistoryMessage(raw)
            guard let file = Self.file(message), ProfileLibrary.localPath(file) != nil, !list.contains(where: { $0.message.id == message.id && $0.message.chatId == message.chatId }) else { continue }
            let size = file.object("local")?.int("downloaded_size").flatMap { $0 > 0 ? $0 : nil } ?? file.int("size") ?? 0
            list.append(Item(message: message, size: size))
        }
        guard list.count != items[tab]?.count ?? 0 else { return }
        items[tab] = list.sorted { $0.size == $1.size ? $0.message.id > $1.message.id : $0.size > $1.size }
        publish()
    }

    /// The message's own file: of a photo, its largest size on the disk.
    static func file(_ message: HistoryMessage) -> TDObject? {
        guard message.contentType == "messagePhoto" else { return ProfileLibrary.file(message) }
        return (message.content?.object("photo")?.objects("sizes") ?? []).reversed().lazy.compactMap { $0.object("photo") }.first { ProfileLibrary.localPath($0) != nil }
    }

    func item(_ key: String) -> Item? { items.values.lazy.compactMap { $0.first { $0.key == key } }.first }

    var pickedBytes: Int64 { items.values.joined().filter { picked.contains($0.key) }.reduce(0) { $0 + $1.size } }

    // MARK: Deleting

    /// Deletes the cached files of messages (the messages stay): deleteFile.
    func clear(_ keys: Set<String>) {
        let all = items.values.joined().filter { keys.contains($0.key) }
        guard !all.isEmpty else { return }
        var left = all.count
        for item in all {
            guard let id = Self.file(item.message)?.int("id") else { left -= 1; continue }
            account.client.send(TDObject("deleteFile", ["file_id": id])) { [weak self] _ in
                left -= 1
                if left == 0 { self?.onCleared?() }
            }
        }
        for tab in items.keys { items[tab]?.removeAll { keys.contains($0.key) } }
        picked.subtract(keys)
        publish()
    }

    /// Everything is gone from the disk.
    func forget() { items = [:]; picked = []; publish() }

    // MARK: The list's document

    public func publish() {
        for (tab, emit) in emitters.values { emit(record(tab)) }
        for emit in audioEmitters.values { emit(audio) }
        onChange?()
    }

    public func playbackChanged() { for emit in audioEmitters.values { emit(audio) } }

    private var audio: Value {
        let now = playing()
        return .record(["id": .string(now?.id ?? ""), "playing": .bool(now?.isPlaying ?? false)])
    }

    func record(_ tab: String) -> Value {
        let editing = isEditing(), format = DateFormatter()
        format.locale = Locale(identifier: strings.language)
        format.dateStyle = tab == "media" ? .long : .short
        format.timeStyle = .short
        return .record(["ready": .bool(true), "editing": .bool(editing), "items": .list((items[tab] ?? []).map { item in
            let message = item.message, content = message.content
            var kind = "file", name: String?
            switch message.contentType {
            case "messagePhoto": kind = "photo"
            case "messageVideo": kind = "video"
            case "messageAnimation": kind = tab == "media" ? "gif" : "video"
            case "messageAudio":
                kind = "music"
                name = content?.object("audio")?.string("title").flatMap { $0.isEmpty ? nil : $0 } ?? content?.object("audio")?.string("file_name")
            case "messageVoiceNote": kind = "voice"
            case "messageVideoNote": kind = "videoMessage"
            default: name = content?.object("document")?.string("file_name")
            }
            let isAudio = ["music", "voice", "videoMessage"].contains(kind)
            return .record([
                "id": .string(item.key), "kind": .string(kind), "name": name.flatMap { $0.isEmpty ? nil : .string($0) } ?? .null, "date": .string(format.string(from: Date(timeIntervalSince1970: Double(message.date)))),
                "size": .string(SettingsLibrary.storageSize(item.size)), "art": .string(isAudio ? "" : thumbnail(item) == nil ? ProfileLibrary.tile((name as NSString? ?? "").pathExtension.lowercased()) : "storageMedia:" + item.key), "audio": .bool(isAudio), "instantVideo": .bool(kind == "videoMessage"),
                "playable": .bool(["video", "gif", "videoMessage"].contains(kind)), "spoiler": .bool(false), "picked": .bool(picked.contains(item.key)),
            ])
        })])
    }

    private func thumbnail(_ item: Item) -> String? {
        if item.message.contentType == "messagePhoto" { return ProfileLibrary.localPath(Self.file(item.message)) }
        return ["video", "animation", "document"].lazy.compactMap { ProfileLibrary.localPath(item.message.content?.object($0)?.object("thumbnail")?.object("file")) }.first
    }

    /// "storageMedia:<chat>:<message>": its picture's middle square.
    public func image(_ name: String) -> LoomCGImage? {
        item(String(name.dropFirst("storageMedia:".count))).flatMap(thumbnail).flatMap { picture("media:visual:f:" + $0) }?.middleSquare()
    }

    private func toggle(_ key: String, _ on: Bool) {
        guard item(key) != nil else { return }
        if on { picked.insert(key) } else { picked.remove(key) }
        publish()
    }

    public func install(into libraries: LoomLibraries, tab: String) {
        libraries.implementSource("storageMedia.items") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.emitters[id] = (tab, emit)
            emit(self.record(tab))
            return { [weak self] in self?.emitters[id] = nil }
        }
        libraries.implementSource("media.audio") { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.audioEmitters[id] = emit
            emit(self.audio)
            return { [weak self] in self?.audioEmitters[id] = nil }
        }
        func action(_ name: String, _ body: @escaping (StorageMedia, [Value], LoomCall) -> Void) {
            libraries.implementAction(name) { [weak self] args, call in
                if let self { body(self, args, call) }
                call.reply()
            }
        }
        func play(_ media: StorageMedia, _ args: [Value]) { if let item = media.item(args.first?.text ?? "") { media.onPlay?(item.message) } }
        action("media.playOrPause") { media, args, _ in play(media, args) }
        action("storageMedia.startAudio") { media, args, _ in play(media, args) }
        action("storageMedia.select") { media, args, _ in
            guard args.count > 1 else { return }
            if args[1].text == "select" { media.setEditing(true); media.toggle(args[0].text, true) } else { media.toggle(args[0].text, !media.picked.contains(args[0].text)) }
        }
        action("storageMedia.dragSelection") { media, args, call in
            // The tile under the pointer takes the first one's mark.
            guard args.count == 3, let columns = args[0].asInt, columns > 0, let tile = args[1].asDouble, tile > 0, let view = call.origin as? LoomView, let grid = view.element(id: "grid"), let window = view.window else { return }
            let frame = view.rect(of: grid), point = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let column = Int((point.x - frame.minX) / tile), row = Int((point.y - frame.minY) / (tile + 1)), index = row * columns + column
            guard frame.contains(point), column < columns, let list = media.items[tab], list.indices.contains(index) else { return }
            if media.picked.contains(list[index].key) != args[2].isTruthy { media.toggle(list[index].key, args[2].isTruthy) }
        }
        action("storageMedia.preview") { media, args, _ in
            if let item = media.item(args.first?.text ?? ""), let path = ProfileLibrary.localPath(Self.file(item.message)) { media.onPreview?(item.message, path) }
        }
        action("storageMedia.showInChat") { media, args, _ in if let item = media.item(args.first?.text ?? "") { media.onShow?(item.message) } }
        action("storageMedia.clear") { media, args, call in
            guard let item = media.item(args.first?.text ?? "") else { return }
            media.clear([item.key])
            if item.size > 0 { call.send("cleared", [.string(SettingsLibrary.storageSize(item.size))]) }
        }
    }
}

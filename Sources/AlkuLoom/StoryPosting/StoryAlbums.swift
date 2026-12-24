import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// The albums over a page of stories: the Mac's stories.media.albums.loom in the grid's "storyMedia:albums" place, its
/// name prompt (stories.media.albumname.loom) and the choice of an album's stories (stories.select.loom).
extension StoryListPage {
    struct Album: Equatable { var id: Int, title: String }

    /// The Mac's `stories_albums_limit`.
    static let albumLimit = 16

    private func option(_ name: String, _ otherwise: Int) -> Int { account.store.options[name].flatMap { TDObject(["v": $0]).int("v") }.map { Int($0) } ?? otherwise }

    /// The chips: every story, the albums, and for who may, a new one.
    func albumsRecord() -> Value {
        func chip(_ id: Int, _ kind: String, _ title: String = "") -> Value {
            .record(["id": .int(id), "kind": .string(kind), "title": .string(title), "selected": .bool(kind != "add" && id == album)])
        }
        return .record([
            "collections": .list([chip(-1, "all")] + albums.map { chip($0.id, "album", $0.title) } + (canManage && albums.count < Self.albumLimit ? [chip(-2, "add")] : [])),
            "access": .bool(canManage), "hasAddress": .bool(username != nil), "ink": .null, "selectionFill": .null,
        ])
    }

    var username: String? {
        guard let type = account.store.chats[chatId]?.raw.object("type") else { return ProfileLibrary.username(account.store.users[chatId]?.raw) }
        return ProfileLibrary.username(type.int("supergroup_id").flatMap { account.store.supergroups[$0] } ?? account.store.users[type.int("user_id") ?? 0]?.raw)
    }

    func makeAlbumsView() -> LoomView? {
        modals.part("stories.media.albums", libraries: ["storyMedia"]) { libraries in
            libraries.implementSource("storyMedia.albums") { [weak self] _, _, emit in
                self?.emitAlbums = emit
                if let self { emit(self.albumsRecord()) }
                return {}
            }
            installActions(into: libraries)
            // The document asks before it deletes: the token goes back with its yes.
            libraries.implementAction("storyMedia.prepareDelete") { args, call in
                if args.count > 1 { call.send(args[0].text, [args[1], .string("delete")]) }
                call.reply()
            }
        }
    }

    func loadAlbums(then done: (() -> Void)? = nil) {
        account.client.send(TDObject("getChatStoryAlbums", ["chat_id": chatId])) { [weak self] result in
            guard let self, result.type == "storyAlbums" else { return }
            self.albums = result.objects("albums").map { Album(id: Int($0.int("id") ?? 0), title: $0.string("name") ?? "") }
            if self.album != -1, !self.albums.contains(where: { $0.id == self.album }) { self.select(album: -1) } else { self.publish() }
            done?()
            LoomTransaction.flush()
        }
    }

    /// Shows an album from outside (its link, a shot).
    public func choose(album id: Int) { loadAlbums { [weak self] in self?.select(album: id) } }

    func select(album id: Int) {
        guard id == -1 || albums.contains(where: { $0.id == id }) else { return }
        album = id
        reloadStories()
    }

    // MARK: Changing them

    /// Runs a change; a refusal says so.
    @discardableResult
    @MainActor func send(_ request: TDObject) async -> TDObject? {
        guard canManage else { return nil }
        let answer = await poster.answer(request)
        if answer == nil { modals.toast(strings("UnknownError")) }
        return answer
    }

    private func askName(_ old: String?, _ done: @escaping (String) -> Void) {
        modals.open("stories.media.albumname", title: strings(old == nil ? "StoryMedia.Album.New.Title" : "StoryMedia.Album.Update.Title"),
                    state: ["renaming": .bool(old != nil), "name": .string(old ?? "")], width: 280, meta: ["height": .num(0)], implement: { libraries in
            libraries.implementAction("ui.shake") { _, call in call.reply() }
        }) { value in
            guard let name = value?.asString?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return }
            done(name)
        }
    }

    /// Asks for a name; the album starts with `story`, if there is one.
    func newAlbum(with story: Int? = nil) {
        askName(nil) { [self] name in
            Task { @MainActor in
                guard let made = await send(TDObject("createStoryAlbum", ["story_poster_chat_id": chatId, "name": name, "story_ids": story.map { [$0] } ?? []])), let id = made.int("id") else { return }
                if let story { mark([story], album: Int(id), true) }
                loadAlbums { [weak self] in self?.select(album: Int(id)) }
            }
        }
    }

    func rename(album id: Int) {
        guard let old = albums.first(where: { $0.id == id }) else { return }
        askName(old.title) { [self] name in
            guard name != old.title else { return }
            Task { @MainActor in
                guard await send(TDObject("setStoryAlbumName", ["chat_id": chatId, "story_album_id": id, "name": name])) != nil else { return }
                if let at = albums.firstIndex(where: { $0.id == id }) { albums[at].title = name }
                publish()
                modals.toast(strings("StoryMedia.Album.Update.Success"))
                LoomTransaction.flush()
            }
        }
    }

    /// The document asked already.
    func delete(album id: Int) {
        Task { @MainActor [self] in
            guard await send(TDObject("deleteStoryAlbum", ["chat_id": chatId, "story_album_id": id])) != nil else { return }
            albums.removeAll { $0.id == id }
            if album == id { select(album: -1) } else { publish() }
            LoomTransaction.flush()
        }
    }

    func moveAlbum(_ from: Int, to: Int) {
        guard let source = albums.firstIndex(where: { $0.id == from }), let target = albums.firstIndex(where: { $0.id == to }), source != target else { publish(); return }
        let before = albums
        albums.insert(albums.remove(at: source), at: target)
        Task { @MainActor [self] in
            if await send(TDObject("reorderStoryAlbums", ["chat_id": chatId, "story_album_ids": albums.map(\.id)])) == nil { albums = before }
            publish()
            LoomTransaction.flush()
        }
    }

    func share(album id: Int) {
        if let username { onShareLink("https://t.me/\(username)/a/\(id)") }
    }

    /// Notes on the stories here what the server was told about them.
    func mark(_ ids: [Int], album: Int, _ on: Bool) {
        for at in stories.indices where ids.contains(Int(stories[at].int("id") ?? 0)) {
            stories[at]["album_ids"] = stories[at].ints("album_ids").filter { $0 != Int64(album) } + (on ? [Int64(album)] : [])
        }
    }

    // MARK: Which stories are in it

    func chooseStories(for id: Int) {
        guard canManage, albums.contains(where: { $0.id == id }) else { return }
        let picker = StoryAlbumPicker(account: account, modals: modals, tiles: tiles, chatId: chatId, album: id, limit: option("story_album_size_max", 1000))
        picker.onDone = { [weak self] added, removed in
            Task { @MainActor in
                guard let self else { return }
                for (name, ids) in [("addStoryAlbumStories", added), ("removeStoryAlbumStories", removed)] where !ids.isEmpty {
                    guard await self.send(TDObject(name, ["chat_id": self.chatId, "story_album_id": id, "story_ids": ids])) != nil else { return }
                    self.mark(ids, album: id, name.hasPrefix("add"))
                }
                if self.album == id { self.reloadStories() } else { self.publish() }
                LoomTransaction.flush()
            }
        }
        picker.open()
        self.picker = picker
    }
}

/// stories.select.loom: the chat's stories with a check on those in the album. Nothing changes until its button hands
/// over what was added and what was taken out.
final class StoryAlbumPicker {
    private let account: Account, modals: ModalHost, tiles: StoryTiles
    private let chatId: Int64, album: Int, limit: Int
    private(set) var stories: [TDObject] = []
    private var members: Set<Int> = [], wanted: [Int: Bool] = [:]
    private var loading = false, ended = false, albumLoaded = false, failed = false
    private var emit: ((Value) -> Void)?
    private(set) weak var modal: Modal?
    var onDone: (_ added: [Int], _ removed: [Int]) -> Void = { _, _ in }

    init(account: Account, modals: ModalHost, tiles: StoryTiles, chatId: Int64, album: Int, limit: Int) {
        self.account = account
        self.modals = modals
        self.tiles = tiles
        self.chatId = chatId
        self.album = album
        self.limit = limit
    }

    func open() {
        tiles.onChange[ObjectIdentifier(self)] = { [weak self] in self?.publish() }
        modal = modals.open("stories.select", libraries: ["storySelect"], implement: { [self] in install(into: $0) }) { [self] _ in
            emit = nil
            tiles.onChange.removeValue(forKey: ObjectIdentifier(self))
        }
        load()
    }

    private func load() {
        failed = false
        loadMore()
        loadAlbum(from: 0)
    }

    /// The whole album: a check stands for a story of it.
    private func loadAlbum(from offset: Int) {
        account.client.send(TDObject("getStoryAlbumStories", ["chat_id": chatId, "story_album_id": album, "offset": offset, "limit": 100])) { [weak self] result in
            guard let self else { return }
            guard result.type == "stories" else { self.failed = true; self.publish(); return }
            let ids = result.objects("stories").compactMap { $0.int("id").map { Int($0) } }
            self.members.formUnion(ids)
            if !ids.isEmpty, self.members.count < Int(result.int("total_count") ?? 0) { self.loadAlbum(from: offset + ids.count) } else { self.albumLoaded = true; self.publish() }
        }
    }

    private func loadMore() {
        guard !loading, !ended else { return }
        loading = true
        let from = stories.last?.int("id") ?? 0
        account.client.send(TDObject("getChatPostedToChatPageStories", ["chat_id": chatId, "from_story_id": from, "limit": 50])) { [weak self] result in
            guard let self else { return }
            self.loading = false
            guard result.type == "stories" else { self.failed = true; self.publish(); return }
            let known = Set(self.stories.map { $0.int("id") }), new = result.objects("stories").filter { !known.contains($0.int("id")) }
            for story in new { self.account.stories.insert(story) }
            self.stories += new
            self.ended = new.isEmpty
            self.publish()
        }
    }

    /// The album as it would be.
    var chosen: Set<Int> {
        var all = members
        for (id, on) in wanted { if on { all.insert(id) } else { all.remove(id) } }
        return all
    }

    func toggle(_ id: Int) -> Bool {
        let on = !(wanted[id] ?? members.contains(id))
        if on, chosen.count >= limit { return false }
        wanted[id] = on == members.contains(id) ? nil : on
        publish()
        return true
    }

    func submit() -> String {
        guard albumLoaded else { return "wait" }
        guard chosen.count <= limit else { return "limit" }
        let order = stories.compactMap { $0.int("id").map { Int($0) } }
        onDone(order.filter { wanted[$0] == true }, wanted.filter { !$0.value }.keys.sorted(by: >))
        return "done"
    }

    func record() -> Value {
        func page(_ loading: Bool, more: Bool) -> Value { .record(["peerId": .int(Int(chatId)), "isCached": .bool(false), "isLoading": .bool(loading), "hasMore": .bool(more)]) }
        if failed { return .record(["folderId": .int(0), "peerId": .int(Int(chatId)), "list": page(false, more: false), "album": page(false, more: false), "items": .list([])]) }
        let ready = albumLoaded && (!stories.isEmpty || ended)
        let date = DateFormatter()
        date.locale = TimeFormat.locale
        date.dateStyle = .medium
        date.timeStyle = .short
        return .record([
            "folderId": .int(album), "peerId": .int(Int(chatId)), "list": ready ? page(loading, more: !ended) : .null, "album": ready ? page(false, more: false) : .null, "backingScale": .num(2),
            "items": .list(ready ? stories.filter { $0["can_be_added_to_album"] == nil || $0.bool("can_be_added_to_album") || members.contains(Int($0.int("id") ?? 0)) }.compactMap { raw in
                guard let story = StoryItem(raw) else { return nil }
                let tile = tiles.name(raw)
                var seconds = Value.null
                if case let .video(_, _, _, duration, _) = story.media { seconds = .double(duration) }
                return .record([
                    "id": .string(tile.isEmpty ? "\(chatId):\(story.id):0" : String(tile.dropFirst("storyTile:".count))), "hasThumbnail": .bool(!tile.isEmpty), "duration": seconds, "streamable": .bool(false), "live": .bool(false),
                    "date": .string(date.string(from: Date(timeIntervalSince1970: TimeInterval(story.date)))), "views": .string(Numbers.short(Int(story.views))), "spokenDuration": .null, "seenCount": .int(story.views),
                    "albumMember": .bool(members.contains(story.id)), "membershipOverride": wanted[story.id].map { .bool($0) } ?? .null,
                ])
            } : []),
        ])
    }

    private func publish() {
        emit?(record())
        modal?.view.updateNow()
        LoomTransaction.flush()
    }

    private func install(into libraries: LoomLibraries) {
        libraries.implementSource("storySelect.state") { [weak self] _, _, emit in
            self?.emit = emit
            if let self { emit(self.record()) }
            return {}
        }
        libraries.implementAction("storySelect.toggle") { [weak self] args, call in
            // "<chat>:<story>:<0|1>", as StoryTiles names its pictures.
            let parts = args.count > 1 ? args[1].text.split(separator: ":") : []
            if parts.count == 3, let id = Int(parts[1]), self?.toggle(id) == false { call.send(args[0].text, []) }
            call.reply()
        }
        libraries.implementAction("storySelect.submit") { [weak self] args, call in
            if let self, let event = args.first?.text { call.send(event, [.string(self.submit())]) }
            call.reply()
        }
        libraries.implementAction("storySelect.retry") { [weak self] _, call in self?.load(); call.reply() }
        libraries.implementAction("storySelect.loadMore") { [weak self] _, call in self?.loadMore(); call.reply() }
    }
}

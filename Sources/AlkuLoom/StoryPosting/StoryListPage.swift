import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// My Stories and the archive: the Mac's stories.media.grid.loom run as it is, in a modal, over the grid half of its
/// `storyMedia` library (StoryMediaGridLoomLibrary). A story's menu puts it on the profile or takes it off, pins it,
/// adds it to an album and deletes it; "Select" does the first and the last for several. A channel's page is the same,
/// with the changes for who may edit its stories. The albums are in StoryAlbums.swift.
public final class StoryListPage {
    let account: Account, strings: Strings, modals: ModalHost, poster: StoryPoster, tiles: StoryTiles
    public let chatId: Int64
    public private(set) var isArchive: Bool
    public private(set) weak var modal: Modal?
    public internal(set) var stories: [TDObject] = []
    public private(set) var pinned: [Int] = []
    var albums: [Album] = []
    /// The album shown; -1: every story.
    var album = -1
    weak var picker: StoryAlbumPicker?
    var emitAlbums: ((Value) -> Void)?
    private var albumsControl: EmbeddedView?
    private var selected: Set<Int>?
    private var total = 0, loading = false, ended = false, generation = 0
    private var width: CGFloat = 640
    private var emit: ((Value) -> Void)?

    /// Opens one of the page's stories in the viewer.
    public var onOpen: (_ ids: [Int], _ story: Int) -> Void = { _, _ in }

    /// Shares an album's link.
    public var onShareLink: (String) -> Void = { _ in }

    /// `chat`: nil for your own.
    public init(account: Account, strings: Strings, modals: ModalHost, poster: StoryPoster, tiles: StoryTiles, chat: Int64? = nil, archive: Bool) {
        self.account = account
        self.strings = strings
        self.modals = modals
        self.poster = poster
        self.tiles = tiles
        chatId = chat ?? account.store.myId ?? 0
        isArchive = archive
    }

    /// Yours, or a channel's or group's whose stories you may edit.
    public static func canManage(_ chat: Int64, _ store: Store) -> Bool { chat == store.myId || ChatRights(chat, store)?.has("editStories") == true }
    var canManage: Bool { Self.canManage(chatId, account.store) }
    private var isMine: Bool { chatId == account.store.myId }

    @discardableResult
    public func open() -> Modal? {
        tiles.onChange[ObjectIdentifier(self)] = { [weak self] in self?.publish() }
        let modal = modals.open("stories.media.grid", title: title, width: width, meta: ["size": .string("fixed"), "height": .num(620), "modalBackground": .string("background")],
                                libraries: ["storyMedia"], implement: install) { [self] _ in
            emit = nil
            emitAlbums = nil
            tiles.onChange.removeValue(forKey: ObjectIdentifier(self))
        }
        self.modal = modal
        modal?.button = ""
        albumsControl = makeAlbumsView().map(EmbeddedView.init)
        modal?.view.media = { [weak self] element, _ in element.style.image == "storyMedia:albums" ? self?.albumsControl : nil }
        modal?.onFrame = { [weak self] in self?.width = $0.width; self?.publish() }
        modal?.onPrimary = { [weak self] in
            guard let self else { return false }
            guard let selected = self.selected else {
                guard self.offersAdding else { return false }
                self.chooseStories(for: self.album)
                return true
            }
            self.perform(selected.sorted(by: >), self.isArchive ? "post" : "archive")
            return true
        }
        reload()
        return modal
    }

    private var title: String {
        if isArchive { return strings("StoryMedia.Title.Archive") }
        return isMine ? strings("StoryMedia.Title.MyStories") : account.store.chats[chatId]?.title ?? ""
    }
    /// An album with stories has "Add Stories" under it, as the Mac's panel.
    private var offersAdding: Bool { canManage && album != -1 && selected == nil && !stories.isEmpty }

    // MARK: Loading (reads)

    public func reload() {
        reloadStories()
        loadAlbums()
    }

    func reloadStories() {
        generation += 1
        stories = []
        ended = false
        loading = false
        selected = nil
        loadMore()
    }

    private func loadMore() {
        guard !loading, !ended else { return }
        loading = true
        publish()
        let mine = generation, from = stories.last?.int("id") ?? 0
        let request = album != -1 && !isArchive ? TDObject("getStoryAlbumStories", ["chat_id": chatId, "story_album_id": album, "offset": stories.count, "limit": 50])
            : TDObject(isArchive ? "getChatArchivedStories" : "getChatPostedToChatPageStories", ["chat_id": chatId, "from_story_id": from, "limit": 50])
        account.client.send(request) { [weak self] result in
            guard let self, self.generation == mine else { return }
            self.loading = false
            let new = result.objects("stories")
            for story in new { self.account.stories.insert(story) }
            let known = Set(self.stories.map { $0.int("id") })
            let added = new.filter { !known.contains($0.int("id")) }
            if from == 0, request.type != "getStoryAlbumStories" { self.pinned = result.ints("pinned_story_ids").map { Int($0) } }
            self.stories += added
            self.ended = added.isEmpty
            self.publish()
            LoomTransaction.flush()
        }
    }

    /// TDLib's updates about stories while the page is open.
    public func apply(_ update: TDObject) {
        guard modal != nil else { return }
        switch update.type {
        case "updateStory":
            guard let story = update.object("story"), story.int("poster_chat_id") == chatId, let at = stories.firstIndex(where: { $0.int("id") == story.int("id") }) else { return }
            // On the profile page, one taken off it leaves.
            if !isArchive, !story.bool("is_posted_to_chat_page") { stories.remove(at: at) } else { stories[at] = story }
        case "updateStoryDeleted":
            guard update.int("story_poster_chat_id") == chatId else { return }
            stories.removeAll { $0.int("id") == update.int("story_id") }
        case "updateStoryPostSucceeded":
            guard let story = update.object("story"), story.int("poster_chat_id") == chatId, album == -1, isArchive || story.bool("is_posted_to_chat_page") else { return }
            stories.insert(story, at: 0)
        default: return
        }
        if let left = selected { selected = left.intersection(ids); if selected?.isEmpty == true { selected = nil } }
        publish()
    }

    private var ids: [Int] { shown.compactMap { $0.int("id").map { Int($0) } } }
    /// The pinned ones first, in their order.
    private var shown: [TDObject] {
        guard !isArchive, album == -1, !pinned.isEmpty else { return stories }
        return pinned.compactMap { id in stories.first { $0.int("id") == Int64(id) } } + stories.filter { !pinned.contains(Int($0.int("id") ?? 0)) }
    }

    // MARK: Its record (StoryMediaGrid)

    static func layout(_ width: Double) -> (columns: Int, tile: Double, height: Double, block: Double, left: Double) {
        let block = min(600, width - 40)
        var count = 6, per = 0.0
        while true {
            per = (block - Double(count * 2)) / Double(count)
            if count == 1 || per >= 100 { break }
            count -= 1
        }
        return (count, per.rounded(.up) + 2, (per * 1.36).rounded(.up) + 2, block, ((width - block) / 2).rounded(.down))
    }

    private static let privacy: [StoryItem.Privacy: String] = [.everyone: "", .closeFriends: "icon.storySearchCloseFriends", .contacts: "icon.storySearchContacts", .selectedContacts: "icon.storySearchSelectedContacts"]

    func record() -> Value {
        let layout = Self.layout(Double(width)), all = shown
        var rows: [Value] = []
        let count = (all.count + layout.columns - 1) / layout.columns
        for row in 0..<count {
            let chunk = all[row * layout.columns ..< min(all.count, (row + 1) * layout.columns)]
            let first = row == 0, last = row == count - 1
            rows.append(.record([
                "id": .string("row.\(chunk.first?.int("id") ?? 0)"), "width": .double(layout.block), "height": .double(layout.height + 1),
                "tl": .double(first ? 20 : 0), "tr": .double(first ? 20 : 0), "bl": .double(last ? 20 : 0), "br": .double(last ? 20 : 0),
                "items": .list(chunk.compactMap { StoryItem($0) }.map(tile)),
            ]))
        }
        let empty = !all.isEmpty || loading || !canManage ? "" : isArchive ? "archive" : album == -1 ? "own" : "album"
        return .record([
            "standalone": .bool(true), "transparent": .bool(false), "albums": .bool(!isArchive && (!albums.isEmpty || canManage && !(stories.isEmpty && album == -1))), "showArchiveHeader": .bool(isArchive && !all.isEmpty), "top": .double(isArchive && !all.isEmpty ? 0 : 20),
            "bottom": .double(isArchive ? 40 : 20), "empty": .string(empty), "selecting": .bool(selected != nil),
            "selected": .record(LoomRecord(Dictionary(uniqueKeysWithValues: (selected ?? []).map { (String($0), Value.bool(true)) }))), "selectedImage": .null,
            "block": .double(layout.block), "left": .double(layout.left), "tileWidth": .double(layout.tile), "tileHeight": .double(layout.height), "columns": .int(layout.columns),
            "loading": .bool(loading), "radius": .double(20), "ink": .string("text"), "gray": .string("secondary"), "accent": .string("accent"), "fill": .string("card"),
            "accentText": .string("accentText"), "rows": .list(rows),
        ])
    }

    private func tile(_ story: StoryItem) -> Value {
        var duration = ""
        if case let .video(_, _, _, seconds, _) = story.media { duration = ProfileModel.duration(Int(seconds)) }
        let privacy = selected != nil ? Value.null : .string(!isArchive && pinned.contains(story.id) ? "icon.storyMediaPinned" : Self.privacy[story.privacy] ?? "")
        let date = DateFormatter()
        date.locale = TimeFormat.locale
        date.dateStyle = .medium
        date.timeStyle = .short
        return .record([
            "id": .string(String(story.id)), "art": .string(account.stories.story(chatId, story.id).map(tiles.name) ?? ""), "duration": .string(duration), "streamable": .bool(false), "live": .bool(false),
            "views": .string(story.views > 0 ? Numbers.short(Int(story.views)) : ""), "privacy": privacy, "tl": .double(0), "tr": .double(0), "bl": .double(0), "br": .double(0),
            "date": .string(date.string(from: Date(timeIntervalSince1970: TimeInterval(story.date)))), "spokenDuration": duration.isEmpty ? .null : .string(duration), "seenCount": .int(story.views),
        ])
    }

    func publish() {
        emit?(record())
        emitAlbums?(albumsRecord())
        guard let modal else { return }
        let button = selected.map { strings(isArchive ? "StoryMedia.Unarchive" : "StoryMedia.Archive") + " (\($0.count))" } ?? (offersAdding ? strings("StoryMedia.Album.Button.AddStories") : "")
        if modal.button != button { modal.button = button }
        if modal.title != title { modal.title = title }
        modal.view.updateNow()
    }

    // MARK: Actions

    private var actions: [String: ([Value]) -> Void] = [:]
    /// Runs one of the library's actions, as the document does.
    func perform(_ name: String, _ args: [Value] = []) { actions[name]?(args) }

    private func install(into libraries: LoomLibraries) {
        installActions(into: libraries)
        libraries.implementSource("storyMedia.grid") { [weak self] _, _, emit in
            self?.emit = emit
            if let self { emit(self.record()) }
            return {}
        }
    }

    /// The actions of both documents, the grid and the albums.
    func installActions(into libraries: LoomLibraries) {
        func action(_ name: String, _ body: @escaping (StoryListPage, [Value]) -> Void) {
            actions[name] = { [weak self] args in if let self { body(self, args) } }
            libraries.implementAction("storyMedia." + name) { [weak self] args, call in
                self?.perform(name, args)
                call.reply()
            }
        }
        func id(_ args: [Value]) -> Int? { args.first.flatMap { Int($0.text) } }
        action("loadMore") { page, _ in page.loadMore() }
        action("openStory") { page, args in if let id = id(args) { page.onOpen(page.ids, id) } }
        action("toggleStory") { page, args in if let id = id(args) { page.toggle(id) } }
        action("openArchive") { page, _ in
            page.isArchive = true
            page.album = -1
            page.reload()
        }
        action("addStories") { page, _ in page.chooseStories(for: page.album) }
        action("selectAlbum") { page, args in if let id = id(args) { page.select(album: id) } }
        action("newAlbum") { page, _ in page.newAlbum() }
        action("addToAlbum") { page, args in if let id = id(args) { page.chooseStories(for: id) } }
        action("shareAlbum") { page, args in if let id = id(args) { page.share(album: id) } }
        action("renameAlbum") { page, args in if let id = id(args) { page.rename(album: id) } }
        action("deleteAlbum") { page, args in if let id = id(args) { page.delete(album: id) } }
        action("reorderAlbums") { page, args in if args.count > 1, let from = id(args), let to = Int(args[1].text) { page.moveAlbum(from, to: to) } }
        action("storyMenu") { page, args in
            guard page.canManage, let id = id(args), let story = page.stories.first(where: { $0.int("id") == Int64(id) }).flatMap(StoryItem.init) else { return }
            page.modal?.view.handle("storyMenu", [.record([
                "id": .string(String(id)), "inProfile": .bool(story.onPage), "pinned": .bool(page.pinned.contains(id)), "newAlbum": .bool(page.albums.count < StoryListPage.albumLimit),
                "albums": .list(page.albums.map { .record(["id": .int($0.id), "title": .string($0.title), "contains": .bool(story.albums.contains($0.id)), "image": .null]) }),
            ])])
        }
        action("storyAction") { page, args in
            guard args.count > 1, let id = Int(args[1].text), let story = page.stories.first(where: { $0.int("id") == Int64(id) }).flatMap(StoryItem.init) else { return }
            // On a selected tile the action is for all the selected ones.
            let ids = page.selected.map { $0.contains(id) ? $0.sorted(by: >) : [id] } ?? [id]
            switch args[0].text {
            case "archive": page.perform(ids, story.onPage ? "archive" : "post")
            case "pin": page.pin(id)
            case "select": page.toggle(id)
            case "delete": page.perform(ids, "delete")
            case "new": page.newAlbum(with: id)
            case "album": if args.count > 2, let album = Int(args[2].text) { page.album(id, album, add: !story.albums.contains(album)) }
            default: break
            }
        }
    }

    private func toggle(_ id: Int) {
        var next = selected ?? []
        if next.remove(id) == nil { next.insert(id) }
        selected = next.isEmpty ? nil : next
        publish()
    }

    private func perform(_ ids: [Int], _ what: String) {
        Task { @MainActor [self] in
            if what == "delete" {
                let text = ids.count == 1 ? strings("Story.Confirm.Delete") : strings.plural("StoryMedia.DeleteConfirm", ids.count)
                guard await modals.confirm(text: text, ok: strings("Modal.Delete"), destructive: true) else { return }
            }
            var done = 0
            for id in ids {
                let request = what == "delete" ? TDObject("deleteStory", ["story_poster_chat_id": chatId, "story_id": id])
                    : TDObject("toggleStoryIsPostedToChatPage", ["story_poster_chat_id": chatId, "story_id": id, "is_posted_to_chat_page": what == "post"])
                if await poster.change(request) { done += 1 }
            }
            selected = nil
            publish()
            if done < ids.count { modals.toast(strings("UnknownError")) }
            else if what != "delete" { modals.toast(strings(what == "post" ? "Story.Tooltip.SavedToProfile" : "Story.Tooltip.RemovedFromProfile")) }
            LoomTransaction.flush()
        }
    }

    private func pin(_ id: Int) {
        let limit = account.store.options["pinned_story_count_max"].flatMap { TDObject(["v": $0]).int("v") }.map { Int($0) } ?? 3
        let on = !pinned.contains(id)
        if on, pinned.count >= limit { modals.toast(strings.plural("StoryMedia.Tooltip.Limit", limit)); return }
        let next = on ? [id] + pinned : pinned.filter { $0 != id }
        Task { @MainActor [self] in
            // Only a story on the profile can be pinned.
            if on, isArchive, stories.first(where: { $0.int("id") == Int64(id) })?.bool("is_posted_to_chat_page") != true {
                guard await poster.change(TDObject("toggleStoryIsPostedToChatPage", ["story_poster_chat_id": chatId, "story_id": id, "is_posted_to_chat_page": true])) else { modals.toast(strings("UnknownError")); return }
            }
            guard await poster.change(TDObject("setChatPinnedStories", ["chat_id": chatId, "story_ids": next])) else { modals.toast(strings("UnknownError")); return }
            pinned = next
            publish()
            modals.toast(strings.plural(on ? "StoryMedia.Tooltip.Pinned" : "StoryMedia.Tooltip.Unpinned", 1))
            LoomTransaction.flush()
        }
    }

    private func album(_ id: Int, _ album: Int, add: Bool) {
        Task { @MainActor [self] in
            guard await send(TDObject(add ? "addStoryAlbumStories" : "removeStoryAlbumStories", ["chat_id": chatId, "story_album_id": album, "story_ids": [id]])) != nil else { return }
            mark([id], album: album, add)
            if !add, self.album == album { stories.removeAll { $0.int("id") == Int64(id) }; publish() }
            let name = albums.first { $0.id == album }?.title ?? ""
            modals.toast(strings(add ? "StoryMedia.Album.Alert.Added" : "StoryMedia.Album.Alert.Removed").replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "%@", with: name))
            LoomTransaction.flush()
        }
    }
}

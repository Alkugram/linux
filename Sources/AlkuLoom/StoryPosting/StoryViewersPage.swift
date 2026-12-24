import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Who saw a story of yours: the Mac's stories.viewers.loom run as it is, over its `storyViewers` library
/// (StoryViewersLoomLibrary): getStoryInteractions, for a channel getChatStoryInteractions. Both are reads.
public final class StoryViewersPage {
    private let account: Account, avatars: Avatars, strings: Strings, modals: ModalHost, poster: StoryPoster, tiles: StoryTiles
    private let story: StoryItem
    public private(set) weak var modal: Modal?

    private struct Row {
        var id: String, kind: String, peer: Int64, isUser: Bool, date: Int
        var reaction: String?, custom = false
        var block: String?
        var preview: TDObject?
    }
    private var rows: [Row] = []
    private var total = 0, loaded = 0, next = "", loading = false, hasPage = false, generation = 0
    private var query = (mode: "", sort: "", text: "")
    private var emit: ((Value) -> Void)?
    private var emojis: [String: String] = [:]

    public var onOpenPeer: (Int64) -> Void = { _ in }
    /// Opens a viewer's own stories, or their repost.
    public var onOpenStory: (_ chat: Int64, _ story: Int?) -> Void = { _, _ in }
    public var onPremium: () -> Void = {}
    public var date: (Int) -> String = { String($0) }

    public init(account: Account, avatars: Avatars, strings: Strings, modals: ModalHost, poster: StoryPoster, tiles: StoryTiles, story: StoryItem) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
        self.modals = modals
        self.poster = poster
        self.tiles = tiles
        self.story = story
    }

    private var isMine: Bool { story.chatId == account.store.myId }
    private var isPremium: Bool { account.store.users[account.store.myId ?? 0]?.isPremium == true }

    /// The layer of a custom emoji given as a reaction.
    public var customEmoji: (Int64) -> LoomHostedLayer? = { _ in nil }

    @discardableResult
    public func open(closed: @escaping () -> Void = {}) -> Modal? {
        tiles.onChange[ObjectIdentifier(self)] = { [weak self] in self?.publish() }
        let modal = modals.open("stories.viewers", libraries: ["storyViewers"], implement: install) { [self] value in
            emit = nil
            tiles.onChange.removeValue(forKey: ObjectIdentifier(self))
            closed()
            if let peer = value.flatMap({ Int64($0.text) }) { onOpenPeer(peer) }
        }
        self.modal = modal
        if let view = modal?.view {
            let own = view.hostedLayers
            view.hostedLayers = { [weak self] element in self?.layer(element) ?? StoryRings.hostedLayer(element) ?? own?(element) }
        }
        return modal
    }

    /// `storyViewers:reaction:<row>:<emoji>`.
    private func layer(_ element: Element) -> LoomHostedLayer? {
        let name = element.style.image
        guard name.hasPrefix("storyViewers:reaction:"), let emoji = name.split(separator: ":", maxSplits: 3).last.map(String.init) else { return nil }
        if let id = Int64(emoji) { return customEmoji(id) }
        return StoryTextHostedLayer { .init(text: StoryViewer.emoji(emoji), size: 0, y: 0.5) }
    }

    // MARK: Loading (reads)

    private func request(_ offset: String) -> TDObject {
        let sort = query.sort.isEmpty ? (isMine ? "reactions" : "reposts") : query.sort
        if isMine {
            return TDObject("getStoryInteractions", ["story_id": story.id, "query": query.text, "only_contacts": query.mode == "contacts", "prefer_forwards": sort == "reposts",
                                                     "prefer_with_reaction": sort == "reactions", "offset": offset, "limit": 50])
        }
        return TDObject("getChatStoryInteractions", ["story_poster_chat_id": story.chatId, "story_id": story.id, "prefer_forwards": sort == "reposts", "offset": offset, "limit": 50])
    }

    private func load() {
        guard !loading, !hasPage || !next.isEmpty else { return }
        loading = true
        let mine = generation
        account.client.send(request(next)) { [weak self] result in
            guard let self, self.generation == mine else { return }
            self.loading = false
            self.hasPage = true
            let list = result.objects("interactions")
            self.loaded += list.count
            self.total = max(Int(result.int("total_count") ?? 0), self.loaded)
            self.next = result.string("next_offset") ?? ""
            // The server may count more than it lists.
            if self.next.isEmpty { self.total = self.loaded }
            let known = Set(self.rows.map(\.id))
            self.rows += list.compactMap(self.row).filter { !known.contains($0.id) }
            self.publish()
            LoomTransaction.flush()
        }
    }

    private func row(_ item: TDObject) -> Row? {
        guard let actor = item.object("actor_id"), let peer = actor.int("user_id") ?? actor.int("chat_id"), let type = item.object("type") else { return nil }
        var row = Row(id: "", kind: "view", peer: peer, isUser: actor.int("user_id") != nil, date: Int(item.int("interaction_date") ?? 0), block: item.object("block_list")?.type)
        switch type.type {
        case "storyInteractionTypeForward":
            row.kind = "forward"
            row.id = "forward-\(peer)-\(type.object("message")?.int("id") ?? 0)"
        case "storyInteractionTypeRepost":
            row.kind = "repost"
            row.preview = type.object("story")
            if let story = row.preview { account.stories.insert(story) }
            row.id = "repost-\(peer)-\(row.preview?.int("id") ?? 0)"
        default:
            row.id = "view-\(peer)"
            let reaction = type.object("chosen_reaction_type")
            row.reaction = reaction?.string("emoji") ?? (reaction?.type == "reactionTypePaid" ? "⭐" : nil)
            // A custom emoji goes by its id.
            if row.reaction == nil, let id = reaction?.int("custom_emoji_id") { row.reaction = String(id); row.custom = true }
        }
        return row
    }

    // MARK: Its records

    private func storyRecord() -> Value {
        let now = Int(Date().timeIntervalSince1970)
        return .record([
            "channel": .bool(!isMine), "premium": .bool(isPremium), "timestamp": .int(now), "expiresAt": .int(story.viewersExpired ? 0 : now + 86400),
            "audience": .int(story.privacy == .everyone ? 0 : 1),
            "views": .record(["seen": .int(story.views), "reacted": .int(story.reactions), "forwarded": .int(story.forwards)]),
        ])
    }

    func pageRecord() -> Value {
        guard hasPage else { return .null }
        return .record(["rows": .list(rows.map(record)), "total": .int(total), "loaded": .int(loaded)])
    }

    private func names(_ row: Row) -> (full: String, short: String) {
        if row.isUser, let user = account.store.users[row.peer] {
            let full = [user.firstName, user.lastName].filter { !$0.isEmpty }.joined(separator: " ")
            return (full, user.firstName.isEmpty ? full : user.firstName)
        }
        let title = account.store.chats[row.peer]?.title ?? ""
        return (title, title)
    }

    private func record(_ row: Row) -> Value {
        let user = row.isUser ? account.store.users[row.peer] : nil, name = names(row), ring = account.storyRing(row.peer)
        let status = CustomEmoji.status(user?.raw)
        return .record([
            "id": .string(row.id), "kind": .string(row.kind), "peerId": .string(String(row.peer)), "name": .string(name.full), "shortName": .string(name.short), "date": .string(date(row.date)),
            "avatar": .string(row.isUser ? avatars.name(forUser: user, id: row.peer, size: 36) : account.store.chats[row.peer].map { avatars.name(for: $0, size: 36) } ?? avatars.name(letters: name.full)),
            "ringImage": ring.map { .string($0.rowName()) } ?? .null, "preview": row.preview.map { .string(tiles.name($0)) } ?? .null,
            "reaction": row.reaction.map { .string($0) } ?? .null, "builtinReaction": .bool(row.reaction != nil && !row.custom), "premium": .bool(user?.isPremium == true),
            "mark": status.isEmpty ? .null : .string(status), "markWidth": .int(status.isEmpty ? 0 : 16),
            "menu": user == nil || !isMine ? .null : .record(["hidesStories": .bool(row.block == "blockListStories"), "blocked": .bool(row.block == "blockListMain"), "contact": .bool(user?.raw.bool("is_contact") == true)]),
        ])
    }

    private func publish() { emit?(pageRecord()) }

    // MARK: The library

    private var actions: [String: ([Value]) -> Void] = [:]
    /// Runs one of the library's actions, as the document does.
    func perform(_ name: String, _ args: [Value] = []) { actions[name]?(args) }

    private func install(into libraries: LoomLibraries) {
        libraries.implementSource("storyViewers.story") { [weak self] _, _, emit in
            if let self { emit(self.storyRecord()) }
            return {}
        }
        libraries.implementSource("storyViewers.page") { [weak self] args, _, emit in
            guard let self else { return {} }
            self.emit = emit
            let query = (args.first?.text ?? "", args.count > 1 ? args[1].text : "", args.count > 2 ? args[2].text : "")
            if !self.hasPage && !self.loading || query != (self.query.mode, self.query.sort, self.query.text) {
                self.query = query
                self.generation += 1
                self.rows = []
                (self.total, self.loaded, self.next, self.loading, self.hasPage) = (0, 0, "", false, false)
                self.load()
            }
            emit(self.pageRecord())
            return {}
        }
        func action(_ name: String, _ body: @escaping (StoryViewersPage, [Value]) -> Void) {
            actions[name] = { [weak self] args in if let self { body(self, args) } }
            libraries.implementAction("storyViewers." + name) { [weak self] args, call in
                self?.perform(name, args)
                call.reply()
            }
        }
        action("loadMore") { page, _ in page.load() }
        action("openPremium") { page, _ in page.onPremium() }
        action("openStory") { page, args in
            guard let row = page.rows.first(where: { $0.id == args.first?.text }) else { return }
            page.modal?.view.handle("storyOpened", [.string(row.id)])
            page.modal?.finish(nil)
            page.onOpenStory(row.peer, nil)
        }
        action("openRepost") { page, args in
            guard let row = page.rows.first(where: { $0.id == args.first?.text }), let id = row.preview?.int("id") else { return }
            page.modal?.finish(nil)
            page.onOpenStory(row.preview?.int("poster_chat_id") ?? row.peer, Int(id))
        }
        action("updateViewer") { page, args in
            guard args.count > 2, let peer = Int64(args[0].text) else { return }
            page.update(peer, args[1].text, event: args[2].text)
        }
    }

    private func update(_ peer: Int64, _ what: String, event: String) {
        guard let at = rows.firstIndex(where: { $0.peer == peer }) else { return }
        let name = names(rows[at]).short, sender: [String: Any] = ["@type": "messageSenderUser", "user_id": peer]
        let request: TDObject, block: String?, key: String
        switch what {
        case "hide": (block, key) = ("blockListStories", "HideMyStories")
        case "show": (block, key) = (nil, "ShowMyStories")
        case "block": (block, key) = ("blockListMain", "Block")
        case "unblock": (block, key) = (nil, "Unblock")
        case "delete": (block, key) = (rows[at].block, "DeleteContact")
        default: return
        }
        if what == "delete" { request = TDObject("removeContacts", ["user_ids": [peer]]) }
        else { request = TDObject("setMessageSenderBlockList", ["sender_id": sender].merging(block.map { ["block_list": ["@type": $0]] } ?? [:]) { $1 }) }
        Task { @MainActor [self] in
            guard await poster.change(request) else { modals.toast(strings("UnknownError")); return }
            for i in rows.indices where rows[i].peer == peer { rows[i].block = block }
            publish()
            modal?.view.handle(event, [.string("StoryView.Tooltip." + key), .string(name)])
            LoomTransaction.flush()
        }
    }
}

import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The Gifts tab of a profile: the Mac's stars.peer_gifts.loom with the collections, the order and the filters of its
/// menu. What changes a gift is StarActions' work.
public final class ProfileGifts {
    struct Filter: Equatable {
        var unlimited = true, limited = true, upgradable = true, unique = true, displayed = true, hidden = true
        var byValue = false
    }

    /// What was loaded of one collection (0: all) with the filter of the moment.
    final class Page {
        var gifts: [TDObject] = []
        var total: Int64 = 0
        /// nil: not asked yet; "": the end.
        var next: String?
        var loading = false
    }

    let stars: StarsLibrary
    private let owner: () -> Int64?
    private let width: () -> Double
    /// The profile's own colours.
    public var colors: (() -> Palette)?
    private(set) var peer: Int64?
    private(set) var filter = Filter()
    var collections: [TDObject] = []
    private(set) var selected: Int64 = 0
    private var pages: [Int64: Page] = [:]

    public init(stars: StarsLibrary, owner: @escaping () -> Int64?, width: @escaping () -> Double) {
        self.stars = stars
        self.owner = owner
        self.width = width
    }

    /// Whose gifts one arranges: the own ones, and those of a channel one posts in.
    var own: Bool { peer != nil && peer == stars.account.store.myId }
    var manages: Bool { own || peer.map { ChatRights($0, stars.account.store)?.isChannel == true && ChatRights($0, stars.account.store)?.has("postMessages") == true } == true }
    var page: Page { pages[selected] ?? Page() }

    /// The tab was opened, or its profile changed.
    public func show() {
        guard let id = owner() else { return }
        if peer != id {
            peer = id
            filter = Filter()
            collections = []; selected = 0; pages = [:]
            loadCollections()
        }
        if page.next == nil { load() }
    }

    func loadCollections() {
        guard let id = peer else { return }
        stars.account.client.send(TDObject("getGiftCollections", ["owner_id": Account.sender(id)])) { [weak self] result in
            guard let self, self.peer == id, result.type == "giftCollections" else { return }
            self.collections = result.objects("collections")
            self.collections.forEach(self.register)
            self.stars.setNeedsUpdate()
        }
    }
    func register(_ collection: TDObject) { stars.emoji.register("giftColl.\(collection.int("id") ?? 0)", collection.object("icon"), play: .first) }

    /// getReceivedGifts with the menu's filters, which TDLib takes as what to leave out.
    func request(_ peer: Int64, offset: String) -> TDObject {
        TDObject("getReceivedGifts", [
            "business_connection_id": "", "owner_id": Account.sender(peer), "collection_id": selected, "exclude_unsaved": !(manages && filter.hidden), "exclude_saved": manages && !filter.displayed,
            "exclude_unlimited": !filter.unlimited, "exclude_upgradable": !filter.upgradable, "exclude_non_upgradable": !filter.limited, "exclude_upgraded": !filter.unique,
            "exclude_without_colors": false, "exclude_hosted": false, "sort_by_price": filter.byValue, "offset": offset, "limit": 50,
        ])
    }

    func load() {
        guard let peer else { return }
        let page = pages[selected] ?? Page()
        pages[selected] = page
        guard !page.loading, page.next != "" else { return }
        page.loading = true
        stars.account.client.send(request(peer, offset: page.next ?? "")) { [weak self, weak page] result in
            guard let self, let page else { return }
            page.loading = false
            page.next = result.type == "receivedGifts" ? result.string("next_offset") ?? "" : ""
            page.gifts += result.objects("gifts")
            page.total = result.int("total_count") ?? page.total
            self.stars.need(result.objects("gifts").compactMap { StarDeal.sender($0.object("sender_id")) })
            self.stars.setNeedsUpdate()
        }
        stars.setNeedsUpdate()
    }

    /// Something about the gifts changed: they are asked for again.
    public func reload() { reload(select: selected) }
    func reload(select id: Int64) {
        guard peer != nil else { return }
        selected = id
        pages = [:]
        load()
    }

    func select(_ id: Int64) {
        selected = id < 0 ? 0 : id
        if page.next == nil { load() }
        stars.setNeedsUpdate()
    }

    private func change(_ filter: Filter) {
        self.filter = filter
        pages = [:]
        load()
    }

    // MARK: - The page

    public func install(_ libraries: LoomLibraries) {
        stars.source(libraries, "peerMediaGifts.state") { [weak self] _ in self?.record() ?? .null }
        func action(_ name: String, _ body: @escaping (ProfileGifts, [Value]) -> Void) {
            stars.action(libraries, "peerMediaGifts." + name) { [weak self] _, args, _ in if let self { body(self, args) } }
        }
        action("selectCollection") { me, args in me.select(StarsLibrary.id(args.first) ?? -1) }
        action("loadMore") { me, _ in me.load() }
        action("openGift") { me, args in if let gift = me.gift(args.first), let peer = me.peer { me.stars.openReceived(gift, owner: peer) } }
        action("copyGiftLink") { me, args in if let link = me.stars.link(me.gift(args.first)?.object("gift")?.object("gift")) { me.stars.copy(link) } }
        installCollections(libraries)
        func held(_ name: String, _ body: @escaping (StarActions, HeldGift, ProfileGifts) -> Void) {
            action(name) { me, args in
                guard let peer = me.peer, let received = me.gift(args.first), let gift = received.object("gift")?.object("gift") else { return }
                me.stars.act { body($0, HeldGift(raw: received, gift: gift, owner: peer), me) }
            }
        }
        held("togglePin") { $0.togglePinned($1, among: $2.page.gifts) }
        held("toggleWear") { me, gift, _ in me.wear(gift) }
        held("transferGift") { me, gift, _ in me.transfer(gift) }
        held("toggleVisibility") { me, gift, _ in me.toggleSaved(gift) }
    }

    private func key(_ gift: TDObject, _ index: Int) -> String { "\(gift.object("gift")?.object("gift")?.string("id") ?? "")_\(gift.int("date") ?? 0)_\(index)" }
    func gift(_ key: Value?) -> TDObject? {
        guard let key = key?.asString, let index = key.split(separator: "_").last.flatMap({ Int($0) }), page.gifts.indices.contains(index) else { return nil }
        return page.gifts[index]
    }
    /// One of the gifts shown, by its place (shots).
    public func open(_ index: Int) -> Bool {
        guard page.gifts.indices.contains(index), let peer else { return false }
        stars.openReceived(page.gifts[index], owner: peer)
        return true
    }

    func record() -> Value {
        let palette = colors?() ?? stars.palette()
        func color(_ c: RGBA) -> Value { .record(["red": .double(c.r), "green": .double(c.g), "blue": .double(c.b), "alpha": .double(c.a)]) }
        // The document's own columns: three, from 411 points; a single gift takes the whole width.
        let gifts = page.gifts, w = width(), n = max(380, w) >= 411 ? 3.0 : 2.0
        let tile = (gifts.count == 1 ? w : ((w - 10 * (n - 1)) / n).rounded(.down)) - 2
        let worn = stars.account.store.users[peer ?? 0]?.raw.object("emoji_status")?.object("type")?.int("upgraded_gift_id")
        return .record([
            "ready": .bool(page.next != nil || page.loading), "loading": .bool(page.loading), "ownProfile": .bool(own), "creator": .bool(manages && !own), "hasAddressName": .bool(address != nil),
            "selectedCollection": .int(selected == 0 ? -1 : Int(selected)), "count": .number(page.total), "collectionGiftsLimit": .int(limit("gift_collection_size_max", 500)), "collectionsLimit": .int(limit("gift_collection_count_max", 10)), "allGiftCount": .int(pages[0]?.gifts.count ?? 0),
            "inProfile": .bool(true), "liquidGlass": .bool(false), "profileCardColor": color(palette["listBackground"]), "profileLabelColor": .null, "accentColor": color(palette["accent"]), "themeTextColor": color(palette["text"]),
            "collections": .list(collections.map { .record(["id": .number($0.int("id")), "title": .string($0.string("name") ?? ""), "hasIcon": .bool($0.object("icon") != nil), "giftCount": .number($0.int("gift_count") ?? 0)]) }),
            "wornGiftId": .text(worn.map { String($0) }), "gifts": .list(gifts.enumerated().map { stars.profileCard($1, key: key($1, $0), own: manages, width: tile) }),
        ])
    }

    // MARK: - The tab's menu

    public var menu: [MenuItem] {
        func item(_ id: String, _ key: String, _ english: String, _ on: Bool) -> MenuItem { MenuItem(id, key, english, icon: on ? "menu_check" : "") }
        let line = MenuItem("", "", "", kind: .separator)
        var items: [MenuItem] = []
        if selected == 0 {
            items += [filter.byValue ? MenuItem("order", "PeerInfo.Gifts.SortByDate", "Sort by Date") : MenuItem("order", "PeerInfo.Gifts.SortByValue", "Sort by Value"), line]
        }
        items += [item("unlimited", "PeerInfo.Gifts.Unlimited", "Unlimited", filter.unlimited), item("limited", "PeerInfo.Gifts.Limited", "Limited", filter.limited),
                  item("upgradable", "SelectGifts.Filter.Upgradable", "Upgradable", filter.upgradable), item("unique", "PeerInfo.Gifts.Unique", "Unique", filter.unique)]
        if manages { items += [line, item("displayed", "PeerInfo.Gifts.Displayed", "Displayed", filter.displayed), item("hidden", "PeerInfo.Gifts.Hidden", "Hidden", filter.hidden)] }
        return items
    }

    /// The Mac's rules: the first tap on a kind leaves only it; at least one kind and one of displayed and hidden stay.
    public func pick(_ id: String) {
        var next = filter
        switch id {
        case "order": next.byValue.toggle()
        case "displayed", "hidden":
            if id == "displayed" { next.displayed.toggle() } else { next.hidden.toggle() }
            if !next.displayed, !next.hidden { if id == "displayed" { next.hidden = true } else { next.displayed = true } }
        default:
            let kinds: [String: WritableKeyPath<Filter, Bool>] = ["unlimited": \.unlimited, "limited": \.limited, "upgradable": \.upgradable, "unique": \.unique]
            guard let path = kinds[id] else { return }
            if kinds.values.allSatisfy({ next[keyPath: $0] }) {
                for kind in kinds.values { next[keyPath: kind] = false }
                next[keyPath: path] = true
            } else {
                next[keyPath: path].toggle()
                if !kinds.values.contains(where: { next[keyPath: $0] }) { next.unlimited = true }
            }
        }
        change(next)
    }
}

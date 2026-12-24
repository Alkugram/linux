import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The user's sticker sets and custom emoji packs, favourites, recents and saved GIFs: every change to them goes
/// through here (one place that writes), and the custom emoji packs the emoji panel and the reaction picker show.
public final class StickerSets {
    public enum Kind: String, CaseIterable {
        case regular = "stickerTypeRegular", emoji = "stickerTypeCustomEmoji"
        public init?(_ type: TDObject?) {
            guard let kind = type.flatMap({ Kind(rawValue: $0.type) }) else { return nil }
            self = kind
        }
        public var td: [String: Any] { ["@type": rawValue] }
    }

    let account: Account
    public let customEmoji: CustomEmoji
    /// Off where nothing may be asked of TDLib.
    public var loadsFromServer = true
    /// TDLib is signed in; the panel subscribes at launch and waits for it.
    public lazy var isReady: () -> Bool = { [account] in account.authState == .ready }
    /// TDLib refused a change: its message.
    public var onError: ((String) -> Void)?

    public init(account: Account, customEmoji: CustomEmoji) {
        self.account = account
        self.customEmoji = customEmoji
    }

    // MARK: - Emoji packs

    /// The installed custom emoji packs in the user's order, then Telegram's trending ones, with their emoji.
    public private(set) var installed: [TDObject] = []
    public private(set) var trending: [TDObject] = []
    private var watchers: [UUID: () -> Void] = [:]
    private var generation = 0
    private var requested = false
    public var packs: [TDObject] { installed + trending }

    /// Calls `body` whenever the packs change; the returned closure ends that.
    @discardableResult
    public func watch(_ body: @escaping () -> Void) -> () -> Void {
        let id = UUID()
        watchers[id] = body
        return { [weak self] in self?.watchers[id] = nil }
    }
    private func changed() { watchers.values.forEach { $0() } }

    /// Reads the packs once; `update(_:)` reads them again when they change.
    public func loadPacks() {
        guard loadsFromServer, !requested else { return }
        guard isReady() else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.loadPacks() }
            return
        }
        requested = true
        readPacks()
    }

    /// Sets asked for at once: TDLib fetches each one it has not seen from the server, so one by one takes minutes.
    static let batch = 8

    /// These sets in the order given, without those that could not be read.
    static func sets(_ ids: [Int64], _ client: TDClient) async -> [TDObject] {
        await withTaskGroup(of: (Int, TDObject?).self) { group in
            for (index, id) in ids.enumerated() {
                group.addTask { (index, (try? await client.request(TDObject("getStickerSet", ["set_id": id]))).map(Self.light)) }
            }
            var found = [TDObject?](repeating: nil, count: ids.count)
            for await (index, set) in group { found[index] = set }
            return found.compactMap { $0 }
        }
    }

    /// A set to keep: its stickers' files without where they lie on Telegram's servers, which takes most of the memory
    /// (tens of packs with up to 200 emoji each) and is never read: files are asked for by their ids.
    static func light(_ set: TDObject) -> TDObject {
        guard let stickers = set.fields["stickers"] as? [[String: Any]] else { return set }
        var set = set
        set["stickers"] = stickers.map(light(sticker:))
        return set
    }
    static func light(sticker: [String: Any]) -> [String: Any] {
        func file(_ value: Any?) -> [String: Any]? { (value as? [String: Any]).map { file in file.filter { $0.key != "remote" } } }
        var sticker = sticker
        if let own = file(sticker["sticker"]) { sticker["sticker"] = own }
        if var thumbnail = sticker["thumbnail"] as? [String: Any], let own = file(thumbnail["file"]) {
            thumbnail["file"] = own
            sticker["thumbnail"] = thumbnail
        }
        return sticker
    }

    private func readPacks() {
        generation += 1
        let generation = self.generation
        Task { @MainActor [weak self] in
            guard let client = self?.account.client else { return }
            @MainActor func read(_ infos: [TDObject], _ take: (StickerSets, [TDObject]) -> Void) async -> Bool {
                var sets: [TDObject] = []
                for start in stride(from: 0, to: infos.count, by: Self.batch) {
                    let loaded = await Self.sets(infos[start..<min(start + Self.batch, infos.count)].compactMap { $0.int("id") }, client)
                    guard let self, self.generation == generation else { return false }
                    for set in loaded { self.customEmoji.adopt(set.objects("stickers")) }
                    sets += loaded
                    // Shown as they come in; never fewer than were shown before.
                    if sets.count > (self.installed + self.trending).count { take(self, sets); self.changed() }
                }
                guard let self, self.generation == generation else { return false }
                take(self, sets)
                self.changed()
                return true
            }
            guard let list = try? await client.request(TDObject("getInstalledStickerSets", ["sticker_type": Kind.emoji.td])) else { return }
            guard await read(list.objects("sets"), { $0.installed = $1 }) else { return }
            guard let more = try? await client.request(TDObject("getTrendingStickerSets", ["sticker_type": Kind.emoji.td, "offset": 0, "limit": 20])) else { return }
            _ = await read(more.objects("sets").filter { !$0.bool("is_installed") }, { $0.trending = $1 })
        }
    }

    /// The host passes TDLib's update types on.
    public func update(_ type: String) {
        if type == "updateInstalledStickerSets", requested { readPacks() }
    }

    // MARK: - Changes

    public typealias Done = (Bool) -> Void

    func change(_ request: TDObject, _ done: Done? = nil) {
        account.client.send(request) { [weak self] result in
            if result.type == "error" { self?.onError?(result.string("message") ?? "") }
            done?(result.type != "error")
        }
    }

    public func install(_ id: Int64, _ done: Done? = nil) { set(id, installed: true, archived: false, done) }
    public func remove(_ id: Int64, _ done: Done? = nil) { set(id, installed: false, archived: false, done) }
    /// An archived set stays the user's but leaves the panel (TDLib: archived sets are not installed).
    public func archive(_ id: Int64, _ done: Done? = nil) { set(id, installed: false, archived: true, done) }

    private func set(_ id: Int64, installed: Bool, archived: Bool, _ done: Done?) {
        change(TDObject("changeStickerSet", ["set_id": String(id), "is_installed": installed, "is_archived": archived]), done)
    }

    /// The whole new order of a kind's installed sets.
    public func reorder(_ kind: Kind, _ ids: [Int64], _ done: Done? = nil) {
        change(TDObject("reorderInstalledStickerSets", ["sticker_type": kind.td, "sticker_set_ids": ids.map(String.init)]), done)
    }

    /// Moves an emoji pack among the installed ones, shown at once.
    public func movePack(from: Int, to: Int) {
        guard installed.indices.contains(from), from != to else { return }
        let before = installed
        installed.insert(installed.remove(at: from), at: min(max(0, to), installed.count))
        changed()
        reorder(.emoji, installed.compactMap { $0.int("id") }) { [weak self] done in
            if !done { self?.installed = before; self?.changed() }
        }
    }

    /// A list of sets with one moved beside another; nil when either is not in it.
    static func moved(_ list: [TDObject], id: Int64, beside other: Int64, after: Bool) -> [TDObject]? {
        guard id != other, let from = list.firstIndex(where: { $0.int("id") == id }), list.contains(where: { $0.int("id") == other }) else { return nil }
        var list = list
        let set = list.remove(at: from)
        list.insert(set, at: list.firstIndex { $0.int("id") == other }! + (after ? 1 : 0))
        return list
    }

    static func file(_ sticker: TDObject) -> [String: Any] {
        ["@type": "inputFileId", "id": sticker.object("sticker")?.int("id") ?? 0]
    }

    public func addFavorite(_ sticker: TDObject, _ done: Done? = nil) { change(TDObject("addFavoriteSticker", ["sticker": Self.file(sticker)]), done) }
    public func removeFavorite(_ sticker: TDObject, _ done: Done? = nil) { change(TDObject("removeFavoriteSticker", ["sticker": Self.file(sticker)]), done) }
    public func removeRecent(_ sticker: TDObject, _ done: Done? = nil) {
        change(TDObject("removeRecentSticker", ["is_attached": false, "sticker": Self.file(sticker)]), done)
    }
    public func clearRecent(_ done: Done? = nil) { change(TDObject("clearRecentStickers", ["is_attached": false]), done) }

    static func animation(_ gif: TDObject) -> [String: Any] {
        ["@type": "inputFileId", "id": gif.object("animation")?.int("id") ?? 0]
    }
    public func saveGif(_ gif: TDObject, _ done: Done? = nil) { change(TDObject("addSavedAnimation", ["animation": Self.animation(gif)]), done) }
    public func removeGif(_ gif: TDObject, _ done: Done? = nil) { change(TDObject("removeSavedAnimation", ["animation": Self.animation(gif)]), done) }

    // MARK: - Records of entertainment.emojies.loom

    /// How a pack is shown there (EmojiesLoomLibrary.buildValue): what the button in its header does ("", "add",
    /// "unlock", "restore") and whether it starts folded to three rows. Custom emoji are for Telegram Premium.
    static func presentation(_ set: TDObject, premium: Bool) -> (action: String, locked: Bool, folds: Bool, badge: String) {
        let installed = set.bool("is_installed")
        let action = !premium ? (installed ? "restore" : "unlock") : installed ? "" : "add"
        return (action, !premium, !premium || !installed, !premium ? "lock" : installed ? "" : "plus")
    }

    /// A pack's tab; `group`: the open group's own, which its members use freely.
    func tab(_ set: TDObject, premium: Bool, group: Bool = false) -> Value? {
        guard let first = thumbnail(set) else { return nil }
        return .record(["id": .string(String(set.int("id") ?? 0)), "title": .string(set.string("title") ?? ""), "media": .string(first),
                        "badge": .string(group ? "" : Self.presentation(set, premium: premium).badge), "archive": .bool(false)])
    }

    /// A set's own thumbnail as a sticker; nil for a set without one.
    static func ownThumbnail(_ set: TDObject) -> TDObject? {
        guard let thumbnail = set.object("thumbnail"), let file = thumbnail.fields["file"],
              let format = ["thumbnailFormatTgs": "stickerFormatTgs", "thumbnailFormatWebm": "stickerFormatWebm", "thumbnailFormatWebp": "stickerFormatWebp"][thumbnail.object("format")?.type ?? ""] else { return nil }
        let type: [String: Any] = set.bool("needs_repainting") ? ["@type": "stickerFullTypeCustomEmoji", "custom_emoji_id": "0", "needs_repainting": true] : ["@type": "stickerFullTypeRegular"]
        return TDObject("sticker", ["set_id": String(set.int("id") ?? 0), "width": thumbnail.int("width") ?? 100, "height": thumbnail.int("height") ?? 100, "emoji": "",
                                    "format": ["@type": format], "full_type": type, "sticker": file])
    }

    /// The media name of the picture a set is shown with: its thumbnail, else its first sticker.
    func thumbnail(_ set: TDObject) -> String? {
        if let own = Self.ownThumbnail(set) { return customEmoji.sticker(own) }
        guard let sticker = set.objects("stickers").first ?? set.objects("covers").first else { return nil }
        return CustomEmoji.id(of: sticker).map { CustomEmoji.media($0, alt: sticker.string("emoji") ?? "") } ?? customEmoji.sticker(sticker)
    }

    static func item(_ id: Int64, alt: String, key: String, locked: Bool = false, selected: Bool = false, premium: Bool = true) -> Value {
        .record(["id": .string(key), "media": .string(CustomEmoji.media(id, alt: alt)), "label": .string(alt), "isPremium": .bool(premium),
                 "isCustomEmoji": .bool(true), "isAnimatedSticker": .bool(false), "isBundle": .bool(false), "locked": .bool(locked),
                 "selected": .string(selected ? "transparent" : ""), "order": .null, "placeholder": .bool(false), "collectible": .bool(false)])
    }

    /// An `animatedBlock` section and its height in the list.
    static func block(_ id: String, _ items: [Value], columns: Int, packId: String = "", title: String = "", recent: Bool = false,
                      group: Bool = false, action: String = "", locked: Bool = false, folds: Bool = false, unfolded: Bool = false) -> (Value, CGFloat) {
        let folded = folds && !unfolded && items.count > columns * 3
        let rows = folded ? 3 : (items.count + columns - 1) / columns
        let header: CGFloat = title.isEmpty ? 0 : (action.isEmpty ? 27 : 37) + 7
        return (.record([
            "id": .string(id), "kind": .string("animatedBlock"), "packId": .string(packId), "revealId": .string(folds ? packId : ""),
            "title": .string(title), "groupEmojiPack": .bool(group), "lockedHeader": .bool(locked && !action.isEmpty), "actionKind": .string(action),
            "isBig": .bool(false), "isRecent": .bool(recent), "isCollectibles": .bool(false), "collapsible": .bool(folds), "isStatusCap": .bool(false),
            "collapseRows": .int(folds ? 3 : 0), "totalCount": .int(items.count), "items": .list(items),
        ]), header + CGFloat(rows) * 34)
    }

    /// The packs' sections, in the panel's order, or those of the packs a search found. `key` names an emoji (its id, or a reaction's key).
    func sections(_ packs: [TDObject]? = nil, gapFirst: Bool = false, premium: Bool, columns: Int, unfolded: Set<String>, item: (Int64, String) -> Value,
                  append: (_ value: Value, _ id: String, _ tab: String, _ height: CGFloat) -> Void) {
        for (index, set) in (packs ?? self.packs).enumerated() {
            let id = String(set.int("id") ?? 0)
            let items = set.objects("stickers").compactMap { sticker in CustomEmoji.id(of: sticker).map { item($0, sticker.string("emoji") ?? "") } }
            guard !items.isEmpty else { continue }
            if index > 0 || gapFirst { append(.record(["id": .string("gap_" + id), "kind": .string("spacer"), "height": .int(10)]), "gap_" + id, "pack_" + id, 10) }
            let shown = Self.presentation(set, premium: premium)
            let (value, height) = Self.block("pack_" + id, items, columns: columns, packId: id, title: set.string("title") ?? "", action: shown.action,
                                             locked: shown.locked, folds: shown.folds, unfolded: unfolded.contains(id))
            append(value, "pack_" + id, "pack_" + id, height)
        }
    }

    /// The packs' emoji standing for one of these (compared without skin tones), in the packs' order.
    func matches(_ emojis: Set<String>) -> [(id: Int64, alt: String)] {
        let wanted = Set(emojis.map(Entertainment.stripped))
        var seen = Set<Int64>()
        return packs.flatMap { $0.objects("stickers") }.compactMap { sticker in
            guard let id = CustomEmoji.id(of: sticker), let alt = sticker.string("emoji"), wanted.contains(Entertainment.stripped(alt)), seen.insert(id).inserted else { return nil }
            return (id, alt)
        }
    }

    static let searchPage = 100
    /// The packs whose names match, the user's first and then Telegram's, with their emoji (searchEmojiSets).
    func searchPacks(_ query: String, done: @escaping ([TDObject]) -> Void) {
        let own = installed.filter { ($0.string("title") ?? "").lowercased().contains(query.lowercased()) }
        done(own)
        guard loadsFromServer else { return }
        let client = account.client, have = Set(own.compactMap { $0.int("id") })
        client.send(TDObject("searchStickerSets", ["sticker_type": Kind.emoji.td, "query": query])) { result in
            let ids = result.objects("sets").compactMap { $0.int("id") }.filter { !have.contains($0) }.prefix(20)
            guard !ids.isEmpty else { return }
            Task { @MainActor [weak self] in
                let found = await Self.sets(Array(ids), client)
                for set in found { self?.customEmoji.adopt(set.objects("stickers")) }
                done(own + found)
            }
        }
    }

    /// Telegram's search over every custom emoji (searchStickers), for what the user typed.
    func search(_ query: String, emojis: [String], languages: [String], offset: Int = 0, done: @escaping ([(id: Int64, alt: String)]) -> Void) {
        guard loadsFromServer else { return done([]) }
        account.client.send(TDObject("searchStickers", ["sticker_type": Kind.emoji.td, "emojis": emojis.joined(separator: " "), "query": query,
                                                        "input_language_codes": languages, "offset": offset, "limit": Self.searchPage])) { [weak self] result in
            let list = result.objects("stickers").map { TDObject(Self.light(sticker: $0.fields)) }
            self?.customEmoji.adopt(list)
            done(list.compactMap { sticker in CustomEmoji.id(of: sticker).map { ($0, sticker.string("emoji") ?? "") } })
        }
    }
}

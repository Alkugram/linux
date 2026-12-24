import AlkuCore
import Foundation
import LoomCore
import TDClient

/// Settings → Stickers and Emoji with its pages: Trending, Archived and Custom Emoji (stickers.installed.loom,
/// stickers.featured.loom, stickers.archived.loom, stickers.customEmoji.loom and their libraries on the Mac).
public final class StickerSettings {
    let sets: StickerSets
    let settings: LocalSettings
    /// Whether to ask TDLib.
    public var loadsFromServer = true
    /// Opens a set's window.
    public var openSet: (StickerSetWindow.Source) -> Void = { _ in }
    /// Pushes one of the pages: "stickers.featured", "stickers.archived", "stickers.customEmoji".
    public var push: (String) -> Void = { _ in }
    /// Lets the user choose the quick reaction (a reaction key of MessageReactions).
    public var pickQuick: (@escaping (String) -> Void) -> Void = { _ in }
    public var openStickersBot: () -> Void = {}

    private var regular: [TDObject]?, emoji: [TDObject]?, archived: [TDObject]?, trending: [TDObject]?
    private var trendingCount = 0
    private var removing = Set<Int64>()
    /// The quick reaction's key, once TDLib has told it (updateDefaultReactionType).
    public private(set) var quick = ""
    private var emitters: [String: [UUID: () -> Void]] = [:]

    public init(sets: StickerSets, settings: LocalSettings) {
        self.sets = sets
        self.settings = settings
    }

    // MARK: - Data

    private var client: TDClient { sets.account.client }

    /// TDLib's updates.
    public func update(_ update: TDObject) {
        switch update.type {
        case "updateDefaultReactionType":
            quick = update.object("reaction_type").flatMap(MessageReactions.key) ?? ""
            publish()
        case "updateInstalledStickerSets":
            if StickerSets.Kind(update.object("sticker_type")) == .emoji { if emoji != nil { loadEmoji() } } else {
                if regular != nil { loadRegular() }
                if archived != nil { loadArchived() }
                if trending != nil { loadTrending() }
            }
        case "updateTrendingStickerSets":
            if StickerSets.Kind(update.object("sticker_type")) == .regular, trending != nil { loadTrending() }
        default: break
        }
    }

    private func read(_ request: TDObject, _ take: @escaping (StickerSettings, TDObject) -> Void) {
        guard loadsFromServer, sets.isReady() else { return }
        client.send(request) { [weak self] result in
            guard let self, result.type != "error" else { return }
            take(self, result)
            self.publish()
        }
    }
    private func loadRegular() {
        read(TDObject("getInstalledStickerSets", ["sticker_type": StickerSets.Kind.regular.td])) { $0.regular = $1.objects("sets") }
    }
    private func loadEmoji() {
        read(TDObject("getInstalledStickerSets", ["sticker_type": StickerSets.Kind.emoji.td])) { $0.emoji = $1.objects("sets") }
    }
    private func loadTrending() {
        read(TDObject("getTrendingStickerSets", ["sticker_type": StickerSets.Kind.regular.td, "offset": 0, "limit": 100])) {
            $0.trending = $1.objects("sets")
            $0.trendingCount = Int($1.int("total_count") ?? 0)
        }
    }
    /// The archive comes in pages of at most 100 sets.
    private func loadArchived(_ before: [TDObject] = []) {
        read(TDObject("getArchivedStickerSets", ["sticker_type": StickerSets.Kind.regular.td, "offset_sticker_set_id": String(before.last?.int("id") ?? 0), "limit": 100])) {
            let page = $1.objects("sets"), all = before + page
            if before.isEmpty || !page.isEmpty { $0.archived = all }
            if !page.isEmpty, all.count < Int($1.int("total_count") ?? 0) { $0.loadArchived(all) }
        }
    }

    // MARK: - Records

    private func record(_ set: TDObject) -> Value {
        let id = String(set.int("id") ?? 0)
        return .record(["id": .string(id), "collectionKey": .string(id), "title": .string(set.string("title") ?? ""), "shortName": .string(set.string("name") ?? ""),
                        "count": .int(Int(set.int("size") ?? Int64(set.objects("stickers").count))), "thumbnail": .string(sets.thumbnail(set) ?? "")])
    }
    private var installedIds: Value {
        .record(LoomRecord(Dictionary((regular ?? []).map { (String($0.int("id") ?? 0), Value.bool(true)) }) { a, _ in a }))
    }

    private func state() -> Value {
        .record([
            "ready": .bool(regular != nil), "suggest": .string(settings.string("stickers.suggest") ?? "all"), "loop": .bool(settings.bool("stickers.loop")),
            "dynamicOrder": .bool(settings.bool("stickers.dynamicOrder")), "featuredCount": .int(trendingCount), "featuredUnread": .int(trending == nil ? -1 : 0),
            "hasEmoji": .bool(emoji?.isEmpty == false), "quick": .string(quick.isEmpty ? "" : Self.media(quick)), "quickLoading": .bool(quick.isEmpty && regular == nil),
            "quickLabel": .string(MessageReactions.customId(quick) == nil ? quick : ""), "packs": .list((regular ?? []).map(record)),
        ])
    }
    static func media(_ key: String) -> String {
        MessageReactions.customId(key).map { CustomEmoji.media($0) } ?? CustomEmoji.stillReactionPrefix + key
    }

    // MARK: - Libraries

    private func publish() { emitters.values.forEach { $0.values.forEach { $0() } } }

    public func install(into libraries: LoomLibraries) {
        func source(_ name: String, load: @escaping (StickerSettings) -> Void = { _ in }, _ value: @escaping (StickerSettings) -> Value) {
            libraries.implementSource(name) { [weak self] _, _, emit in
                guard let self else { return {} }
                let id = UUID()
                self.emitters[name, default: [:]][id] = { [weak self] in if let self { emit(value(self)) } }
                emit(value(self))
                load(self)
                return { [weak self] in self?.emitters[name]?[id] = nil }
            }
        }
        func action(_ name: String, _ body: @escaping (StickerSettings, [Value]) -> Void) {
            libraries.implementAction(name) { [weak self] args, call in
                if let self { body(self, args) }
                call.reply()
            }
        }
        func id(_ args: [Value], _ index: Int = 0) -> Int64 { args.indices.contains(index) ? Int64(args[index].text) ?? 0 : 0 }
        func open(_ page: StickerSettings, _ args: [Value]) { if let name = args.first?.text, !name.isEmpty { page.openSet(.name(name)) } }

        source("installedStickers.state", load: { $0.loadRegular(); $0.loadEmoji(); $0.loadTrending() }) { $0.state() }
        // The suggestion mode, looping and the dynamic order are this device's.
        action("installedStickers.setSuggest") { $0.settings.set("stickers.suggest", $1.first?.asString ?? "all"); $0.publish() }
        action("installedStickers.setLoop") { $0.settings.set("stickers.loop", $1.first?.isTruthy ?? true); $0.publish() }
        action("installedStickers.toggleDynamicOrder") { page, _ in page.settings.toggle("stickers.dynamicOrder"); page.publish() }
        action("installedStickers.openFeatured") { page, _ in page.push("stickers.featured") }
        action("installedStickers.openArchived") { page, _ in page.push("stickers.archived") }
        action("installedStickers.openCustomEmoji") { page, _ in page.push("stickers.customEmoji") }
        action("installedStickers.setupQuickReaction") { page, _ in page.pickQuick { page.setQuick($0) } }
        action("installedStickers.openPack", open)
        action("installedStickers.removePack") { page, args in
            let before = page.regular
            page.regular?.removeAll { $0.int("id") == id(args) }
            page.publish()
            page.sets.archive(id(args)) { if !$0 { page.regular = before; page.publish() } }
        }
        action("installedStickers.movePack") { page, args in page.move(\.regular, .regular, id(args), id(args, 1), args.count > 2 && args[2].isTruthy) }

        source("featuredStickers.packs", load: { $0.loadRegular(); $0.loadTrending() }) { page in
            .record(["ready": .bool(page.trending != nil), "items": .list((page.trending ?? []).map(page.record)), "installedIds": page.installedIds])
        }
        action("featuredStickers.open", open)

        source("archivedStickers.packs", load: { $0.loadRegular(); $0.loadArchived() }) { page in
            guard let archived = page.archived else { return .null }
            return .record(["items": .list(archived.map(page.record)), "installedIds": page.installedIds,
                            "removingIds": .record(LoomRecord(Dictionary(page.removing.map { (String($0), Value.bool(true)) }) { a, _ in a }))])
        }
        action("archivedStickers.open", open)
        action("archivedStickers.remove") { page, args in
            let set = id(args)
            page.removing.insert(set)
            page.publish()
            page.sets.remove(set) { done in
                page.removing.remove(set)
                if done { page.archived?.removeAll { $0.int("id") == set } }
                page.publish()
            }
        }

        source("customEmoji.packs", load: { $0.loadEmoji() }) { page in
            .record(["ready": .bool(page.emoji != nil), "items": .list((page.emoji ?? []).map(page.record))])
        }
        source("customEmoji.suggestion") { .bool($0.settings.string("stickers.suggestEmoji") != "off") }
        action("customEmoji.setSuggestion") { $0.settings.set("stickers.suggestEmoji", $1.first?.isTruthy == true ? "on" : "off"); $0.publish() }
        action("customEmoji.openPack", open)
        action("customEmoji.removePack") { page, args in
            let before = page.emoji
            page.emoji?.removeAll { $0.int("id") == id(args) }
            page.publish()
            page.sets.remove(id(args)) { if !$0 { page.emoji = before; page.publish() } }
        }
        action("customEmoji.movePack") { page, args in page.move(\.emoji, .emoji, id(args), id(args, 1), args.count > 2 && args[2].isTruthy) }
        action("stickerPreview.openBot") { page, _ in page.openStickersBot() }
    }

    public func setQuick(_ key: String) {
        let before = quick
        quick = key
        publish()
        sets.change(TDObject("setDefaultReactionType", ["reaction_type": MessageReactions.type(key)])) { [weak self] done in
            if !done { self?.quick = before; self?.publish() }
        }
    }

    /// Shown at once; taken back when TDLib refuses.
    private func move(_ list: ReferenceWritableKeyPath<StickerSettings, [TDObject]?>, _ kind: StickerSets.Kind, _ id: Int64, _ other: Int64, _ after: Bool) {
        let before = self[keyPath: list]
        guard let moved = StickerSets.moved(before ?? [], id: id, beside: other, after: after) else { return }
        self[keyPath: list] = moved
        publish()
        sets.reorder(kind, moved.compactMap { $0.int("id") }) { [weak self] done in
            guard let self, !done else { return }
            self[keyPath: list] = before
            self.publish()
        }
    }
}

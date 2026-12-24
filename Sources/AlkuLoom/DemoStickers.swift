import AlkuCore
import Foundation
import TDClient

/// Invented sticker sets, custom emoji packs, favourites, recents and GIFs for demo mode, behind the demo's stand-in
/// server: they can be added, removed, archived, reordered and searched as with TDLib, whose updates it sends too.
/// The stickers are simple shapes in tgs files made here, and the few animations bundled with the app.
public final class DemoStickers {
    /// Custom emoji for the demo's messages: "id|emoji" pairs by name.
    public static let star: Int64 = 7_001_001, heart: Int64 = 7_001_002, mono: Int64 = 7_001_301

    private struct Set {
        let id: Int64
        var title: String
        let name: String
        let emoji: Bool
        var installed: Bool, archived: Bool
        var stickers: [[String: Any]]
        /// Made in this run by the demo's own user.
        var owned = false
    }

    private var sets: [Set] = []
    private var favorites: [[String: Any]] = [], recents: [[String: Any]] = [], gifs: [[String: Any]] = []
    private let server: FakeTDServer
    private let directory: URL
    private static var current: DemoStickers?
    /// Set before `install`: no sticker's file is here at the start, and each takes this many seconds to come
    /// (`--slow-stickers`).
    public static var slow: Double?
    /// The files by their ids, and which of `shapes` they show.
    private var files: [Int64: (path: String, shape: Int?)] = [:]

    public static func install(on server: FakeTDServer, account: Account, premium: Bool) {
        let demo = DemoStickers(server)
        demo.answer()
        demo.answerOwned()
        demo.premium = premium
        demo.account = account
        current = demo
        server.on("getStickerOutline") { [weak demo] request in
            demo?.files[request.int("sticker_file_id") ?? 0]?.shape.map { Self.outline($0) } ?? TDObject("error", ["code": 404, "message": "Not Found"])
        }
        answerFiles()
    }

    /// The stickers' own `downloadFile`; again after somebody else answered it for every file.
    public static func answerFiles() {
        guard let demo = current, let slow else { return }
        let mine = { [weak demo] (request: TDObject) in demo?.files[request.int("file_id") ?? 0] != nil }
        demo.server.on("downloadFile", when: mine) { [weak demo] request in
            let id = request.int("file_id") ?? 0
            return TDObject("file", ["id": id, "size": 2000, "local": ["@type": "localFile", "path": demo?.files[id]?.path ?? "", "is_downloading_completed": true] as [String: Any]])
        }
        demo.server.slow("downloadFile", by: slow, when: mine)
    }

    /// The outline TDLib would know of one of `shapes`.
    static func outline(_ shape: Int) -> TDObject {
        func point(_ x: Double, _ y: Double) -> [String: Any] { ["@type": "point", "x": 256 + x, "y": 256 + y] }
        func line(_ x: Double, _ y: Double) -> [String: Any] { ["@type": "vectorPathCommandLine", "end_point": point(x, y)] }
        func curve(_ a: (Double, Double), _ b: (Double, Double), _ p: (Double, Double)) -> [String: Any] {
            ["@type": "vectorPathCommandCubicBezierCurve", "start_control_point": point(a.0, a.1), "end_control_point": point(b.0, b.1), "end_point": point(p.0, p.1)]
        }
        func circle(_ r: Double) -> [[String: Any]] {
            let k = r * 0.5523
            return [curve((k, -r), (r, -k), (r, 0)), curve((r, k), (k, r), (0, r)), curve((-k, r), (-r, k), (-r, 0)), curve((-r, -k), (-k, -r), (0, -r))]
        }
        let commands: [[String: Any]]
        switch shape {
        case 0: commands = (0..<10).map { i in
            let angle = -Double.pi / 2 + Double(i) * .pi / 5, r = i % 2 == 0 ? 200.0 : 95
            return line(r * cos(angle), r * sin(angle))
        }
        case 1: commands = [curve((-40, 170), (-190, 70), (-190, -40)), curve((-190, -150), (-20, -170), (0, -80)), curve((20, -170), (190, -150), (190, -40)), curve((190, 70), (40, 170), (0, 170))]
        case 3: commands = [line(165, -165), line(165, 165), line(-165, 165), line(-165, -165)]
        default: commands = circle(shape == 2 ? 180 : 195)
        }
        return TDObject("outline", ["paths": [["@type": "closedVectorPath", "commands": commands] as [String: Any]]])
    }
    /// A sticker for the demo's gifts, or a one-colour one for their symbols (DemoStars).
    static func sample(_ index: Int, symbol: Bool = false) -> [String: Any]? {
        let list = symbol ? current?.sets.first { $0.id == 9013 }?.stickers : current.map { demo in demo.sets.filter { $0.id == 9002 || $0.id == 9001 }.sorted { $0.id > $1.id }.flatMap(\.stickers) }
        guard let list, !list.isEmpty else { return nil }
        return list[index % list.count]
    }
    private var premium = true
    private weak var account: Account?

    /// The demo's own user is a Premium subscriber (`--no-premium`: is not).
    public static func premium(_ updates: [TDObject], me: Int64) -> [TDObject] {
        guard let demo = current, demo.premium else { return updates }
        return updates.map { update in
            guard update.type == "updateUser", var user = update.object("user")?.fields, update.object("user")?.int("id") == me else { return update }
            user["is_premium"] = true
            return TDObject("updateUser", ["user": user])
        }
    }

    private init(_ server: FakeTDServer) {
        self.server = server
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-demo-stickers")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var file: Int64 = 31_000
        func sticker(_ path: String, _ emoji: String, set: Int64, custom: Int64?, repaint: Bool = false, shape: Int? = nil) -> [String: Any] {
            file += 1
            files[file] = (path, shape)
            let local: [String: Any] = Self.slow == nil ? ["@type": "localFile", "path": path, "is_downloading_completed": true] : ["@type": "localFile", "path": "", "is_downloading_completed": false]
            let type: [String: Any] = custom.map { ["@type": "stickerFullTypeCustomEmoji", "custom_emoji_id": String($0), "needs_repainting": repaint] } ?? ["@type": "stickerFullTypeRegular"]
            return ["@type": "sticker", "id": String(file), "set_id": String(set), "width": 512, "height": 512, "emoji": emoji,
                    "format": ["@type": "stickerFormatTgs"], "full_type": type,
                    "sticker": ["@type": "file", "id": file, "size": 2000, "local": local] as [String: Any]]
        }
        func set(_ id: Int64, _ title: String, emoji: Bool, installed: Bool = true, archived: Bool = false, shapes: [Int], hue: Double, count: Int, repaint: Bool = false) {
            let list = (0..<count).map { index -> [String: Any] in
                let shape = shapes[index % shapes.count]
                let color = repaint ? (1, 1, 1) : Self.color(hue + Double(index) * 0.045)
                return sticker(shapeFile(shape, color, spin: index % 3), Self.shapes[shape].emoji, set: id, custom: emoji ? 7_000_000 + (id - 9000) * 100 + Int64(index) + 1 : nil, repaint: repaint, shape: shape)
            }
            sets.append(Set(id: id, title: title, name: title.replacingOccurrences(of: " ", with: ""), emoji: emoji, installed: installed, archived: archived, stickers: list))
        }
        set(9010, "Candy Shapes", emoji: true, shapes: [0, 1, 2, 3, 4], hue: 0.95, count: 30)
        set(9013, "Ink Icons", emoji: true, shapes: [3, 0, 1, 4], hue: 0, count: 12, repaint: true)
        set(9011, "Neon Garden", emoji: true, shapes: [4, 0], hue: 0.45, count: 18)
        set(9014, "Paper Stars", emoji: true, installed: false, shapes: [0], hue: 0.1, count: 40)
        set(9015, "Tiny Hearts", emoji: true, installed: false, archived: true, shapes: [1], hue: 0.9, count: 16)
        set(9001, "Bouncy Shapes", emoji: false, shapes: [1, 0, 2, 4, 3], hue: 0.55, count: 14)
        var bundled: [[String: Any]] = []
        for (name, emoji) in [("login_airplane", "✈️"), ("keychain", "🔑"), ("pirate_flag", "🏴‍☠️"), ("email_recovery", "✉️"), ("code_note", "📝")] {
            guard let path = Bundle.module.url(forResource: name, withExtension: "tgs", subdirectory: "Mac/Animations")?.path else { continue }
            bundled.append(sticker(path, emoji, set: 9002, custom: nil))
        }
        if !bundled.isEmpty { sets.append(Set(id: 9002, title: "Small Things", name: "SmallThings", emoji: false, installed: true, archived: false, stickers: bundled)) }
        set(9003, "Warm Shapes", emoji: false, installed: false, shapes: [2, 1, 3], hue: 0.02, count: 9)
        set(9004, "Cold Shapes", emoji: false, installed: false, archived: true, shapes: [0, 3], hue: 0.6, count: 7)
        favorites = Array(sets.first { $0.id == 9002 }?.stickers.prefix(2) ?? [])
        recents = Array(sets.first { $0.id == 9001 }?.stickers.dropFirst(4).prefix(6) ?? [])
        gifs = (0..<4).map { index in
            ["@type": "animation", "duration": 3, "width": 320, "height": 180, "file_name": "demo\(index).mp4", "mime_type": "video/mp4",
             "animation": (["@type": "file", "id": 32_000 + index, "size": 90_000] as [String: Any]).merging(ChatHistoryLibrary.demoClip("gif.mp4").map {
                 ["local": ["@type": "localFile", "path": $0, "is_downloading_completed": true] as [String: Any]] } ?? [:]) { $1 },
             "thumbnail": ["@type": "thumbnail", "format": ["@type": "thumbnailFormatPng"], "width": 320, "height": 180,
                           "file": ["@type": "file", "id": 32_100 + index,
                                    "local": ["@type": "localFile", "path": pictureFile(index), "is_downloading_completed": true] as [String: Any]] as [String: Any]] as [String: Any]]
        }
    }

    // MARK: - Answers

    private func info(_ set: Set, full: Bool) -> [String: Any] {
        var fields: [String: Any] = ["@type": full ? "stickerSet" : "stickerSetInfo", "id": String(set.id), "title": set.title, "name": set.name,
                                     "is_owned": set.owned, "is_installed": set.installed, "is_archived": set.archived, "is_official": false,
                                     "sticker_type": ["@type": set.emoji ? "stickerTypeCustomEmoji" : "stickerTypeRegular"]]
        if full { fields["stickers"] = set.stickers } else { fields["size"] = set.stickers.count; fields["covers"] = Array(set.stickers.prefix(5)) }
        return fields
    }
    private func infos(_ list: [Set]) -> TDObject { TDObject("stickerSets", ["total_count": list.count, "sets": list.map { info($0, full: false) }]) }
    private static func isEmoji(_ request: TDObject) -> Bool { request.object("sticker_type")?.type == "stickerTypeCustomEmoji" }
    private static func stickers(_ list: [[String: Any]]) -> TDObject { TDObject("stickers", ["stickers": list]) }
    private static func fileId(_ sticker: [String: Any], _ key: String = "sticker") -> Int64 { TDObject(sticker).object(key)?.int("id") ?? 0 }
    private static let missing = TDObject("error", ["code": 400, "message": "STICKERSET_INVALID"])

    private func answer() {
        let ok = TDObject("ok")
        func on(_ name: String, _ body: @escaping (DemoStickers, TDObject) -> TDObject) {
            server.on(name) { [weak self] request in self.map { body($0, request) } ?? ok }
        }
        func find(_ demo: DemoStickers, _ id: Int64) -> [String: Any]? { demo.sets.flatMap(\.stickers).first { Self.fileId($0) == id } }
        on("getInstalledStickerSets") { demo, r in demo.infos(demo.sets.filter { $0.emoji == Self.isEmoji(r) && $0.installed }) }
        on("getArchivedStickerSets") { demo, r in
            demo.infos((r.int("offset_sticker_set_id") ?? 0) != 0 ? [] : demo.sets.filter { $0.emoji == Self.isEmoji(r) && $0.archived })
        }
        on("getTrendingStickerSets") { demo, r in
            let list = (r.int("offset") ?? 0) > 0 ? [] : demo.sets.filter { $0.emoji == Self.isEmoji(r) && !$0.installed && !$0.archived }
            return TDObject("trendingStickerSets", ["total_count": list.count, "sets": list.map { demo.info($0, full: false) }, "is_premium": false])
        }
        on("getStickerSet") { demo, r in demo.sets.first { $0.id == r.int("set_id") }.map { TDObject(demo.info($0, full: true)) } ?? Self.missing }
        on("searchStickerSet") { demo, r in demo.sets.first { $0.name.lowercased() == r.string("name")?.lowercased() }.map { TDObject(demo.info($0, full: true)) } ?? Self.missing }
        on("searchStickerSets") { demo, r in
            let query = (r.string("query") ?? "").lowercased()
            return demo.infos(demo.sets.filter { $0.emoji == Self.isEmoji(r) && !$0.installed && $0.title.lowercased().contains(query) })
        }
        on("searchStickers") { demo, r in
            let wanted = Swift.Set((r.string("emojis") ?? "").split(separator: " ").map { Entertainment.stripped(String($0)) })
            return Self.stickers(demo.sets.filter { $0.emoji == Self.isEmoji(r) }.flatMap(\.stickers).filter { wanted.contains(Entertainment.stripped($0["emoji"] as? String ?? "")) })
        }
        on("getCustomEmojiStickers") { demo, r in
            let ids = Swift.Set((r.fields["custom_emoji_ids"] as? [Any] ?? []).map { "\($0)" })
            return Self.stickers(demo.sets.flatMap(\.stickers).filter { ids.contains(TDObject($0).object("full_type")?.string("custom_emoji_id") ?? "") })
        }
        on("searchEmojis") { _, r in
            let text = (r.string("text") ?? "").lowercased()
            let words = [("star", "⭐️"), ("star", "🌟"), ("heart", "❤️"), ("heart", "💙"), ("звезда", "⭐️"), ("сердце", "❤️"), ("flower", "🌸"), ("цветок", "🌸")]
            return TDObject("emojiKeywords", ["emoji_keywords": words.filter { $0.0.hasPrefix(text) }.map { ["@type": "emojiKeyword", "keyword": $0.0, "emoji": $0.1] }])
        }
        on("getEmojiCategories") { _, _ in
            let list: [(String, [String])] = [("Love", ["❤️", "😍", "😘", "💙"]), ("Approval", ["👍", "👌", "✅"]), ("Disapproval", ["👎", "🙅"]), ("Cheers", ["🎉", "🥳", "⭐️"]),
                                              ("Laughter", ["😂", "🤣", "😆"]), ("Astonishment", ["😱", "🤯"]), ("Sadness", ["😢", "😭"]), ("Anger", ["😡", "🤬"]), ("Neutral", ["😐", "😑"])]
            return TDObject("emojiCategories", ["categories": list.map { ["@type": "emojiCategory", "name": $0.0, "is_greeting": false,
                                                                          "source": ["@type": "emojiCategorySourceSearch", "emojis": $0.1] as [String: Any]] as [String: Any] }])
        }
        on("changeStickerSet") { demo, r in
            guard let index = demo.sets.firstIndex(where: { $0.id == r.int("set_id") }) else { return Self.missing }
            var set = demo.sets.remove(at: index)
            set.installed = r.bool("is_installed") && !r.bool("is_archived")
            set.archived = r.bool("is_archived")
            demo.sets.insert(set, at: set.installed ? 0 : index)
            demo.pushInstalled(emoji: set.emoji)
            return ok
        }
        on("reorderInstalledStickerSets") { demo, r in
            let ids = (r.fields["sticker_set_ids"] as? [Any] ?? []).compactMap { Int64("\($0)") }
            demo.sets.sort { (ids.firstIndex(of: $0.id) ?? .max) < (ids.firstIndex(of: $1.id) ?? .max) }
            demo.pushInstalled(emoji: Self.isEmoji(r))
            return ok
        }
        on("getFavoriteStickers") { demo, _ in Self.stickers(demo.favorites) }
        on("getRecentStickers") { demo, _ in Self.stickers(demo.recents) }
        on("addFavoriteSticker") { demo, r in
            let id = r.object("sticker")?.int("id") ?? 0
            guard let sticker = find(demo, id) else { return Self.missing }
            demo.favorites.removeAll { Self.fileId($0) == id }
            demo.favorites.insert(sticker, at: 0)
            demo.server.push(TDObject("updateFavoriteStickers", ["sticker_ids": demo.favorites.map { Self.fileId($0) }]))
            return ok
        }
        on("removeFavoriteSticker") { demo, r in
            demo.favorites.removeAll { Self.fileId($0) == r.object("sticker")?.int("id") }
            demo.server.push(TDObject("updateFavoriteStickers", ["sticker_ids": demo.favorites.map { Self.fileId($0) }]))
            return ok
        }
        func recentsChanged(_ demo: DemoStickers) -> TDObject {
            demo.server.push(TDObject("updateRecentStickers", ["is_attached": false, "sticker_ids": demo.recents.map { Self.fileId($0) }]))
            return ok
        }
        on("removeRecentSticker") { demo, r in demo.recents.removeAll { Self.fileId($0) == r.object("sticker")?.int("id") }; return recentsChanged(demo) }
        on("clearRecentStickers") { demo, _ in demo.recents = []; return recentsChanged(demo) }
        on("getSavedAnimations") { demo, _ in TDObject("animations", ["animations": demo.gifs]) }
        func gifsChanged(_ demo: DemoStickers) -> TDObject {
            demo.server.push(TDObject("updateSavedAnimations", ["animation_ids": demo.gifs.map { Self.fileId($0, "animation") }]))
            return ok
        }
        on("removeSavedAnimation") { demo, r in demo.gifs.removeAll { Self.fileId($0, "animation") == r.object("animation")?.int("id") }; return gifsChanged(demo) }
        on("addSavedAnimation") { demo, r in
            let id = r.object("animation")?.int("id") ?? 0
            demo.gifs.removeAll { Self.fileId($0, "animation") == id }
            if let found = demo.found(id: id) { demo.gifs.insert(found, at: 0) }
            return gifsChanged(demo)
        }
        on("searchPublicChat") { _, r in
            guard r.string("username") == "gif" else { return TDObject("error", ["code": 400, "message": "USERNAME_NOT_OCCUPIED"]) }
            return TDObject("chat", ["id": 7_777, "title": "GIF", "type": ["@type": "chatTypePrivate", "user_id": 7_777]])
        }
        on("getInlineQueryResults") { demo, r in
            guard r.int("bot_user_id") == 7_777 else { return r.int("bot_user_id") == 7_700 ? DemoServer.places(r) : Self.missing }
            let results = (0..<5).compactMap { demo.found(id: 32_500 + Int64($0)) }
            return TDObject("inlineQueryResults", ["inline_query_id": "1", "next_offset": "", "results": (r.string("offset") ?? "").isEmpty ? results.enumerated().map {
                ["@type": "inlineQueryResultAnimation", "id": String($0.offset), "title": "", "animation": $0.element] as [String: Any]
            } : []])
        }
    }

    /// Sets of the user's own: made, added to, renamed, reordered and deleted.
    private func answerOwned() {
        let ok = TDObject("ok")
        func on(_ name: String, _ body: @escaping (DemoStickers, TDObject) -> TDObject) {
            server.on(name) { [weak self] request in self.map { body($0, request) } ?? ok }
        }
        /// Changes the set `find` holds for.
        func change(_ demo: DemoStickers, _ find: (Set) -> Bool, _ body: (inout Set) -> Void) -> TDObject {
            guard let index = demo.sets.firstIndex(where: { $0.owned && find($0) }) else { return Self.missing }
            var set = demo.sets[index] // a copy: `body` may look through the sets
            body(&set)
            demo.sets[index] = set
            demo.pushInstalled(emoji: false)
            return ok
        }
        func named(_ request: TDObject) -> (Set) -> Bool { { $0.name == request.string("name") } }
        func holding(_ file: Int64?) -> (Set) -> Bool { { $0.stickers.contains { Self.fileId($0) == file } } }
        on("getOwnedStickerSets") { demo, r in demo.infos((r.int("offset_sticker_set_id") ?? 0) != 0 ? [] : demo.sets.filter(\.owned)) }
        on("getSuggestedStickerSetName") { _, r in TDObject("text", ["text": (r.string("title") ?? "").filter { $0.isASCII && $0.isLetter }]) }
        on("checkStickerSetName") { demo, r in
            let name = r.string("name") ?? ""
            if name.first?.isLetter != true || name.contains("__") { return TDObject("checkStickerSetNameResultNameInvalid") }
            return TDObject(demo.sets.contains { $0.name.lowercased() == name.lowercased() } ? "checkStickerSetNameResultNameOccupied" : "checkStickerSetNameResultOk")
        }
        on("createNewStickerSet") { demo, r in
            let id = (demo.sets.map(\.id).max() ?? 9000) + 1, name = r.string("name") ?? ""
            let set = Set(id: id, title: r.string("title") ?? "", name: name.isEmpty ? "set\(id)" : name, emoji: false, installed: true, archived: false,
                          stickers: r.objects("stickers").compactMap { demo.made($0, set: id) }, owned: true)
            demo.sets.insert(set, at: 0)
            demo.pushInstalled(emoji: false)
            return TDObject(demo.info(set, full: true))
        }
        on("addStickerToSet") { demo, r in change(demo, named(r)) { set in set.stickers += [r.object("sticker").flatMap { demo.made($0, set: set.id) }].compactMap { $0 } } }
        on("replaceStickerInSet") { demo, r in
            change(demo, named(r)) { set in
                guard let index = set.stickers.firstIndex(where: { Self.fileId($0) == r.object("old_sticker")?.int("id") }), let new = r.object("new_sticker").flatMap({ demo.made($0, set: set.id) }) else { return }
                set.stickers[index] = new
            }
        }
        on("setStickerSetTitle") { demo, r in change(demo, named(r)) { $0.title = r.string("title") ?? "" } }
        on("removeStickerFromSet") { demo, r in change(demo, holding(r.object("sticker")?.int("id"))) { set in set.stickers.removeAll { Self.fileId($0) == r.object("sticker")?.int("id") } } }
        on("setStickerPositionInSet") { demo, r in
            change(demo, holding(r.object("sticker")?.int("id"))) { set in
                let from = set.stickers.firstIndex { Self.fileId($0) == r.object("sticker")?.int("id") }!, sticker = set.stickers.remove(at: from)
                set.stickers.insert(sticker, at: min(max(0, Int(r.int("position") ?? 0)), set.stickers.count))
            }
        }
        on("deleteStickerSet") { demo, r in
            demo.sets.removeAll { $0.owned && $0.name == r.string("name") }
            demo.pushInstalled(emoji: false)
            return ok
        }
    }
    private var madeFiles: Int64 = 34_000

    /// A sticker of a `newSticker`: another set's, or a picture, copied because the app deletes its own.
    private func made(_ new: TDObject, set: Int64) -> [String: Any]? {
        guard let input = new.object("sticker") else { return nil }
        madeFiles += 1
        var sticker = sets.flatMap(\.stickers).first { Self.fileId($0) == input.int("id") } ?? ["@type": "sticker", "width": 512, "height": 512, "full_type": ["@type": "stickerFullTypeRegular"]]
        var path = TDObject(sticker).object("sticker")?.object("local")?.string("path") ?? ""
        if let local = input.string("path") {
            path = directory.appendingPathComponent("made-\(madeFiles).webp").path
            try? FileManager.default.removeItem(atPath: path)
            try? FileManager.default.copyItem(atPath: local, toPath: path)
        }
        sticker["id"] = String(madeFiles)
        sticker["set_id"] = String(set)
        sticker["emoji"] = new.string("emojis").flatMap(\.first).map(String.init) ?? ""
        sticker["format"] = new.object("format")?.fields
        sticker["sticker"] = ["@type": "file", "id": madeFiles, "size": 2000, "local": ["@type": "localFile", "path": path, "is_downloading_completed": true] as [String: Any]] as [String: Any]
        return sticker
    }

    private func pushInstalled(emoji: Bool) {
        server.push(TDObject("updateInstalledStickerSets", ["sticker_type": ["@type": emoji ? "stickerTypeCustomEmoji" : "stickerTypeRegular"],
                                                           "sticker_set_ids": sets.filter { $0.emoji == emoji && $0.installed }.map { String($0.id) }]))
    }

    /// A GIF the invented @gif bot finds.
    private func found(id: Int64) -> [String: Any]? {
        guard (32_500..<32_520).contains(id) else { return nil }
        var gif = gifs.first ?? ["@type": "animation", "duration": 3, "width": 320, "height": 180, "file_name": "found.mp4", "mime_type": "video/mp4"]
        gif["animation"] = ["@type": "file", "id": id, "size": 90_000] as [String: Any]
        gif["thumbnail"] = ["@type": "thumbnail", "format": ["@type": "thumbnailFormatPng"], "width": 320, "height": 180,
                            "file": ["@type": "file", "id": id + 100, "local": ["@type": "localFile", "path": pictureFile(Int(id - 32_500) + 4),
                                                                                "is_downloading_completed": true] as [String: Any]] as [String: Any]] as [String: Any]
        return gif
    }

    // MARK: - Files

    static func color(_ hue: Double) -> (Double, Double, Double) {
        let h = (hue - hue.rounded(.down)) * 6
        func part(_ n: Double) -> Double { 1 - 0.75 * max(0, min(1, min((n + h).truncatingRemainder(dividingBy: 6), 4 - (n + h).truncatingRemainder(dividingBy: 6)))) }
        return (part(5), part(3), part(1))
    }

    /// Lottie shapes on a 512-point canvas, and the emoji each stands for.
    private static let shapes: [(name: String, emoji: String)] = [("star", "⭐️"), ("heart", "❤️"), ("circle", "🔵"), ("square", "🟧"), ("flower", "🌸")]

    private func shapeFile(_ shape: Int, _ color: (Double, Double, Double), spin: Int) -> String {
        let hex = [color.0, color.1, color.2].map { String(format: "%02x", Int($0 * 255)) }.joined()
        let url = directory.appendingPathComponent("\(Self.shapes[shape].name)-\(hex)-\(spin).tgs")
        if !FileManager.default.fileExists(atPath: url.path) { try? Self.tgs(shape, color, spin: spin).write(to: url) }
        return url.path
    }

    static func tgs(_ shape: Int, _ color: (Double, Double, Double), spin: Int) -> Data {
        func fixed(_ value: Any) -> [String: Any] { ["a": 0, "k": value] }
        func animated(_ values: [[Double]]) -> [String: Any] {
            let last = values.count - 1
            let keys: [[String: Any]] = values.enumerated().map { index, value in
                index == last ? ["t": index * 30, "s": value]
                    : ["t": index * 30, "s": value, "e": values[index + 1], "i": ["x": 0.6, "y": 1], "o": ["x": 0.4, "y": 0]]
            }
            return ["a": 1, "k": keys]
        }
        func path(_ v: [[Double]], _ i: [[Double]], _ o: [[Double]]) -> [String: Any] {
            ["!ty": "sh", "ks": fixed(["c": true, "v": v, "i": i, "o": o] as [String: Any])]
        }
        var items: [[String: Any]]
        switch shape {
        case 0: items = [["!ty": "sr", "sy": 1, "p": fixed([0, 0]), "r": fixed(0), "pt": fixed(5), "ir": fixed(95), "or": fixed(200), "is": fixed(10), "os": fixed(10)]]
        case 1: items = [path([[0, 170], [-190, -40], [0, -80], [190, -40]], [[40, 0], [0, 80], [-20, -90], [0, -110]], [[-40, 0], [0, -110], [20, -90], [0, 80]])]
        case 2: items = [["!ty": "el", "p": fixed([0, 0]), "s": fixed([360, 360])]]
        case 3: items = [["!ty": "rc", "p": fixed([0, 0]), "s": fixed([330, 330]), "r": fixed(80)]]
        default:
            items = (0..<6).map { index in
                let a = Double(index) * .pi / 3
                return ["!ty": "el", "p": fixed([110 * cos(a), 110 * sin(a)]), "s": fixed([170, 170])]
            }
        }
        items.append(["!ty": "fl", "c": fixed([color.0, color.1, color.2, 1]), "o": fixed(100), "r": 1])
        items.append(["!ty": "tr", "p": fixed([0, 0]), "a": fixed([0, 0]), "s": fixed([100, 100]), "r": fixed(0), "o": fixed(100)])
        let turn: [String: Any] = spin == 1 ? animated([[-12], [12], [-12]]) : fixed(0)
        let size: [String: Any] = spin == 1 ? fixed([100, 100, 100]) : animated([[100, 100, 100], [84, 84, 100], [100, 100, 100]])
        let layer: [String: Any] = ["!ty": 4, "ind": 1, "ip": 0, "op": 60, "st": 0, "sr": 1, "bm": 0, "ks": [
            "o": fixed(100), "r": turn, "p": fixed([256, 256, 0]), "a": fixed([0, 0, 0]), "s": size,
        ] as [String: Any], "shapes": [["!ty": "gr", "it": items] as [String: Any]]]
        let document: [String: Any] = ["v": "5.5.2", "tgs": 1, "fr": 30, "ip": 0, "op": 60, "w": 512, "h": 512, "assets": [Any](), "layers": [layer]]
        // rlottie takes a shape's fields only after its type: "!ty" sorts first and is named "ty" in the file.
        let json = (try? JSONSerialization.data(withJSONObject: document, options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return gzip(Data(json.replacingOccurrences(of: "\"!ty\"", with: "\"ty\"").utf8))
    }

    /// gzip without compression (stored blocks).
    static func gzip(_ data: Data) -> Data {
        var out = Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 255])
        let bytes = [UInt8](data)
        func little(_ value: UInt32, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * UInt32($0))) } }
        var start = 0
        repeat {
            let count = min(65_535, bytes.count - start)
            out.append(start + count >= bytes.count ? 1 : 0)
            out.append(contentsOf: little(UInt32(count), 2) + little(~UInt32(count), 2))
            out.append(contentsOf: bytes[start..<start + count])
            start += count
        } while start < bytes.count
        var crc: UInt32 = ~0
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
        }
        out.append(contentsOf: little(~crc, 4) + little(UInt32(bytes.count), 4))
        return out
    }

    /// A GIF's thumbnail: an uncompressed PNG gradient.
    private func pictureFile(_ index: Int) -> String {
        let url = directory.appendingPathComponent("gif-\(index).png")
        guard !FileManager.default.fileExists(atPath: url.path) else { return url.path }
        let w = 160, h = 90, a = Self.color(Double(index) * 0.17), b = Self.color(Double(index) * 0.17 + 0.2)
        var rows: [UInt8] = []
        for y in 0..<h {
            rows.append(0)
            for x in 0..<w {
                let t = Double(x + y) / Double(w + h)
                for (p, q) in [(a.0, b.0), (a.1, b.1), (a.2, b.2)] { rows.append(UInt8((p + (q - p) * t) * 255)) }
            }
        }
        func big(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)] }
        func crc(_ bytes: [UInt8]) -> UInt32 {
            var crc: UInt32 = ~0
            for byte in bytes { crc ^= UInt32(byte); for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 } }
            return ~crc
        }
        func chunk(_ name: String, _ body: [UInt8]) -> [UInt8] { let all = Array(name.utf8) + body; return big(UInt32(body.count)) + all + big(crc(all)) }
        // The gzip's stored blocks are zlib's too; only the wrapping differs.
        var s1: UInt32 = 1, s2: UInt32 = 0
        for byte in rows { s1 = (s1 + UInt32(byte)) % 65_521; s2 = (s2 + s1) % 65_521 }
        let stored = [UInt8](Self.gzip(Data(rows)).dropFirst(10).dropLast(8))
        let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + chunk("IHDR", big(UInt32(w)) + big(UInt32(h)) + [8, 2, 0, 0, 0])
            + chunk("IDAT", [0x78, 0x01] + stored + big(s2 << 16 | s1)) + chunk("IEND", [])
        try? Data(png).write(to: url)
        return url.path
    }
}

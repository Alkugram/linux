import AlkuCore
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// `stickerPanel` and `gifPanel` for `entertainment.stickers.loom` and `entertainment.gifs.loom`
/// (StickersPanelLoomLibrary.swift, GifPanelLoomLibrary.swift), from TDLib reads: `getFavoriteStickers`,
/// `getRecentStickers`, `getInstalledStickerSets` and `getStickerSet` for each set, `getSavedAnimations`. Stickers
/// play (`CustomEmoji`), and so do GIFs over their thumbnail (`GifCellLayer`). Clicking one
/// sends it through `onSendSticker` / `onSendGif`. Writes the Mac offers from the menus (favourites, removing packs,
/// saving GIFs) are in EntertainmentSets.swift.
extension Entertainment {
    static let cellSize: CGFloat = 60

    func installStickers(into libraries: LoomLibraries) {
        libraries.implementSource("stickerPanel.packs") { [weak self] args, _, emit in
            guard let self, args.first?.isTruthy == true else { return {} }
            emit(self.packsRecord())
            self.wanted { $0.loadStickers() }
            return self.packsEmitters.add(emit)
        }
        libraries.implementSource("stickerPanel.featured") { [weak self] args, _, emit in
            let live = args.first?.isTruthy == true
            emit(.record(["count": .int(0), "loaded": .bool(!live), "unread": .bool(false)]))
            if live { self?.wanted { $0.loadFeatured(emit) } }
            return {}
        }
        libraries.implementSource("stickerPanel.categories") { [weak self] _, _, emit in
            emit(.list([]))
            self?.loadStickerCategories(emit)
            return {}
        }
        libraries.implementSource("stickerPanel.chat") { [weak self] _, _, emit in
            guard let self else { return {} }
            emit(.record(["restriction": .string(self.restriction())]))
            return self.restrictionEmitters.add { value in emit(.record(["restriction": value])) }
        }
        libraries.implementSource("stickerPanel.released") { _, _, emit in emit(.bool(false)); return {} }
        libraries.implementSource("stickerPanel.topSection") { [weak self] args, _, emit in
            emit(.string(self?.topSection(args.first?.asDouble ?? 0) ?? ""))
            return {}
        }
        libraries.implement("stickerPanel.rows") { [weak self] args in
            .list(self?.stickerRows(args.first?.asList ?? [], columns: max(1, args.count > 1 ? args[1].asInt ?? 4 : 4),
                                    lineHeight: args.count > 2 ? args[2] : .int(65)) ?? [])
        }
        libraries.implementAction("stickerPanel.scrollTo") { [weak self] args, call in
            if let self, let section = args.first?.asString { self.onScroll?("stickers", .string("h." + section), 46) }
            call.reply()
        }
        libraries.implementAction("stickerPanel.scrollToTop") { [weak self] _, call in
            self?.scrollUp("stickers")
            call.reply()
        }
        installStickerActions(into: libraries)
    }

    // MARK: - Sticker data

    /// One sticker as the stickers document draws it (StickersPanelLoomLibrary.item).
    func stickerItem(_ sticker: TDObject, section: String) -> Value {
        let id = String(sticker.object("sticker")?.int("id") ?? sticker.int("id") ?? 0)
        let name = "stickerPanel:c:" + section + ":" + id
        media[name] = sticker
        customEmoji.register(name, sticker)
        let w = CGFloat(max(1, sticker.int("width") ?? 512)), h = CGFloat(max(1, sticker.int("height") ?? 512))
        let scale = min(Self.cellSize / w, Self.cellSize / h)
        let premium = Self.isPremium(sticker)
        return .record([
            "id": .string(id), "media": .string(name), "premium": .bool(premium),
            "w": .double(Double(floor(w * scale))), "h": .double(Double(floor(h * scale))),
            "label": .string(sticker.string("emoji") ?? ""), "set": .bool((sticker.int("set_id") ?? 0) != 0),
        ])
    }

    static func isPremium(_ sticker: TDObject) -> Bool { sticker.object("full_type")?.object("premium_animation") != nil }
    static func isPicture(_ sticker: TDObject) -> Bool { sticker.object("format")?.type != "stickerFormatWebm" }

    func packsRecord() -> Value {
        var seen = Set<String>()
        func unique(_ list: [TDObject], _ section: String) -> [Value] {
            list.compactMap { sticker in
                let id = String(sticker.object("sticker")?.int("id") ?? 0)
                guard seen.insert(id).inserted else { return nil }
                return stickerItem(sticker, section: section)
            }
        }
        let saved = unique(favoriteStickers, "saved")
        // The Mac's recents and group stickers leave out the video ones.
        let recent = Array(unique(recentStickers.filter(Self.isPicture), "recent").prefix(20))
        var group: Value = .null
        if let set = groupStickers {
            let all = set.objects("stickers").filter(Self.isPicture)
            group = .record([
                "packId": .string(String(set.int("id") ?? 0)), "title": .string(set.string("title") ?? ""), "avatar": .string(chat.flatMap { avatar?($0) } ?? ""),
                "items": .record(["regular": .list(unique(all.filter { !Self.isPremium($0) }, "specific")), "premium": .list(unique(all.filter(Self.isPremium), "specific"))]),
            ])
        }
        let installed: [Value] = stickerSets.map { set in
            let key = String(set.int("id") ?? 0)
            if let first = StickerSets.ownThumbnail(set) ?? set.objects("stickers").first ?? set.objects("covers").first { customEmoji.register("stickerPanel:t:" + key, first) }
            return .record([
                "packId": .string(key), "title": .string(set.string("title") ?? ""), "shortName": .string(set.string("name") ?? ""),
                // Those for Premium come last.
                "items": .list((set.objects("stickers").filter { !Self.isPremium($0) } + set.objects("stickers").filter(Self.isPremium)).map { stickerItem($0, section: "pack." + key) }),
            ])
        }
        return .record([
            "saved": favoriteStickers.isEmpty ? .null : .list(saved),
            "recent": recentStickers.isEmpty ? .null : .list(recent),
            "group": group, "installed": .list(installed),
            "savedIds": .list(favoriteStickers.map { .string(String($0.object("sticker")?.int("id") ?? 0)) }),
            "favLimit": .int(5), "favPremiumLimit": .int(10),
        ])
    }

    /// The panel's stickers, read once from TDLib.
    func loadStickers() {
        guard loadsFromServer, !stickersRequested else { return }
        guard sets.isReady() else { return afterSignIn { $0.loadStickers() } }
        stickersRequested = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            let client = self.account.client
            if let favorite = try? await client.request(TDObject("getFavoriteStickers")) { self.favoriteStickers = favorite.objects("stickers") }
            if let recent = try? await client.request(TDObject("getRecentStickers", ["is_attached": false])) {
                self.recentStickers = recent.objects("stickers")
            }
            self.publishPacks()
            guard let installed = try? await client.request(TDObject("getInstalledStickerSets", ["sticker_type": ["@type": "stickerTypeRegular"]])) else { return }
            var sets: [TDObject] = []
            let known = Dictionary(self.stickerSets.map { ($0.int("id") ?? 0, $0) }) { a, _ in a }
            let infos = installed.objects("sets").filter { $0.int("id") != nil }
            for start in stride(from: 0, to: infos.count, by: StickerSets.batch) {
                let part = infos[start..<min(start + StickerSets.batch, infos.count)]
                func current(_ info: TDObject) -> TDObject? {
                    known[info.int("id")!].flatMap { $0.objects("stickers").count == Int(info.int("size") ?? 0) ? $0 : nil }
                }
                let loaded = await StickerSets.sets(part.filter { current($0) == nil }.map { $0.int("id")! }, client)
                let byId = Dictionary(loaded.map { ($0.int("id") ?? 0, $0) }) { a, _ in a }
                sets += part.compactMap { current($0) ?? byId[$0.int("id")!] }
                // Draw as the sets come in.
                if sets.count > self.stickerSets.count { self.stickerSets = sets; self.publishPacks() }
            }
            self.stickerSets = sets
            self.publishPacks()
            self.afterReload?()
            self.afterReload = nil
        }
    }

    func publishPacks() {
        packsEmitters.send(packsRecord())
    }

    /// StickersPanelLoomLibrary.rows: a header row per section, then rows of `columns` stickers.
    func stickerRows(_ sections: [Value], columns: Int, lineHeight: Value) -> [Value] {
        var rows: [Value] = []
        var offsets: [(key: String, minY: CGFloat)] = []
        var y: CGFloat = 46
        let line = CGFloat(lineHeight.asDouble ?? 65)
        for case let .record(group) in sections {
            guard let items = group["items"]?.asList, !items.isEmpty, case let .record(header)? = group["header"],
                  let id = header["id"]?.asString else { continue }
            offsets.append((id, y))
            let height = group["height"] ?? .null
            rows.append(.record(["height": height, "id": .string("h." + id), "section": .record(header)]))
            y += CGFloat(height.asDouble ?? 35)
            for start in stride(from: 0, to: items.count, by: columns) {
                let end = start + min(columns, items.count - start)
                rows.append(.record(["cells": .list(Array(items[start..<end])), "height": lineHeight,
                                     "id": .string("l." + id + "." + String(start / columns)), "section": .record(header)]))
                y += line
            }
        }
        stickerRowOffsets = offsets
        return rows
    }

    func topSection(_ offset: Double) -> String {
        let y = CGFloat(offset) + 46 + 1
        return stickerRowOffsets.last(where: { $0.minY <= y })?.key ?? stickerRowOffsets.first?.key ?? ""
    }

    // MARK: - GIFs

    func installGifs(into libraries: LoomLibraries) {
        libraries.implementSource("gifPanel.saved") { [weak self] args, _, emit in
            guard let self, args.first?.isTruthy == true else {
                emit(.record(["items": .list([]), "limit": .int(0), "premiumLimit": .int(0)]))
                return {}
            }
            // Until TDLib answers the document keeps its empty default: an empty list now would turn it to the
            // trending tab for good (its `change` handler), where the Mac has the saved GIFs at hand.
            if self.gifsLoaded || !self.loadsFromServer { emit(self.savedGifsRecord()) }
            self.wanted { $0.loadGifs() }
            return self.savedGifEmitters.add(emit)
        }
        libraries.implementSource("gifPanel.emojis") { _, _, emit in emit(.list([])); return {} }
        libraries.implementSource("gifPanel.restriction") { [weak self] _, _, emit in
            guard let self else { return {} }
            emit(.string(self.restriction()))
            return self.restrictionEmitters.add(emit)
        }
        libraries.implementSource("gifPanel.released") { _, _, emit in emit(.bool(false)); return {} }
        libraries.implement("gifPanel.rows") { [weak self] args in .list(self?.gifRows(args.first?.asList ?? []) ?? []) }
        libraries.implementAction("gifPanel.scrollToTop") { [weak self] _, call in
            self?.scrollUp("gifs")
            call.reply()
        }
        installGifActions(into: libraries)
    }

    func savedGifsRecord() -> Value {
        .record(["items": .list(savedGifs.map { .record(["id": .string(gifId($0)), "file": .bool(true)]) }),
                 "limit": .int(200), "premiumLimit": .int(400)])
    }

    func gifId(_ animation: TDObject) -> String {
        let id = "g" + String(animation.object("animation")?.int("id") ?? 0)
        gifs[id] = animation
        media["gifPanel:" + id] = animation
        return id
    }

    func loadGifs() {
        guard loadsFromServer, !gifsRequested else { return }
        guard sets.isReady() else { return afterSignIn { $0.loadGifs() } }
        gifsRequested = true
        account.client.send(TDObject("getSavedAnimations")) { [weak self] result in
            guard let self else { return }
            self.savedGifs = result.objects("animations")
            self.gifsLoaded = true
            self.savedGifEmitters.send(self.savedGifsRecord())
        }
    }

    /// makeMediaEnties (PrettyGridUtils.swift) as the GIF panel calls it, for 350 × 100: rows of floor(350 / 100) = 3
    /// cells, each floor(350 / 3) wide and 100 high; a last row of one GIF joins the row before when that is short.
    func gifRows(_ items: [Value]) -> [Value] {
        let width: CGFloat = 350, height: CGFloat = 100
        let perRow = Int(floor(width / 100))
        let cell = floor(width / CGFloat(perRow))
        let ids: [String] = items.compactMap { item in
            guard case let .record(fields) = item, let id = fields["id"]?.asString, gifs[id] != nil else { return nil }
            return id
        }
        var fitted: [[(String, CGFloat)]] = stride(from: 0, to: ids.count, by: perRow).map { start in
            ids[start..<min(ids.count, start + perRow)].map { ($0, cell) }
        }
        if fitted.count >= 2, fitted[fitted.count - 1].count == 1 {
            let before = fitted[fitted.count - 2].reduce(0) { $0 + $1.1 }
            if before < width - 50 {
                let last = fitted.removeLast()
                fitted[fitted.count - 1].append((last[0].0, width - before))
            }
        }
        var rowIds: [String] = []
        let rows: [Value] = fitted.map { row in
            var cells: [Value] = []
            var start: CGFloat = 0
            for (id, w) in row {
                let x = start.rounded(), end = (start + w).rounded()
                cells.append(.record(["id": .string(id), "media": .string("gifPanel:" + id), "x": .double(Double(x)),
                                      "width": .double(Double(end - x)), "file": .bool(true)]))
                start += w
            }
            let first = row.first?.0 ?? ""
            rowIds.append(first)
            return .record(["id": .string(first), "height": .double(Double(height)), "total": .double(Double(start)), "cells": .list(cells)])
        }
        gifRowIds = rowIds
        return rows
    }

    // MARK: - Pictures

    /// The still picture for a `stickerPanel:` or `gifPanel:` media name, once its file is on disk (asks TDLib for it,
    /// a read, otherwise; `onPicture` is told when it arrives).
    func picture(_ name: String) -> LoomCGImage? {
        if let image = pictures[name] { return image }
        // A search category's icon.
        if name.hasPrefix("stickerPanel:g:") { return stickerCategories.first { name.hasSuffix(":g:" + $0.id) }.flatMap { icon?($0.icon) } }
        guard let object = media[name] else { return nil }
        // A webp sticker is its own picture; others (tgs, webm, GIFs) show their thumbnail when that is an image.
        var file: TDObject?
        if object.object("format")?.type == "stickerFormatWebp" { file = object.object("sticker") }
        if file == nil, let thumbnail = object.object("thumbnail") {
            switch thumbnail.object("format")?.type {
            case "thumbnailFormatJpeg", "thumbnailFormatPng", "thumbnailFormatWebp", "thumbnailFormatGif": file = thumbnail.object("file")
            default: break
            }
        }
        if let file, let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"),
           let image = Self.decode(path) {
            pictures[name] = image
            return image
        }
        if let file, let id = file.int("id") {
            if let path = downloaded[id] {
                if let image = Self.decode(path) { pictures[name] = image; return image }
                return nil
            }
            guard loadsFromServer, pictureRequests.insert(id).inserted else { return nil }
            account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 1, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] result in
                guard let self, let local = result.object("local"), local.bool("is_downloading_completed"), let path = local.string("path") else { return }
                self.downloaded[id] = path
                self.onPicture?(name)
            }
            return nil
        }
        // No picture: the minithumbnail, blurred and tiny.
        if let mini = object.object("minithumbnail"), let data = mini.string("data").flatMap({ Data(base64Encoded: $0) }),
           let image = ChatHistoryLibrary.decodePicture([UInt8](data)) {
            pictures[name] = image
            return image
        }
        return nil
    }

    /// The GIF's own file, asked for when its cell comes on screen (GIFContainerView fetches it then).
    func gifFile(_ name: String, done: @escaping (String) -> Void) {
        guard let file = media[name]?.object("animation"), let id = file.int("id") else { return }
        if let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path") { return done(path) }
        if let path = downloaded[id] { return done(path) }
        guard loadsFromServer else { return }
        gifWaits[id, default: []].append(done)
        guard pictureRequests.insert(id).inserted else { return }
        account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 1, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] result in
            guard let self else { return }
            let waits = self.gifWaits.removeValue(forKey: id) ?? []
            guard let local = result.object("local"), local.bool("is_downloading_completed"), let path = local.string("path") else { self.pictureRequests.remove(id); return }
            self.downloaded[id] = path
            for done in waits { done(path) }
        }
    }

    static func decode(_ path: String) -> LoomCGImage? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return ChatHistoryLibrary.decodePicture([UInt8](data))
    }
}

/// A GIF of the panel: its thumbnail, and over it the GIF itself while the cell is on screen (the Mac's GifPanelCell).
final class GifCellLayer: LoomHostedLayer {
    let layer = LoomCALayer()
    private let still: StillMediaLayer
    let motion = AnimatedMediaLayer { _ in Lockdown.rule(.automaticMedia) == .allow && PowerSaving.allows("gif") }
    private let file: (String, @escaping (String) -> Void) -> Void
    private var name = "", asked = "", size = CGSize.zero, scale: CGFloat = 1
    private var playable = false

    init(picture: @escaping (String) -> LoomCGImage?, file: @escaping (String, @escaping (String) -> Void) -> Void, remember: (StillMediaLayer) -> Void) {
        still = StillMediaLayer(picture: picture)
        self.file = file
        layer.masksToBounds = true
        layer.addSublayer(still.layer)
        layer.addSublayer(motion.layer)
        remember(still)
    }

    var playsMedia: Bool { true }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        still.update(element, size: size, scale: scale, space: space, theme: theme)
        (self.size, self.scale) = (size, scale)
        for part in [still.layer, motion.layer] { part.frame = CGRect(origin: .zero, size: size) }
        if element.style.image != name {
            name = element.style.image
            asked = ""
            motion.setPlayable(false)
            motion.layer.isHidden = true
        }
        if playable { ask() }
    }

    func setPlayable(_ playable: Bool) {
        self.playable = playable
        if playable { ask() }
        motion.setPlayable(playable && !motion.layer.isHidden)
    }

    private func ask() {
        guard asked != name, Lockdown.rule(.automaticMedia) == .allow, PowerSaving.allows("gif") else { return }
        asked = name
        file(name) { [weak self, name] path in
            guard let self, self.name == name else { return }
            self.motion.show("anim:gif:" + path, size: self.size, scale: self.scale)
            self.motion.layer.isHidden = false
            self.motion.setPlayable(self.playable)
        }
    }
}

/// A `Media("stickerPanel:…")` / `Media("gifPanel:…")` slot drawn as a still picture.
public final class StillMediaLayer: LoomHostedLayer {
    public let layer = LoomCALayer()
    let picture: (String) -> LoomCGImage?
    public private(set) var name = ""

    init(picture: @escaping (String) -> LoomCGImage?) {
        self.picture = picture
        layer.contentsGravity = .resizeAspect
    }

    public func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        name = element.style.image
        layer.contentsScale = scale
        // GIFs fill their cell (cropped), stickers fit in theirs.
        layer.contentsGravity = name.hasPrefix("gifPanel:") ? .resizeAspectFill : .resizeAspect
        layer.masksToBounds = name.hasPrefix("gifPanel:")
        refresh()
    }

    func refresh() {
        layer.contents = picture(name)
    }
}

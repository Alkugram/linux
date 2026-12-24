import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The window of a sticker set or custom emoji pack, or of several at once (the Mac's `stickers.set.loom` with its
/// `stickerPreview` library; StickerPackPreviewLoomLibrary there): shows the set, adds, archives and sends from it.
public final class StickerSetWindow {
    public enum Source: Equatable {
        case id(Int64)
        /// The name in a t.me/addstickers or t.me/addemoji link.
        case name(String)
    }

    let sets: StickerSets
    let modals: ModalHost
    let strings: Strings
    let isPremium: () -> Bool

    // What the window asks of the app.
    /// Whether the open chat takes stickers.
    public var canSend: () -> Bool = { false }
    public var send: (TDObject, Entertainment.SendWay) -> Void = { _, _ in }
    /// Puts a custom emoji into the composer.
    public var insertEmoji: (Int64, String) -> Void = { _, _ in }
    public var share: (_ links: String) -> Void = { _ in }
    public var openStickersBot: () -> Void = {}
    /// Makes stickers for the user's own sets; without it the window offers none.
    public var maker: StickerMaker?
    /// Asks for one of the stickers the user has.
    public var pickSticker: (@escaping (TDObject) -> Void) -> Void = { _ in }
    /// Something needs Telegram Premium: a "stickers" or "emoji" feature.
    public var premium: (_ kind: String) -> Void = { _ in }

    public init(sets: StickerSets, modals: ModalHost, strings: Strings, isPremium: @escaping () -> Bool) {
        self.sets = sets
        self.modals = modals
        self.strings = strings
        self.isPremium = isPremium
    }

    /// Opens the window; a set that does not exist gets the Mac's notice instead.
    public func open(_ sources: [Source]) {
        guard !sources.isEmpty else { return }
        read(sources) { [weak self] found in
            guard let self else { return }
            guard let first = found.first else { return self.modals.toast(self.strings("StickerSet.DontExist")) }
            self.show(sources, found, emoji: StickerSets.Kind(first.object("sticker_type")) == .emoji)
        }
    }

    private func read(_ sources: [Source], done: @escaping ([TDObject]) -> Void) {
        let client = sets.account.client
        Task { @MainActor in
            var found: [TDObject] = []
            for source in sources {
                let request: TDObject
                switch source {
                case let .id(id): request = TDObject("getStickerSet", ["set_id": String(id)])
                case let .name(name): request = TDObject("searchStickerSet", ["name": name, "ignore_cache": false])
                }
                if let set = try? await client.request(request), set.type == "stickerSet", !found.contains(where: { $0.int("id") == set.int("id") }) { found.append(set) }
            }
            done(found)
        }
    }

    private func show(_ sources: [Source], _ found: [TDObject], emoji: Bool) {
        var found = found
        var files: [String: TDObject] = [:]
        func record() -> Value {
            files = [:]
            return .record(["status": .string(found.isEmpty ? "missing" : "loaded"), "packs": .list(found.map { pack($0, emoji: emoji, &files) })])
        }
        func set(_ value: Value) -> TDObject? { found.first { String($0.int("id") ?? 0) == value.text } }
        func file(_ pack: Value, _ id: Value) -> TDObject? { files[pack.text + "/" + id.text] }
        modals.open("stickers.set", state: ["emoji": .bool(emoji), "linkPrefix": .string("https://t.me/"), "limit": .int(maker == nil ? 0 : StickerMaker.limit)],
                            libraries: ["account", "stickerPreview"], implement: { [self] libraries in
            libraries.implementSource("account.isPremium") { [isPremium] _, _, emit in emit(.bool(isPremium())); return {} }
            libraries.implementSource("stickerPreview.packs") { [weak self] args, _, emit in
                emit(record())
                // A new revision: something in the set changed.
                if (args.first?.asInt ?? 0) > 0 { self?.read(sources) { found = $0; emit(record()) } }
                return {}
            }
            libraries.implementSource("stickerPreview.chat") { [weak self] _, _, emit in
                let can = self?.canSend() == true
                emit(.record(["canSend": .bool(can), "canSchedule": .bool(can)]))
                return {}
            }
            func action(_ name: String, _ body: @escaping (StickerSetWindow, [Value], LoomCall) -> Void) {
                libraries.implementAction("stickerPreview." + name) { [weak self] args, call in
                    if let self { body(self, args, call) }
                    call.reply()
                }
            }
            action("install") { window, args, _ in
                // The last one added comes first in the list: keep the order of the window.
                for id in (args.first?.asList ?? []).reversed() { if let id = Int64(id.text) { window.sets.install(id) } }
            }
            // An emoji pack cannot be archived: it is removed, as on the Mac.
            action("archive") { window, args, _ in
                guard let id = args.first.flatMap({ Int64($0.text) }) else { return }
                if emoji { window.sets.remove(id) } else { window.sets.archive(id) }
            }
            action("send") { window, args, call in
                guard args.count >= 5 else { return }
                let sticker = file(args[1], args[2])
                let ok = sticker != nil && window.canSend() && (window.isPremium() || !Self.isPremium(sticker!))
                if ok, let sticker { window.send(sticker, .init(silent: args[3].isTruthy, scheduled: args[4].isTruthy)) }
                call.send(args[0].text, [.bool(ok)])
            }
            action("insertEmoji") { window, args, call in
                guard args.count >= 3 else { return }
                let sticker = file(args[1], args[2]), id = sticker.flatMap(CustomEmoji.id)
                if let id { window.insertEmoji(id, sticker?.string("emoji") ?? "") }
                call.send(args[0].text, [.bool(id != nil)])
            }
            action("share") { window, args, _ in if let links = args.first?.text { window.share(links) } }
            action("openBot") { window, _, _ in window.openStickersBot() }
            action("premium") { window, args, _ in window.premium(args.first?.text ?? "") }
            action("peek") { _, _, _ in MediaPeek.shared.onPeek?() }
            // The user's own sets.
            action("rename") { window, args, call in
                guard args.count >= 3, let pack = set(args[1]) else { return }
                Task { @MainActor in
                    guard let title = await window.modals.input(title: window.strings("StickerPack.PreviewModalController.EditName"), value: args[2].text, limit: 64),
                          !title.isEmpty, title != args[2].text else { return }
                    window.sets.change(TDObject("setStickerSetTitle", ["name": pack.string("name") ?? "", "title": title])) { if $0 { call.send(args[0].text, [.string(title)]) } }
                }
            }
            action("deletePack") { window, args, _ in
                if let name = args.first.flatMap(set)?.string("name") { window.sets.change(TDObject("deleteStickerSet", ["name": name])) }
            }
            action("deleteFile") { window, args, call in
                guard args.count >= 3, let sticker = file(args[1], args[2]) else { return }
                window.sets.change(TDObject("removeStickerFromSet", ["sticker": StickerSets.file(sticker)])) { call.send(args[0].text, [.bool($0)]) }
            }
            action("reorder") { window, args, _ in
                guard args.count >= 3, let sticker = file(args[0], args[1]), let index = args[2].asInt else { return }
                window.sets.change(TDObject("setStickerPositionInSet", ["sticker": StickerSets.file(sticker), "position": index]))
            }
            action("editFile") { window, args, call in
                guard args.count >= 4, let maker = window.maker, let pack = set(args[1]) else { return }
                let event = args[0].text, operation = args[2].text, name = pack.string("name") ?? ""
                func finish(_ sticker: [String: Any], replacing old: TDObject? = nil, after: @escaping () -> Void = {}) {
                    maker.add(sticker, to: name, replacing: old) { done in
                        after()
                        call.send(event, [.string(operation), .bool(done)])
                    }
                }
                switch operation {
                case "replace":
                    guard let old = file(args[1], args[3]) else { return }
                    maker.make(emojis: [old.string("emoji") ?? ""].filter { !$0.isEmpty }) { made in finish(made.newSticker, replacing: old) { StickerMaker.discard(made.path) } }
                case _ where pack.objects("stickers").count >= StickerMaker.limit: window.modals.toast(window.strings("StickerPack.Editing.SetFull"))
                case "create": maker.make { made in finish(made.newSticker) { StickerMaker.discard(made.path) } }
                case "existing": window.pickSticker { finish(StickerMaker.newSticker($0)) }
                default: break
                }
            }
        }, done: { _ in })
    }

    static func isPremium(_ sticker: TDObject) -> Bool { sticker.object("full_type")?.object("premium_animation") != nil }

    private func pack(_ set: TDObject, emoji: Bool, _ files: inout [String: TDObject]) -> Value {
        let id = String(set.int("id") ?? 0)
        var stickers: [Value] = []
        for sticker in set.objects("stickers") {
            let key = String(sticker.object("sticker")?.int("id") ?? 0)
            guard files[id + "/" + key] == nil else { continue }
            files[id + "/" + key] = sticker
            let w = Double(max(1, sticker.int("width") ?? 512)), h = Double(max(1, sticker.int("height") ?? 512))
            func fitted(_ side: Double) -> (Double, Double) { let s = min(side / w, side / h); return ((w * s).rounded(.down), (h * s).rounded(.down)) }
            let small = fitted(60), large = fitted(350 / 2.2)
            let media = emoji ? CustomEmoji.id(of: sticker).map { CustomEmoji.media($0, alt: sticker.string("emoji") ?? "") } ?? "" : sets.customEmoji.sticker(sticker)
            var effect = "", effectSize = (0.0, 0.0)
            if let animation = sticker.object("full_type")?.object("premium_animation") {
                // The effect that plays round a Premium sticker is a file of its own.
                var fields = sticker.fields
                fields["sticker"] = animation.fields
                fields["format"] = ["@type": "stickerFormatTgs"]
                effect = sets.customEmoji.sticker(TDObject(fields))
                effectSize = fitted(350 / 2.2 * 1.5)
            }
            stickers.append(.record([
                "id": .string(key), "media": .string(media), "preview": .string(media), "effect": .string(effect), "label": .string(sticker.string("emoji") ?? ""),
                "premium": .bool(Self.isPremium(sticker)), "mask": .bool(sticker.object("full_type")?.type == "stickerFullTypeMask"),
                "width": .double(small.0), "height": .double(small.1), "previewWidth": .double(large.0), "previewHeight": .double(large.1),
                "effectWidth": .double(effectSize.0), "effectHeight": .double(effectSize.1),
            ]))
        }
        if emoji { sets.customEmoji.adopt(set.objects("stickers")) }
        return .record(["id": .string(id), "title": .string(set.string("title") ?? ""), "name": .string(set.string("name") ?? ""),
                        "installed": .bool(set.bool("is_installed") && !set.bool("is_archived")), "own": .bool(set.bool("is_owned")), "files": .list(stickers)])
    }
}

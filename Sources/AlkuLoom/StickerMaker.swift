import AlkuCore
import CAlkuMedia
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import TDClient

/// Makes stickers from pictures (the Mac's StickerPackEditing.swift): the picture is cropped in the photo editor, gets
/// its emoji, and is sent or goes into a new set or one of the user's own. The Mac also adds a new picture to the
/// favourites; TDLib takes only stickers that were sent or are in a set.
public final class StickerMaker {
    /// The most stickers a set takes, and what a sticker without emoji stands for (StickerPackEditing.swift).
    public static let limit = 120, defaultEmoji = "🫥"

    /// A finished sticker: a WebP of ours whose longer side is 512.
    public struct Made: Equatable {
        public let path: String
        public let width: Int, height: Int
        public var emojis: [String] = []
        var emoji: String { emojis.isEmpty ? StickerMaker.defaultEmoji : emojis.joined() }

        var newSticker: [String: Any] {
            StickerMaker.newSticker(["@type": "inputFileLocal", "path": path], format: ["@type": "stickerFormatWebp"], emoji: emoji)
        }
        /// The message that sends it.
        public var content: [String: Any] {
            ["@type": "inputMessageSticker", "emoji": emojis.first ?? "",
             "sticker": ["@type": "inputSticker", "sticker": ["@type": "inputFileLocal", "path": path] as [String: Any], "width": width, "height": height] as [String: Any]]
        }
    }

    let sets: StickerSets
    let modals: ModalHost
    let strings: Strings
    /// Asks for a picture file.
    public var choose: (@escaping (String) -> Void) -> Void = { _ in }
    public var editors: () -> PhotoEditors? = { nil }
    /// The emoji panel over a button of the window.
    public var openEmoji: (_ view: LoomView, _ button: String, _ insert: @escaping (String) -> Void) -> Void = { _, _, _ in }
    public var closeEmoji: () -> Void = {}
    public var canSend: () -> Bool = { false }
    public var send: ([String: Any]) -> Void = { _ in }
    public var openSet: (Int64) -> Void = { _ in }

    public init(sets: StickerSets, modals: ModalHost, strings: Strings) {
        self.sets = sets
        self.modals = modals
        self.strings = strings
    }

    static func newSticker(_ file: [String: Any], format: [String: Any], emoji: String) -> [String: Any] {
        ["@type": "newSticker", "sticker": file, "format": format, "emojis": emoji, "mask_position": NSNull(), "keywords": [String]()]
    }

    /// A sticker of another set for one of the user's.
    static func newSticker(_ sticker: TDObject) -> [String: Any] {
        let emoji = sticker.string("emoji") ?? ""
        return newSticker(StickerSets.file(sticker), format: sticker.object("format")?.fields ?? ["@type": "stickerFormatWebp"], emoji: emoji.isEmpty ? defaultEmoji : emoji)
    }

    // MARK: - Picture

    /// The size of a sticker from a picture: the longer side becomes 512.
    static func size(_ width: Int, _ height: Int) -> (Int, Int) {
        let scale = 512 / Double(max(1, width, height))
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }

    /// Pixels at a new size: each one the mean of those it covers, or smoothed when it grows.
    static func scaled(_ picture: PhotoPicture, _ w: Int, _ h: Int) -> [UInt8]? {
        if w >= picture.width {
            guard let canvas = Canvas(width: w, height: h) else { return nil }
            canvas.clear(Color(r: 0, g: 0, b: 0, a: 0))
            canvas.drawBitmap(picture.bitmap, Matrix(Double(w) / Double(picture.width), 0, 0, Double(h) / Double(picture.height), 0, 0), alpha: 1, smooth: true)
            return canvas.pixels()
        }
        var out = [UInt8](repeating: 0, count: w * h * 4)
        picture.pixels.withUnsafeBufferPointer { from in
            for y in 0..<h {
                let top = y * picture.height / h, bottom = max(top + 1, (y + 1) * picture.height / h)
                for x in 0..<w {
                    let left = x * picture.width / w, right = max(left + 1, (x + 1) * picture.width / w)
                    var sum = (0, 0, 0, 0)
                    for row in top..<bottom {
                        var at = (row * picture.width + left) * 4
                        for _ in left..<right {
                            sum.0 += Int(from[at]); sum.1 += Int(from[at + 1]); sum.2 += Int(from[at + 2]); sum.3 += Int(from[at + 3])
                            at += 4
                        }
                    }
                    let n = (bottom - top) * (right - left), to = (y * w + x) * 4
                    out[to] = UInt8((sum.0 + n / 2) / n); out[to + 1] = UInt8((sum.1 + n / 2) / n)
                    out[to + 2] = UInt8((sum.2 + n / 2) / n); out[to + 3] = UInt8((sum.3 + n / 2) / n)
                }
            }
        }
        return out
    }

    enum Failure: Error { case picture, encoder }

    /// Writes the edited picture as a sticker, at most the 512 KB Telegram takes.
    static func write(_ picture: PhotoPicture, _ edit: PhotoEdit) throws -> Made {
        guard let shown = edit.render(picture) else { throw Failure.picture }
        let (w, h) = size(shown.width, shown.height)
        guard let pixels = scaled(shown, w, h) else { throw Failure.picture }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-stickers")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("\(UUID().uuidString).webp").path
        for quality: Int32 in [90, 75, 50, 25] {
            switch am_write_webp(path, pixels, Int32(w), Int32(h), quality) {
            case 0: break
            case -2: throw Failure.encoder
            default: throw Failure.picture
            }
            let bytes = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
            if bytes <= 512 * 1024 { return Made(path: path, width: w, height: h) }
        }
        discard(path)
        throw Failure.picture
    }

    static func discard(_ path: String) { try? FileManager.default.removeItem(atPath: path) }

    // MARK: - Windows

    /// Asks for a picture and makes a sticker of it; `done` gets it when Done is pressed.
    public func make(emojis: [String] = [], done: @escaping (Made) -> Void) {
        picture { [weak self] in self?.show($0, emojis: emojis, chooses: false, done: done) }
    }

    /// The panel's Create Sticker: Done offers where it goes.
    public func create() {
        Task { @MainActor [self] in
            // Read ahead, as the Mac does; the window opens long after.
            let own = await owned()
            picture { self.show($0, emojis: [], chooses: true, sets: own) { _ in } }
        }
    }

    /// The user's own sets for ordinary stickers.
    @MainActor
    func owned() async -> [TDObject] {
        var found: [TDObject] = []
        while let page = try? await sets.account.client.request(TDObject("getOwnedStickerSets", ["offset_sticker_set_id": String(found.last?.int("id") ?? 0), "limit": 100])) {
            let new = page.objects("sets").filter { set in !found.contains { $0.int("id") == set.int("id") } }
            found += new
            if new.count < 100 { break }
        }
        return found.filter { StickerSets.Kind($0.object("sticker_type")) == .regular }
    }

    private func picture(_ done: @escaping (Made) -> Void) {
        choose { [weak self] path in self?.edit(path, done) }
    }

    /// The photo editor for a file, then the sticker of what it kept.
    public func edit(_ path: String, _ done: @escaping (Made) -> Void) {
        editors()?.open(path) { [weak self] result in
            guard let result else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let made = Result { try Self.write(result.picture, result.edit) }
                DispatchQueue.main.async {
                    guard let self else { return }
                    switch made {
                    case let .success(made): done(made)
                    case .failure(Failure.encoder): self.modals.toast(self.strings("AlkuGram.Sticker.NoWebP"))
                    case .failure: self.modals.toast(self.strings("AlkuGram.Sticker.Failed"))
                    }
                    LoomTransaction.flush()
                }
            }
        }
    }

    private static var previews: Int64 = 0
    func show(_ made: Made, emojis: [String], chooses: Bool, sets own: [TDObject] = [], done: @escaping (Made) -> Void) {
        var emojis = emojis, kept = false
        func result() -> Made { var made = made; made.emojis = emojis; return made }
        // Drawn as any sticker; the file is on this computer only, so its id is one TDLib never gives.
        Self.previews -= 1
        let preview = sets.customEmoji.sticker(TDObject("sticker", [
            "width": made.width, "height": made.height, "format": ["@type": "stickerFormatWebp"], "full_type": ["@type": "stickerFullTypeRegular"],
            "sticker": ["@type": "file", "id": Self.previews, "local": ["@type": "localFile", "path": made.path, "is_downloading_completed": true] as [String: Any]] as [String: Any],
        ]))
        let scale = 220 / Double(max(made.width, made.height))
        let modal = modals.open("alkugram.sticker.make", title: strings("Stickers.ViewController.CreateSticker"), button: strings("Modal.Done"), state: [
            "media": .string(preview), "mw": .double((Double(made.width) * scale).rounded()), "mh": .double((Double(made.height) * scale).rounded()),
            "emojis": .list(emojis.map(Value.string)), "chooses": .bool(chooses), "sends": .bool(chooses && canSend()),
            "sets": .list(own.map { .record(["id": .string(String($0.int("id") ?? 0)), "title": .string($0.string("title") ?? "")]) }),
        ]) { [weak self] value in
            self?.closeEmoji()
            if value?.isTruthy == true { kept = true; done(result()) }
            if !kept { Self.discard(made.path) }
        }
        func show() { modal?.view.runtime.set("emojis", .list(emojis.map(Value.string))) }
        modal?.onEmit = { [weak self, weak modal] name, args in
            guard let self, let modal else { return }
            switch name {
            case "emoji":
                self.openEmoji(modal.view, "emojiButton") { text in
                    // Eight fit the row; Telegram takes twenty.
                    if !emojis.contains(text), emojis.count < 8 { emojis.append(text); show() }
                }
            case "removeEmoji":
                emojis.removeAll { $0 == args.first?.text }
                show()
            case "goes":
                let what = args.first?.text ?? ""
                if what == "send" {
                    kept = true // TDLib reads the file after this
                    self.send(result().content)
                    modal.finish(nil)
                } else if what == "new" {
                    Task { @MainActor in if await self.newSet(result(), over: modal) { modal.finish(nil) } }
                } else if let id = what.hasPrefix("set:") ? Int64(what.dropFirst(4)) : nil, let set = own.first(where: { $0.int("id") == id }) {
                    guard set.int("size") ?? 0 < Self.limit else { self.modals.toast(self.strings("StickerPack.Editing.SetFull")); return }
                    modal.isLoading = true
                    self.add(result().newSticker, to: set.string("name") ?? "") { [weak modal] added in
                        modal?.isLoading = false
                        guard added else { return }
                        modal?.finish(nil)
                        self.added(to: id, set.string("title") ?? "")
                    }
                }
            default: break
            }
            LoomTransaction.flush()
        }
    }

    // MARK: - Sets

    private func added(to id: Int64, _ title: String) {
        openSet(id)
        modals.toast(strings("StickerPack.Editing.StickerAdded").replacingOccurrences(of: "%1$@", with: title).replacingOccurrences(of: "%@", with: title))
    }

    /// Asks for a name and a link and makes a set with the sticker; false when given up.
    @MainActor
    func newSet(_ made: Made, over modal: Modal? = nil) async -> Bool {
        var form = ModalForm(title: strings("StickerPack.Editing.NewSet"), sections: [
            .init(footer: strings("StickerPack.Editing.NewSetText"), rows: [.text("title", placeholder: strings("StickerPack.Editing.NamePlaceholder"), limit: 64)]),
            .init(footer: strings("AlkuGram.Sticker.Link.Info"), rows: [.text("name", placeholder: strings("AlkuGram.Sticker.Link"), limit: 64, allow: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_")]),
        ])
        var created: TDObject?
        form.check = { [self] values in
            let title = values.text("title").trimmingCharacters(in: .whitespacesAndNewlines), name = values.text("name")
            guard !title.isEmpty else { return .init("title") }
            let client = sets.account.client
            if !name.isEmpty {
                switch try? await client.request(TDObject("checkStickerSetName", ["name": name])).type {
                case "checkStickerSetNameResultNameInvalid": return .init("name", strings("AlkuGram.Sticker.Link.Invalid"))
                case "checkStickerSetNameResultNameOccupied": return .init("name", strings("AlkuGram.Sticker.Link.Taken"))
                default: break // the server's own answer to the set decides
                }
            }
            do {
                created = try await client.request(Self.creation(title: title, name: name, made.newSticker))
                return nil
            } catch {
                let message = (error as? TDError)?.message ?? ""
                return .init(message.contains("SHORT") || message.contains("name") ? "name" : "title", message.isEmpty ? strings("UnknownError") : message)
            }
        }
        guard await modals.form(form) != nil, let created else { return false }
        modal?.finish(nil)
        added(to: created.int("id") ?? 0, created.string("title") ?? "")
        return true
    }

    static func creation(title: String, name: String, _ sticker: [String: Any]) -> TDObject {
        TDObject("createNewStickerSet", ["user_id": 0, "title": title, "name": name, "sticker_type": StickerSets.Kind.regular.td, "needs_repainting": false, "stickers": [sticker], "source": ""])
    }

    /// Into the set with this name; `nil`: at its end, else in place of a sticker of it.
    func add(_ sticker: [String: Any], to name: String, replacing old: TDObject? = nil, _ done: @escaping (Bool) -> Void) {
        var fields: [String: Any] = ["user_id": 0, "name": name]
        if let old {
            fields["old_sticker"] = StickerSets.file(old)
            fields["new_sticker"] = sticker
        } else {
            fields["sticker"] = sticker
        }
        sets.change(TDObject(old == nil ? "addStickerToSet" : "replaceStickerInSet", fields), done)
    }
}

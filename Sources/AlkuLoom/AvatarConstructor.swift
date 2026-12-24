import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// A photo made of an emoji, a sticker or a monogram (the Mac's AvatarConstructorController: its avatar.constructor.loom, run
/// as it is, over the `avatarConstructor` library). The user's own photo, a group's and a channel's are made alike.
public final class AvatarConstructor {
    private let account: Account, emoji: CustomEmoji, modals: ModalHost, strings: Strings
    public var palette: Palette
    public var scale = 2.0
    public var onPremium: () -> Void = {}
    /// Set up as the sidebar's panel is, by the host.
    public var prepare: (Entertainment) -> Void = { _ in }
    /// The open window, for checks.
    public private(set) weak var modal: Modal?
    private var session: Session?

    public init(account: Account, emoji: CustomEmoji, modals: ModalHost, strings: Strings, palette: Palette) {
        self.account = account
        self.emoji = emoji
        self.modals = modals
        self.strings = strings
        self.palette = palette
    }

    /// Whose photo it is: the letters a monogram starts with, and whose emoji Telegram suggests.
    public enum Subject {
        case me, chat(Int64)
    }

    public func open(_ subject: Subject, done: @escaping (PhotoFile) -> Void) {
        let session = Session(self, subject)
        self.session = session
        let opened = modals.open("avatar.constructor", libraries: ["avatarConstructor"], implement: { [unowned self] libraries in
            libraries.implementSource("avatarConstructor.state") { args, _, emit in session.watch(args.first?.asString ?? "", emit) }
            libraries.implementAction("avatarConstructor.retainForegrounds") { _, call in call.reply() }
            libraries.implementAction("avatarConstructor.premiumBoarding") { [weak self] _, call in self?.onPremium(); call.reply() }
            libraries.implementAction("avatarConstructor.set") { [weak self] args, call in
                call.reply()
                guard args.count > 5, let scene = session.scene(file: args[0].asString ?? "", color: args[1].asString ?? "", text: args[2].asString ?? "",
                                                                zoom: args[3].asDouble ?? 1, x: args[4].asDouble ?? 0, y: args[5].asDouble ?? 0) else { self?.failed(); return }
                DispatchQueue.global(qos: .userInitiated).async {
                    let file = scene.write()
                    DispatchQueue.main.async {
                        if let file { done(file) } else { self?.failed() }
                        LoomTransaction.flush()
                    }
                }
            }
        }) { [weak self] _ in if self?.session === session { self?.session = nil } }
        modal = opened
        guard let view = opened?.view else { return }
        let own = view.hostedLayers
        view.hostedLayers = { [emoji] in emoji.hostedLayer($0) ?? own?($0) }
        view.media = { session.control($0, $1) }
        view.updateNow()
        LoomTransaction.flush()
    }

    private func failed() { modals.toast(strings("UnknownError", fallback: "An error occurred. Please try again later.")) }

    /// "avatarPattern:<background>-d|-n".
    public func image(_ name: String) -> LoomCGImage? { session?.patternImage(String(name.dropFirst("avatarPattern:".count))) }

    /// The gradients are the avatars' own colours (peerColors of the day theme).
    static let gradients: [(top: UInt32, bottom: UInt32)] = {
        guard let palette = Palette.builtIn("dayClassic") else { return [] }
        func rgb(_ c: RGBA) -> UInt32 { UInt32((c.r * 255).rounded()) << 16 | UInt32((c.g * 255).rounded()) << 8 | UInt32((c.b * 255).rounded()) }
        return ["Red", "Orange", "Violet", "Green", "Cyan", "Blue", "Pink"].map { (rgb(palette["peerAvatar\($0)Top"]), rgb(palette["peerAvatar\($0)Bottom"])) }
    }()

    /// One open window: what it can choose from, by the names its document knows them under.
    final class Session {
        private let owner: AvatarConstructor
        private let subject: Subject
        private var emit: ((Value) -> Void)?
        private var publication = 0
        private var wanted = ""
        private var stickers: [String: TDObject] = [:]
        private var suggested: [TDObject] = [], saved: [TDObject] = [], recent: [TDObject] = [], installed: [TDObject] = []
        private var patterns: [ChatBackground] = []
        private var tiles: [String: LoomCGImage] = [:]
        private var ready = false
        private weak var preview: AvatarPreview?
        private var pages: [String: (panel: Entertainment, control: EmbeddedView)] = [:]

        init(_ owner: AvatarConstructor, _ subject: Subject) { (self.owner, self.subject) = (owner, subject) }

        func watch(_ emoji: String, _ emit: @escaping (Value) -> Void) -> () -> Void {
            wanted = emoji
            self.emit = emit
            publish()
            Task { @MainActor [weak self] in await self?.load() }
            return { [weak self] in self?.emit = nil }
        }

        @MainActor private func load() async {
            let client = owner.account.client
            func stickers(_ request: String) async -> [TDObject] { (try? await client.request(TDObject(request)))?.objects("stickers") ?? [] }
            if case .me = subject { suggested = await stickers("getDefaultProfilePhotoCustomEmojiStickers") } else { suggested = await stickers("getDefaultChatPhotoCustomEmojiStickers") }
            async let favorites = stickers("getFavoriteStickers"), last = stickers("getRecentStickers")
            async let backgrounds = try? client.request(TDObject("getInstalledBackgrounds", ["for_dark_theme": owner.palette.isDark]))
            (saved, recent) = await (favorites, last)
            if saved.isEmpty, recent.isEmpty, let sets = try? await client.request(TDObject("getInstalledStickerSets", ["sticker_type": ["@type": "stickerTypeRegular"]])),
               let id = sets.objects("sets").first?.int("id"), let set = try? await client.request(TDObject("getStickerSet", ["set_id": String(id)])) {
                installed = set.objects("stickers")
            }
            patterns = (await backgrounds)?.objects("backgrounds").compactMap { ChatBackground($0) }.filter { if case .pattern = $0.kind { return !$0.colors.isEmpty }; return false } ?? []
            ready = true
            publish()
        }

        private func key(_ sticker: TDObject?) -> Value {
            guard let sticker else { return .null }
            let name = owner.emoji.sticker(sticker)
            stickers[name] = sticker
            return .string(name)
        }

        private func names() -> [String] {
            switch subject {
            case .me:
                let me = owner.account.store.myId.flatMap { owner.account.store.users[$0] }
                return [me?.firstName ?? "", me?.lastName ?? ""]
            case let .chat(id): return [owner.account.store.chats[id]?.title ?? ""]
            }
        }

        private func file(_ background: ChatBackground) -> String? { owner.emoji.path(background.file) { [weak self] in self?.publish() } }

        private func publish() {
            guard let emit else { return }
            publication += 1
            let matching = suggested.first { Entertainment.stripped($0.string("emoji") ?? "") == wanted }
            // A pattern is offered once its file is here; without a server (demo mode) its colours are.
            let shown = patterns.filter { file($0) != nil || !owner.emoji.loadsFromServer }
            emit(.record([
                "ready": .bool(ready), "publication": .int(publication), "names": .list(names().filter { !$0.isEmpty }.map(Value.string)),
                "emojis": .record(["matching": key(matching), "first": key(suggested.first)]),
                "stickers": .record(["saved": key(saved.first), "recent": key(recent.first), "installed": key(installed.first)]),
                "gradients": .list(AvatarConstructor.gradients.enumerated().map { .record(["id": .string("g\($0.offset)"), "colors": .list([.int(Int($0.element.top)), .int(Int($0.element.bottom))])]) }),
                "patterns": .list(shown.map { .record(["key": .string(String($0.id)), "colorCount": .int($0.colors.count)]) }),
            ]))
            LoomTransaction.flush()
        }

        // MARK: Drawing

        func back(_ id: String) -> AvatarScene.Back? {
            if id.hasPrefix("g"), let index = Int(id.dropFirst()), AvatarConstructor.gradients.indices.contains(index) {
                let colors = AvatarConstructor.gradients[index]
                return .gradient(top: colors.top, bottom: colors.bottom)
            }
            guard id.hasSuffix("-d") || id.hasSuffix("-n"), let background = patterns.first(where: { String($0.id) == id.dropLast(2) }) else { return nil }
            return .pattern(background, path: file(background), dark: id.hasSuffix("-n"))
        }

        func front(_ file: String, _ text: String) -> AvatarScene.Front? {
            if file.isEmpty { return .text(text) }
            if file.hasPrefix("glyph:") { return .glyph(String(file.dropFirst(6))) }
            guard let sticker = stickers[file] else { return nil }
            // The emoji it stands for, until its file is here.
            guard let path = owner.emoji.path(sticker.object("sticker"), then: { [weak self] in self?.preview?.refresh() }) else { return .glyph(sticker.string("emoji") ?? "") }
            return .sticker(path: path, size: CGSize(width: CGFloat(max(1, sticker.int("width") ?? 512)), height: CGFloat(max(1, sticker.int("height") ?? 512))),
                            white: sticker.object("full_type")?.bool("needs_repainting") == true)
        }

        func scene(file: String, color: String, text: String, zoom: Double, x: Double, y: Double) -> AvatarScene? {
            guard let back = back(color), let front = front(file, text) else { return nil }
            return AvatarScene(front: front, back: back, zoom: zoom, x: x, y: y)
        }

        func patternImage(_ id: String) -> LoomCGImage? {
            if let image = tiles[id] { return image }
            guard let back = back(id) else { return nil }
            let side = Int(100 * owner.scale), image = LoomCGImage.bgra(AvatarScene.background(back, side: side), width: side, height: side)
            tiles[id] = image
            return image
        }

        // MARK: Its native parts

        func control(_ element: Element, _ changed: @escaping (Value) -> Void) -> LoomNativeControl? {
            switch element.style.image {
            case "avatarConstructor:preview":
                let view = AvatarPreview(self, layer: owner.emoji.makeLayer(), scale: owner.scale, changed: changed)
                preview = view
                return view
            case "avatarConstructor:emojis": return page("entertainment.emojies", changed)
            case "avatarConstructor:stickers": return page("entertainment.stickers", changed)
            default: return nil
            }
        }

        /// The panel's emoji or sticker page, with a click that chooses.
        private func page(_ document: String, _ changed: @escaping (Value) -> Void) -> LoomNativeControl? {
            if let page = pages[document] { connect(page.panel, changed); return page.control }
            guard let (panel, control) = owner.modals.emojiPage(document, account: owner.account, strings: owner.strings, palette: owner.palette, emoji: owner.emoji, width: 359, prepare: owner.prepare) else { return nil }
            connect(panel, changed)
            pages[document] = (panel, control)
            return control
        }

        private func connect(_ panel: Entertainment, _ changed: @escaping (Value) -> Void) {
            func pick(_ file: String) { changed(.record(["event": .string("pick"), "file": .string(file)])) }
            panel.onEmoji = { pick("glyph:" + $0) }
            panel.onCustomEmoji = { [weak self] id, alt in
                guard let self else { return }
                if let sticker = self.owner.emoji.sticker(id), case let .string(name) = self.key(sticker) { pick(name) } else { pick("glyph:" + alt) }
            }
            panel.onSendSticker = { [weak self] sticker, _ in
                guard let self, case let .string(name) = self.key(sticker) else { return }
                // Stickers with an effect are Premium's.
                guard sticker.object("full_type")?.object("premium_animation") != nil, !panel.isPremium else { pick(name); return }
                changed(.record(["event": .string("premium"), "file": .string(name), "preview": .record([
                    "sticker": .string(name), "effect": .string(""), "width": .double(540), "dark": .bool(self.owner.palette.isDark), "effectDimensions": .null,
                    "stickerDimensions": .record(["width": .int(Int(sticker.int("width") ?? 512)), "height": .int(Int(sticker.int("height") ?? 512))]),
                ])]))
            }
        }
    }
}

/// The circle at the window's left: the photo as it will be, moved with the mouse; two clicks put it back in the middle.
final class AvatarPreview: LoomPlatformView, LoomNativeControl {
    private weak var session: AvatarConstructor.Session?
    private let back = LoomCALayer(), still = LoomCALayer(), sticker: StickerLayer
    private let scale: Double
    private let changed: (Value) -> Void
    private var data: Value = .null
    private(set) var scene: AvatarScene?
    private var shownBack: AvatarScene.Back?
    private var grabbed: (point: CGPoint, x: Double, y: Double)?

    var view: LoomPlatformView { self }

    init(_ session: AvatarConstructor.Session, layer sticker: StickerLayer, scale: Double, changed: @escaping (Value) -> Void) {
        self.session = session
        self.sticker = sticker
        self.scale = scale
        self.changed = changed
        super.init(frame: .zero)
        layer?.masksToBounds = true
        layer?.cornerRadius = AvatarScene.preview / 2
        for part in [back, still, sticker.layer] { layer?.addSublayer(part) }
        sticker.setPlayable(true)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ element: Element, theme: LoomTheme, animated: Bool) {
        data = element.style.steps
        refresh()
    }

    func refresh() {
        guard case let .record(data) = data, let session else { return }
        let file = data["file"]?.asString ?? ""
        let scene = session.scene(file: file, color: data["bg"]?.asString ?? "", text: data["text"]?.asString ?? "", zoom: data["zoom"]?.asDouble ?? 1, x: data["x"]?.asDouble ?? 0, y: data["y"]?.asDouble ?? 0)
        guard scene != self.scene, let scene else { return }
        let old = self.scene
        self.scene = scene
        let side = Int(AvatarScene.preview * scale), square = CGRect(x: 0, y: 0, width: AvatarScene.preview, height: AvatarScene.preview)
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        if scene.back != old?.back { back.contents = LoomCGImage.bgra(AvatarScene.background(scene.back, side: side), width: side, height: side) }
        back.frame = square
        still.frame = square
        if case .sticker = scene.front {
            let frame = scene.frame(side: AvatarScene.preview)
            still.contents = nil
            sticker.layer.isHidden = false
            sticker.layer.frame = frame
            // Decoded once, at its largest; zoom only scales the layer.
            let full = AvatarScene.frame(scene.size, side: AvatarScene.preview, zoom: 1, x: 0, y: 0).size
            sticker.show(file, size: full, scale: CGFloat(scale), tint: LoomCGColor(red: 1, green: 1, blue: 1, alpha: 1))
        } else {
            sticker.layer.isHidden = true
            still.contents = scene.still(side: side).flatMap { LoomCGImage.bgra($0, width: side, height: side) }
        }
        LoomCATransaction.commit()
    }

    // MARK: Moving it

    override func mouseDownCanMoveWindow(at point: CGPoint) -> Bool { false }
    override func mouseDown(with event: LoomInputEvent) {
        if event.clickCount == 2 { report(0, 0); grabbed = nil; return }
        guard let scene else { return }
        grabbed = (convert(event.locationInWindow, from: nil), scene.x, scene.y)
    }
    override func mouseDragged(with event: LoomInputEvent) {
        guard let grabbed, let scene else { return }
        let now = convert(event.locationInWindow, from: nil), middle = AvatarScene.frame(scene.size, side: AvatarScene.preview, zoom: scene.zoom, x: 0, y: 0)
        report(grabbed.x + Double((now.x - grabbed.point.x) / max(1, middle.minX)), grabbed.y + Double((now.y - grabbed.point.y) / max(1, middle.minY)))
    }
    override func mouseUp(with event: LoomInputEvent) { grabbed = nil }
    private func report(_ x: Double, _ y: Double) { changed(.record(["x": .double(x), "y": .double(y)])) }
}

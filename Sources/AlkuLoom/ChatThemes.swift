import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUICore
import TDClient

/// A chat's own theme (Chat menu ▸ Change Wallpaper): the picker over the composer (`chatThemeSelector`,
/// chat.themeSelector.loom), and the palette and wallpaper the open chat is drawn with. Both people in the chat see it.
public final class ChatThemes {
    public struct Theme {
        /// "emoji:🏠" or "gift:PlushPepe-1", as the Mac names them.
        public var id: String
        var name: String
        var gift: TDObject?
        var raw: TDObject

        func settings(dark: Bool) -> TDObject? { raw.object(dark ? "dark_settings" : "light_settings") }
        /// A gift's theme lives in one chat at a time.
        var usedIn: Int64? { gift?.int("used_theme_chat_id").flatMap { $0 == 0 ? nil : $0 } }
        var input: [String: Any] { ["@type": gift == nil ? "inputChatThemeEmoji" : "inputChatThemeGift", "name": name] }
        var chatTheme: [String: Any] {
            gift == nil ? ["@type": "chatThemeEmoji", "name": name] : ["@type": "chatThemeGift", "gift_theme": raw.fields]
        }

        init(emoji raw: TDObject) {
            name = raw.string("name") ?? ""
            id = "emoji:" + name
            self.raw = raw
        }

        init?(gift raw: TDObject) {
            guard let gift = raw.object("gift"), let name = gift.string("name") else { return nil }
            self.name = name
            id = "gift:" + name
            self.gift = gift
            self.raw = raw
        }
    }

    /// The look of a chat: its palette, and its theme's wallpaper (the chat's own wallpaper stands above it).
    public struct Look {
        public var palette: Palette
        public var background: ChatBackground?
        /// What tells one look from another.
        public var key: String
    }

    let account: Account
    let settings: SettingsLibrary
    let modals: ModalHost
    let strings: Strings
    let scale: Double
    /// The open chat is to be drawn again: the picker tries a theme, or opened or closed.
    public var onChange: (() -> Void)?
    /// The picker's chat.
    public private(set) var chat: Int64?
    private var tried: (theme: Theme?, bubbled: Bool)?
    private var installed: Theme?
    private var gifts: [Theme] = []
    private var giftsNext: String?
    private var giftsLoading = false
    private var emitSession: ((Value) -> Void)?
    private var emitCatalog: ((Value) -> Void)?
    private var catalogBubbled = true
    private var thumbs: [String: LoomCGImage] = [:]

    public init(account: Account, settings: SettingsLibrary, modals: ModalHost, strings: Strings, scale: Double) {
        self.account = account
        self.settings = settings
        self.modals = modals
        self.strings = strings
        self.scale = scale
    }

    public var isOpen: Bool { chat != nil }

    // MARK: Looks

    var standard: [Theme] { (account.store.latest["updateEmojiChatThemes"]?.objects("chat_themes") ?? []).map(Theme.init(emoji:)) }

    /// The theme TDLib says a chat has.
    func theme(of chat: Int64?) -> Theme? {
        guard let raw = chat.flatMap({ account.store.chats[$0]?.raw.object("theme") }) else { return nil }
        if raw.type == "chatThemeGift" { return raw.object("gift_theme").flatMap(Theme.init(gift:)) }
        return standard.first { $0.name == raw.string("name") }
    }

    /// nil: the chat is drawn as the app is.
    public func look(_ chat: Int64?) -> Look? {
        let trying = chat != nil && chat == self.chat ? tried : nil
        if let trying { return look(trying.theme, bubbled: trying.bubbled) }
        return theme(of: chat).flatMap { look($0, bubbled: settings.appearance.bubbled) }
    }

    private func look(_ theme: Theme?, bubbled: Bool) -> Look? {
        let dark = settings.palette?.isDark ?? false
        guard let theme else {
            guard bubbled != settings.appearance.bubbled, let colors = settings.appearance.colors(settings.themeName) else { return nil }
            return Look(palette: bubbled ? colors : colors.withoutBubbles, key: "none:\(settings.themeName):\(bubbled)")
        }
        guard let settings = theme.settings(dark: dark), let palette = Self.palette(settings) else { return nil }
        return Look(palette: bubbled ? palette : palette.withoutBubbles, background: ChatBackground(settings.object("background")), key: "\(theme.id):\(dark):\(bubbled)")
    }

    /// TelegramThemeSettings.palette: the base theme with the theme's accent and outgoing bubbles.
    static func palette(_ settings: TDObject) -> Palette? {
        let base = ["builtInThemeClassic": "dayClassic", "builtInThemeNight": "nightAccent", "builtInThemeTinted": "nightAccent"][settings.object("base_theme")?.type ?? ""] ?? "day"
        let accent = RGBA(hex: UInt32(truncatingIfNeeded: settings.int("accent_color") ?? 0) & 0xffffff)
        let messages = ChatBackground.colors(settings.object("outgoing_message_fill")).map { RGBA(hex: $0) }
        return Palette.builtIn(base)?.withAccent(PaletteAccent(accent, messages))
    }

    // MARK: The picker

    public func open(_ chat: Int64) {
        self.chat = chat
        installed = theme(of: chat)
        tried = nil
        gifts = []
        giftsNext = ""
        onChange?()
        loadGifts()
    }

    /// `restoring`: the theme tried is dropped.
    public func close() {
        guard chat != nil else { return }
        chat = nil
        tried = nil
        emitSession = nil
        emitCatalog = nil
        onChange?()
    }

    private func loadGifts() {
        guard let offset = giftsNext, !giftsLoading else { return }
        giftsLoading = true
        account.client.send(TDObject("getGiftChatThemes", ["offset": offset, "limit": 50])) { [weak self] result in
            guard let self else { return }
            self.giftsLoading = false
            self.gifts += result.objects("themes").compactMap(Theme.init(gift:))
            self.giftsNext = result.string("next_offset").flatMap { $0.isEmpty ? nil : $0 }
            self.publish()
        }
    }

    /// The account's themes or the chat changed.
    public func publish() {
        emitSession?(session())
        emitCatalog?(catalog())
    }

    private func find(_ id: String) -> Theme? {
        (gifts + standard).first { $0.id == id } ?? (installed?.id == id ? installed : nil)
    }

    private func token(_ background: ChatBackground?) -> Value {
        guard let background else { return .string("stock") }
        return .string("\(background.id):\(background.kind):\(background.colors):\(background.rotation)")
    }

    func session() -> Value {
        let peer = chat.flatMap { account.store.chats[$0]?.title } ?? ""
        let fallback = settings.defaultWallpaper(dark: settings.palette?.isDark ?? false).background
        let current = settings.ownWallpaper(chat) ?? look(chat)?.background ?? fallback
        return .record(["peer": .string(peer), "selected": .string(installed?.id ?? "none"), "installed": .string(installed?.id ?? "none"),
                        "bubbled": .bool(settings.appearance.bubbled), "wallpaper": token(current), "defaultWallpaper": token(fallback)])
    }

    func catalog() -> Value {
        let dark = settings.palette?.isDark ?? false
        let fallback = settings.defaultWallpaper(dark: dark).background
        var wallpapers: [String: Value] = ["none": token(fallback)]
        var themes: [Value] = []
        // The standard ones follow the last page of the gifts.
        for theme in gifts + (giftsNext == nil ? standard : []) where wallpapers[theme.id] == nil {
            guard let look = look(theme, bubbled: catalogBubbled) else { continue }
            wallpapers[theme.id] = token(look.background)
            var path = ""
            if let background = look.background, background.kind != .fill { path = settings.wallpaperPath(background) ?? "" }
            var fields: [String: Value] = ["id": .string(theme.id), "sticker": .string(""), "avatar": .string(""),
                                           "image": .string("chatThemeThumb:\(look.key):\(path.isEmpty ? 0 : 1)#\(theme.id)")]
            if let gift = theme.gift {
                fields["giftTitle"] = .string(gift.string("title") ?? "")
                fields["giftNumber"] = .int(Int(gift.int("number") ?? 0))
            } else {
                fields["emoji"] = .string(theme.name)
            }
            themes.append(.record(LoomRecord(fields)))
        }
        let kind = fallback.map { $0.kind == .fill && $0.colors.count < 2 ? "color" : "other" } ?? "other"
        return .record(["themes": .list(themes), "wallpapers": .record(LoomRecord(wallpapers)), "canLoadMore": .bool(giftsNext != nil && !gifts.isEmpty),
                        "appearanceBubbled": .bool(settings.appearance.bubbled), "wallpaperKind": .string(kind)])
    }

    /// generateChatThemeThumb: two bubbles on the theme's wallpaper; without bubbles, two names and lines.
    public func image(_ name: String) -> LoomCGImage? {
        if let image = thumbs[name] { return image }
        guard let mark = name.firstIndex(of: "#"), let theme = find(String(name[name.index(after: mark)...])), let look = look(theme, bubbled: catalogBubbled) else { return nil }
        let w = Int((70 * scale).rounded()), h = Int((80 * scale).rounded())
        let palette = look.palette
        guard let shapes = Canvas(width: w, height: h), let mask = Canvas(width: w, height: h) else { return nil }
        let s = scale
        let back: [UInt8]
        if palette.bubbled {
            let painter = Wallpaper(palette: palette, scale: scale)
            painter.layout = .thumbnail
            var background = look.background
            let path = background.flatMap { $0.kind == .fill ? nil : settings.wallpaperPath($0) }
            if path == nil, case .pattern? = background?.kind { background?.kind = .fill }
            painter.set(background, path: path)
            guard let pixels = painter.pixels(w, h) else { return nil }
            back = pixels
            shapes.fillPath(SettingsImages.rounded(7 * s, 9 * s, 38 * s, 16 * s, 8 * s), false, palette["bubbleBackground_incoming"].canvas)
            shapes.fillPath(SettingsImages.rounded(23 * s, 30 * s, 38 * s, 16 * s, 8 * s), false, (palette.outgoingBubble.first ?? palette.accent).canvas)
        } else {
            let page = palette["chatBackground"]
            back = (0..<w * h).flatMap { _ in [UInt8(page.b * 255), UInt8(page.g * 255), UInt8(page.r * 255), 255] }
            for y in [7.0, 31.0] {
                shapes.fillPath(SettingsImages.rounded(5 * s, y * s, 17 * s, 17 * s, 8.5 * s), false, palette.accent.canvas)
                shapes.fillPath(SettingsImages.rounded(25 * s, (y + 2) * s, 20 * s, 4 * s, 2 * s), false, palette.accent.canvas)
                shapes.fillPath(SettingsImages.rounded(25 * s, (y + 10) * s, 40 * s, 4 * s, 2 * s), false, palette["grayText"].withAlpha(0.5).canvas)
            }
        }
        mask.fillPath(SettingsImages.rounded(0, 0, 70 * s, 80 * s, 10 * s), false, LoomLinux.Color(r: 0, g: 0, b: 0, a: 1))
        let front = shapes.pixels(), round = mask.pixels()
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<w * h {
            let cover = Int(round[i * 4 + 3]), over = Int(front[i * 4 + 3])
            for c in 0..<4 {
                let value = Int(front[i * 4 + c]) + (c == 3 ? 255 : Int(back[i * 4 + c])) * (255 - over) / 255
                out[i * 4 + c] = UInt8(min(255, value) * cover / 255)
            }
        }
        let image = LoomCGImage.bgra(out, width: w, height: h)
        thumbs[name] = image
        return image
    }

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("chatThemeSelector.session") { [weak self] _, _, emit in
            self?.emitSession = emit
            emit(self?.session() ?? .null)
            return {}
        }
        libraries.implementSource("chatThemeSelector.catalog") { [weak self] args, _, emit in
            guard let self else { return {} }
            self.catalogBubbled = args.first?.isTruthy ?? true
            self.emitCatalog = emit
            emit(self.catalog())
            return {}
        }
        libraries.implementAction("chatThemeSelector.preview") { [weak self] args, call in
            defer { call.reply() }
            guard let self, let id = args.first?.asString else { return }
            let theme = self.find(id)
            guard id == "none" || theme != nil else { return }
            self.tried = (theme, args.count > 1 ? args[1].isTruthy : true)
            self.onChange?()
            self.emitSession?(self.session())
        }
        libraries.implementAction("chatThemeSelector.checkOwner") { [weak self] args, call in
            defer { call.reply() }
            guard let self, args.count > 1, let id = args[0].asString, let event = args[1].asString else { return }
            let theme = self.find(id)
            guard id == "none" || theme != nil else { return call.send(event, [.string(id), "missing", ""]) }
            guard let owner = theme?.usedIn, owner != self.chat else { return call.send(event, [.string(id), "available", ""]) }
            if let title = self.account.store.chats[owner]?.title { call.send(event, [.string(id), "transfer", .string(title)]) }
            else { call.send(event, [.string(id), "missing", ""]) }
        }
        libraries.implementAction("chatThemeSelector.apply") { [weak self] args, call in
            defer { call.reply() }
            guard let self, let id = args.first?.asString else { return }
            self.apply(id, bubbled: args.count > 1 ? args[1].isTruthy : true)
        }
        libraries.implementAction("chatThemeSelector.chooseWallpaper") { [weak self] args, call in
            defer { call.reply() }
            guard let self, let chat = self.chat else { return }
            let event = args.first?.asString ?? ""
            self.settings.openWallpapers(chat: chat) { call.send(event, []) }
        }
        libraries.implementAction("chatThemeSelector.removeWallpaper") { [weak self] _, call in
            if let self, let chat = self.chat { self.settings.removeChatWallpaper(chat) }
            call.reply()
        }
        libraries.implementAction("chatThemeSelector.loadMore") { [weak self] _, call in self?.loadGifts(); call.reply() }
    }

    func apply(_ id: String, bubbled: Bool) {
        guard let chat else { return }
        let theme = find(id), old = account.store.chats[chat]?.raw.fields["theme"]
        guard id == "none" || theme != nil else { return }
        func show(_ value: Any?) {
            var fields: [String: Any] = ["chat_id": chat]
            if let value { fields["theme"] = value }
            account.client.onUpdate?(TDObject("updateChatTheme", fields))
        }
        var request: [String: Any] = ["chat_id": chat]
        if let theme { request["theme"] = theme.input }
        settings.serverChange(TDObject("setChatTheme", request), apply: { show(theme?.chatTheme) }, revert: { show(old) })
        if settings.appearance.bubbled != bubbled {
            settings.appearance.bubbled = bubbled
            settings.redraw()
        }
    }
}

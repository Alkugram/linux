import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUICore
import TDClient

/// The wallpaper gallery (`wallpaperPicker`, wallpaper.picker.loom) and its preview (`wallpaperPreview`,
/// wallpaper.preview.loom), for all chats (Settings ▸ Appearance ▸ Chat Wallpaper) and for one chat.
///
/// For all chats a wallpaper is the theme's that is shown (ThemeWallpapers.swift); a cloud one or a colour goes through TDLib's
/// setDefaultBackground too. A picture from a file and the plain page colour stay on this device, as on the Mac (moveWallpaperToCache): nothing is
/// uploaded. For one chat everything goes through setChatBackground, which the other person sees.
extension SettingsLibrary {
    struct WallpaperState {
        /// The account's cloud wallpapers, in the server's order.
        var installed: [TDObject] = []
        var loaded = false
        /// Where each file is, once it has come.
        var paths: [Int64: String] = [:]
        var requested: Set<Int64> = []
        var phase = 0
        /// Whether a theme's card stands without its wallpaper until a file is here.
        var cardWaits = false
        /// Cloud wallpapers asked for by name, and the answers.
        var asked: Set<String> = []
        var found: [TDObject] = []
        /// Small pictures already drawn.
        var drawn: [String: LoomCGImage] = [:]
        var draft: WallpaperDraft?
        /// The gallery's chat; nil for all chats.
        var chat: Int64?
        var refreshPreview: (() -> Void)?
        var applied: (() -> Void)?
        /// A picture is being chosen for a page of its own: the preview's Apply gives it here and sends nothing.
        var collect: ((_ path: String, _ blurred: Bool) -> Void)?
    }

    /// The wallpaper in the preview.
    struct WallpaperDraft {
        var shown: ChatBackground
        /// A picture of the user's own, not from the cloud.
        var file: String?
        /// The cloud wallpaper it started from, or the pattern chosen for it.
        var source: TDObject?
        var selected = 0
        var intensity = 80
        var forBoth = false
        var revision = 0
        var phase = 0
        /// The preview's size (WallpaperDimensions.swift).
        var size = WallpaperDimensions.preview(chat: WallpaperDimensions.usualChat, window: WallpaperDimensions.usualChat, screen: nil)
        var isPattern: Bool { if case .pattern = shown.kind { return true }; return false }
        var isPhoto: Bool { if case .image = shown.kind { return true }; return false }
        var isBlurred: Bool { shown.kind == .image(blurred: true) }
    }

    // MARK: The wallpaper of all chats

    /// What stands behind the chats that have no wallpaper of their own, and its file when it is a picture from this device
    /// (ThemeWallpapers.swift). nil: the stock wallpaper.
    public func defaultWallpaper(dark: Bool) -> (background: ChatBackground?, path: String?) { defaultWallpaper(theme: wallpaperTheme(dark: dark)) }

    /// A chat's wallpaper: its own, else that of all chats.
    public func wallpaper(chat: Int64?, dark: Bool) -> (background: ChatBackground?, path: String?) {
        if let own = ownWallpaper(chat) { return (own, nil) }
        return defaultWallpaper(dark: dark)
    }

    public func ownWallpaper(_ chat: Int64?) -> ChatBackground? {
        guard let own = ChatBackground(chat: chat.flatMap { account.store.chats[$0]?.raw.object("background") }) else { return nil }
        if case let .theme(name) = own.kind { return themeWallpaper(name, dark: palette?.isDark ?? false) }
        return own
    }

    /// The wallpaper of a chat theme, which a boosted channel or group may have as its own (backgroundTypeChatTheme).
    func themeWallpaper(_ name: String, dark: Bool) -> ChatBackground? {
        let theme = account.store.latest["updateEmojiChatThemes"]?.objects("chat_themes").first { $0.string("name") == name }
        return ChatBackground(theme?.object(dark ? "dark_settings" : "light_settings")?.object("background"))
    }

    /// Asks for a picture and shows it in the preview; `done` gets what was applied there. Nothing is sent.
    func choosePicture(invalid: @escaping () -> Void, done: @escaping (_ path: String, _ blurred: Bool) -> Void) {
        pickPicture? { [weak self] path in
            guard let self, let path else { return }
            guard let data = FileManager.default.contents(atPath: path), ChatHistoryLibrary.decodePicture([UInt8](data)) != nil else { return invalid() }
            (self.wallpapers.chat, self.wallpapers.applied) = (nil, nil)
            self.wallpapers.collect = done
            self.previewWallpaper(ChatBackground(id: 0, kind: .image(blurred: false)), source: nil, file: path)
        }
    }

    static func rgb(_ c: RGBA) -> UInt32 { UInt32(argb(c) & 0xffffff) }

    // MARK: The gallery

    /// `chat`: the chat whose wallpaper it changes; nil for all chats.
    /// `applied`: called once a wallpaper was chosen for that chat.
    public func openWallpapers(chat: Int64?, applied: (() -> Void)? = nil) {
        guard let modals else { return }
        wallpapers.chat = chat
        wallpapers.applied = applied
        loadWallpapers()
        modals.open("wallpaper.picker", libraries: ["wallpaperPicker"], implement: { libraries in
            self.source(libraries, "wallpaperPicker.items") { [weak self] _ in self?.wallpaperItems() ?? .null }
            self.action(libraries, "wallpaperPicker.preview") { [weak self] args in
                guard let self, let id = args.first?.asString, let item = self.wallpaperList().first(where: { $0.id == id }) else { return }
                self.previewWallpaper(item.background ?? ChatBackground(id: 0, kind: .fill, colors: []), source: item.raw, file: item.path)
            }
            self.action(libraries, "wallpaperPicker.apply") { [weak self] args in
                guard let self, let id = args.first?.asString else { return }
                self.applyStock(id)
            }
            self.action(libraries, "wallpaperPicker.delete") { [weak self] args in
                guard let self, let id = args.first?.asString.flatMap({ Int64($0.dropFirst("cloud-".count)) }),
                      let index = self.wallpapers.installed.firstIndex(where: { $0.int("id") == id }) else { return }
                let removed = self.wallpapers.installed[index]
                self.serverChange(TDObject("removeInstalledBackground", ["background_id": id]), apply: {
                    self.wallpapers.installed.removeAll { $0.int("id") == id }
                    self.publish(["wallpaperPicker.items"])
                }, revert: {
                    self.wallpapers.installed.insert(removed, at: min(index, self.wallpapers.installed.count))
                    self.publish(["wallpaperPicker.items"])
                })
            }
            libraries.implementAction("wallpaperPicker.importFile") { [weak self] args, call in
                let event = args.first?.asString ?? ""
                self?.pickPicture? { path in
                    guard let self, let path else { return }
                    guard let data = FileManager.default.contents(atPath: path), ChatHistoryLibrary.decodePicture([UInt8](data)) != nil else {
                        return call.send(event, [.string("invalid")])
                    }
                    self.previewWallpaper(ChatBackground(id: 0, kind: .image(blurred: false)), source: nil, file: path)
                }
                call.reply()
            }
            self.action(libraries, "wallpaperPicker.cancelImport") { _ in }
        }) { _ in }
    }

    private struct WallpaperItem {
        var id: String
        var kind: String
        var background: ChatBackground?
        var raw: TDObject?
        var path: String?
        var selected = false
    }

    /// WallpaperPickerLoomLibrary.makeItems: none, the accent's colour, the chosen one, the stock pattern, then the cloud's.
    private func wallpaperList() -> [WallpaperItem] {
        let dark = palette?.isDark ?? false
        let chat = wallpapers.chat
        let plain = chat == nil && wallpaperRecord(themeName)["kind"] as? String == "plain"
        let current: (background: ChatBackground?, path: String?) = chat == nil ? defaultWallpaper(dark: dark) : (ownWallpaper(chat), nil)
        var items = [WallpaperItem(id: "default", kind: "default", selected: chat == nil ? plain : current.background == nil)]
        let accent = palette?.accent ?? .white
        let tint = ChatBackground(id: 0, kind: .fill, colors: [Self.rgb(appearance.accent(themeName) != nil ? accent : accent.lighter(0.25))])
        let isFill = current.background?.kind == .fill && !plain
        items.append(WallpaperItem(id: "accent", kind: kind(isFill ? current.background! : tint), background: isFill ? current.background : tint, selected: isFill))
        let stock = chat == nil && current.background == nil
        if let shown = current.background, !isFill, !plain {
            let raw = wallpapers.installed.first { $0.int("id") == shown.id }
            items.append(WallpaperItem(id: "selection", kind: kind(shown), background: shown, raw: raw, path: current.path, selected: true))
        }
        if chat == nil { items.append(WallpaperItem(id: "builtin", kind: "builtin", selected: stock)) }
        for raw in wallpapers.installed {
            guard let background = ChatBackground(raw), let id = raw.int("id") else { continue }
            if !isFill, !plain, id == current.background?.id { continue }
            if isFill, background.kind == .fill, background.colors == current.background?.colors, background.rotation == current.background?.rotation { continue }
            items.append(WallpaperItem(id: "cloud-\(id)", kind: kind(background), background: background, raw: raw))
        }
        return items
    }

    private func kind(_ background: ChatBackground) -> String {
        switch background.kind {
        case .image: return "photo"
        case .pattern: return "pattern"
        case .fill: return background.colors.count > 1 ? "gradient" : "color"
        case .theme: return "emoticon"
        }
    }

    private static func hex(_ color: UInt32) -> String { String(format: "#%06x", color & 0xffffff) }

    /// NSColor.accessibilityHueKey.
    static func hueKey(_ color: UInt32) -> String {
        let (h, s, b) = RGBA(hex: color).hsb
        if s < 0.15 { return "VoiceOver.Color." + (b < 0.25 ? "Black" : b > 0.85 ? "White" : "Gray") }
        let bounds: [(Double, String)] = [(15, "Red"), (42, "Orange"), (70, "Yellow"), (165, "Green"), (195, "Cyan"), (250, "Blue"), (290, "Violet"), (345, "Pink")]
        return "VoiceOver.Color." + (bounds.first { h * 360 < $0.0 }?.1 ?? "Red")
    }

    /// Fills are drawn by the host too, as the chat's are.
    private func colours(_ background: ChatBackground) -> String {
        background.colors.map { String($0 & 0xffffff, radix: 16) }.joined(separator: "-") + "@\(background.rotation)"
    }

    func wallpaperItems() -> Value {
        let dark = palette?.isDark ?? false
        return .record(["ready": .bool(wallpapers.loaded), "phase": .int(0), "items": .list(wallpaperList().map { item in
            let background = item.background
            let isFill = background?.kind == .fill
            let path = item.path ?? background.flatMap { wallpaperPath($0, small: item.raw) }
            var record: [String: Value] = [
                "id": .string(item.id), "kind": .string(item.kind), "preview": .bool(background != nil && item.kind != "emoticon"), "cloud": .bool(item.raw != nil),
                "selected": .bool(item.selected), "rotation": .int(background?.rotation ?? 0),
                "colors": .list(item.kind == "builtin" ? Wallpaper.colors.map { .string(Self.hex($0)) } : isFill ? background!.colors.map { .string(Self.hex($0)) } : []),
                "thumb": .string(item.kind == "default" ? "" : "wallpaperThumb:\(item.id):\(dark):" + (isFill ? colours(background!) : path ?? "")),
            ]
            if item.kind == "color", let color = background?.colors.first { record["hueKey"] = .string(Self.hueKey(color)) }
            if case let .theme(name)? = background?.kind { record["emoticon"] = .string(name) }
            return .record(LoomRecord(record))
        })])
    }

    private func loadWallpapers() {
        guard !wallpapers.loaded else { return }
        account.client.send(TDObject("getInstalledBackgrounds", ["for_dark_theme": palette?.isDark ?? false])) { [weak self] result in
            guard let self else { return }
            if result.type == "backgrounds" { self.wallpapers.installed = result.objects("backgrounds") }
            self.wallpapers.loaded = true
            self.publish(["wallpaperPicker.items"])
            self.wallpapers.refreshPreview?()
        }
    }

    /// The local path of a wallpaper's file, fetched when it is not here (a read). `small`: a photo's thumbnail will do.
    func wallpaperPath(_ background: ChatBackground, small raw: TDObject? = nil) -> String? {
        var file = background.file
        if case .image = background.kind, let thumbnail = raw?.object("document")?.object("thumbnail")?.object("file") { file = thumbnail }
        guard let file, let id = file.int("id") else { return nil }
        if let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), !path.isEmpty { return path }
        if let path = wallpapers.paths[id] { return path }
        guard wallpapers.requested.insert(id).inserted else { return nil }
        account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 4, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
            guard let self else { return }
            guard let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path") else {
                self.wallpapers.requested.remove(id)
                return
            }
            self.wallpapers.paths[id] = path
            self.publish(["wallpaperPicker.items"])
            self.wallpapers.refreshPreview?()
            self.onWallpaperFile?()
            if self.wallpapers.cardWaits { self.wallpapers.cardWaits = false; self.onWallpaper?() }
        }
        return nil
    }

    // MARK: Pictures

    /// "wallpaperThumb:<item>:<dark>:<path>", "wpPat:<pattern>:<colours>:<path>", "wpDraw:<revision>", "wpCheck:<0|1>".
    public func wallpaperImage(_ name: String, scale: Double) -> LoomCGImage? {
        if let image = wallpapers.drawn[name] { return image }
        guard let palette else { return nil }
        let image: LoomCGImage?
        let parts = name.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        func draw(_ background: ChatBackground?, _ path: String?, _ size: CGSize, phase: Int = 0, layout: Wallpaper.Layout = .thumbnail) -> LoomCGImage? {
            let painter = Wallpaper(palette: palette, scale: scale)
            painter.layout = layout
            painter.phase = phase
            // A pattern whose file has not come: its colours alone.
            var background = background
            if path == nil, case .pattern? = background?.kind { background?.kind = .fill }
            if path == nil, case .image? = background?.kind { return nil }
            painter.set(background, path: path)
            return painter.image(size: size)
        }
        switch parts[0] {
        case "wallpaperThumb":
            guard parts.count == 4, let item = wallpaperList().first(where: { $0.id == parts[1] }) else { return nil }
            image = draw(item.background, parts[3].isEmpty || item.background?.kind == .fill ? nil : parts[3], CGSize(width: 106, height: 163))
        case "wpPat":
            if parts.count == 4, parts[1] == "none" {
                let colors = parts[2].split(separator: "-").compactMap { UInt32($0, radix: 16) }
                image = draw(ChatBackground(id: 0, kind: .fill, colors: colors, rotation: Int(parts[3]) ?? 0), nil, CGSize(width: 80, height: 80))
                break
            }
            guard parts.count == 4, let raw = wallpapers.installed.first(where: { "\($0.int("id") ?? 0)" == parts[1] }), var pattern = ChatBackground(raw) else { return nil }
            pattern.colors = parts[2].split(separator: "-").compactMap { UInt32($0, radix: 16) }
            image = draw(pattern, parts[3].isEmpty ? nil : parts[3], CGSize(width: 80, height: 80))
        case "wpDraw":
            guard let draft = wallpapers.draft else { return nil }
            // Drawn anew with every change: not kept.
            return draw(draft.shown, draft.file ?? wallpaperPath(draft.shown), draft.size, phase: draft.phase, layout: .chat)
        case "wpCheck": image = SettingsImages.wallpaperCheck(parts.last == "1", scale: scale)
        default: return nil
        }
        if wallpapers.drawn.count > 200 { wallpapers.drawn.removeAll() }
        wallpapers.drawn[name] = image
        return image
    }

    // MARK: The preview

    /// A wallpaper from a link: its preview for all chats.
    public func previewBackground(_ raw: TDObject) {
        guard let background = ChatBackground(raw) else { return }
        (wallpapers.chat, wallpapers.applied) = (nil, nil)
        previewWallpaper(background, source: raw, file: nil)
    }

    private func previewWallpaper(_ background: ChatBackground, source: TDObject?, file: String?) {
        guard let modals else { return }
        var draft = WallpaperDraft(shown: background, file: file, source: source)
        draft.selected = max(0, background.colors.count - 1)
        if case let .pattern(intensity, _) = background.kind { draft.intensity = abs(intensity) }
        let window = modals.view.frame.size
        let area = wallpaperArea?() ?? (chat: window, screen: nil)
        draft.size = WallpaperDimensions.preview(chat: CGSize(width: area.chat.width, height: min(500, window.height - 150)), window: window, screen: area.screen,
                                                 picture: draft.isPhoto && wallpapers.chat == nil ? pictureSize(file, source) : nil)
        wallpapers.draft = draft
        let size = draft.size
        var emit: ((Value) -> Void)?
        func change(_ body: (inout WallpaperDraft) -> Void) {
            guard var draft = wallpapers.draft else { return }
            body(&draft)
            draft.revision += 1
            wallpapers.draft = draft
            emit?(previewRecord())
        }
        wallpapers.refreshPreview = { change { _ in } }
        modals.open("wallpaper.preview", width: size.width, meta: ["height": .double(Double(size.height))], libraries: ["wallpaperPreview"], implement: { libraries in
            libraries.implementSource("wallpaperPreview.state") { [weak self] _, _, update in
                emit = update
                update(self?.previewRecord() ?? .null)
                return { emit = nil }
            }
            func act(_ name: String, _ body: @escaping ([Value]) -> Void) { self.action(libraries, "wallpaperPreview." + name, body) }
            act("toggleBlur") { _ in change { $0.shown.kind = .image(blurred: !$0.isBlurred) } }
            act("toggleForBoth") { _ in change { $0.forBoth.toggle() } }
            act("selectColor") { args in change { $0.selected = max(0, min(args.first?.asInt ?? 0, $0.shown.colors.count - 1)) } }
            act("addColor") { _ in
                change { draft in
                    guard (1..<4).contains(draft.shown.colors.count) else { return }
                    let index = max(0, min(draft.selected, draft.shown.colors.count - 1))
                    if draft.shown.colors.count == 1 { draft.shown.rotation = 0 }
                    draft.shown.colors.insert(draft.shown.colors[index], at: index)
                    draft.selected = index + 1
                }
            }
            act("removeColor") { _ in
                change { draft in
                    guard draft.shown.colors.count > 1 else { return }
                    draft.shown.colors.remove(at: max(0, min(draft.selected, draft.shown.colors.count - 1)))
                    draft.selected = min(draft.selected, draft.shown.colors.count - 1)
                }
            }
            act("setColor") { args in
                guard let color = args.first?.asString.flatMap(RGBA.init) else { return }
                change { draft in
                    guard draft.shown.colors.indices.contains(draft.selected) else { return }
                    draft.shown.colors[draft.selected] = Self.rgb(color)
                }
            }
            act("rotate") { _ in
                change { draft in
                    // Four colours move round (BackgroundGradientView's animation step); two turn.
                    if draft.shown.colors.count > 2 { draft.phase = (draft.phase + 7) % 8 } else { draft.shown.rotation = (draft.shown.rotation + 45) % 360 }
                }
            }
            func select(_ raw: TDObject?) {
                change { draft in
                    if let raw, var pattern = ChatBackground(raw) {
                        pattern.colors = draft.shown.colors
                        pattern.rotation = draft.shown.rotation
                        var inverted = false
                        if case let .pattern(_, on) = pattern.kind { inverted = on }
                        pattern.kind = .pattern(intensity: draft.intensity, inverted: inverted)
                        draft.shown = pattern
                        draft.source = raw
                    } else {
                        draft.shown = ChatBackground(id: 0, kind: .fill, colors: draft.shown.colors, rotation: draft.shown.rotation)
                        draft.source = nil
                    }
                }
            }
            act("openPattern") { [weak self] _ in
                guard let self, self.wallpapers.draft?.isPattern == false, let first = self.patterns.first else { return }
                select(first)
            }
            act("selectPattern") { [weak self] args in
                guard let self else { return }
                let id = args.first?.text ?? ""
                select(self.patterns.first { "\($0.int("id") ?? 0)" == id })
            }
            act("setIntensity") { args in
                guard let value = args.first?.asDouble else { return }
                change { draft in
                    draft.intensity = max(0, min(100, Int(value.rounded())))
                    if case let .pattern(_, inverted) = draft.shown.kind { draft.shown.kind = .pattern(intensity: draft.intensity, inverted: inverted) }
                }
            }
            act("share") { [weak self] _ in self?.shareWallpaper() }
            act("openPremium") { [weak self] _ in self?.onPremium() }
            act("apply") { [weak self] _ in self?.applyWallpaper() }
        }) { [weak self] _ in
            self?.wallpapers.draft = nil
            self?.wallpapers.refreshPreview = nil
            self?.wallpapers.collect = nil
        }
    }

    /// The size of a photo's picture: of the user's own file, or of the cloud wallpaper's thumbnail, which has its shape.
    private func pictureSize(_ file: String?, _ source: TDObject?) -> CGSize? {
        if let file { return FileManager.default.contents(atPath: file).flatMap { ChatHistoryLibrary.decodePicture([UInt8]($0)) }.map { CGSize(width: $0.width, height: $0.height) } }
        guard let thumbnail = source?.object("document")?.object("thumbnail"), let width = thumbnail.int("width"), let height = thumbnail.int("height") else { return nil }
        return CGSize(width: Double(width), height: Double(height))
    }

    /// The patterns there are to choose from.
    private var patterns: [TDObject] {
        var seen = Set<Int64>()
        return wallpapers.installed.filter { raw in
            guard raw.object("type")?.type == "backgroundTypePattern", let file = raw.object("document")?.object("document")?.int("id") else { return false }
            return seen.insert(file).inserted
        }
    }

    func previewRecord() -> Value {
        guard let draft = wallpapers.draft, let palette else { return .record(["ready": .bool(false)]) }
        let shown = draft.shown, colors = shown.colors
        let isFill = shown.kind == .fill
        let service = Wallpaper.deepened(colors.isEmpty ? palette["chatBackground"] : Wallpaper.average(colors.map { RGBA(hex: $0) }))
        let darker = service.darker(0.12)
        let key = colors.map { String($0 & 0xffffff, radix: 16) }.joined(separator: "-")
        let path = draft.file ?? wallpaperPath(shown)
        let missing = !isFill && path == nil
        var peer: String?
        if let chat = wallpapers.chat, let raw = account.store.chats[chat]?.raw, raw.object("type")?.type == "chatTypePrivate" { peer = account.store.chats[chat]?.title }
        let chosen = draft.isPattern ? shown.file?.int("id") : nil
        var patterns: [Value] = [.record(["id": .string("none"), "isNone": .bool(true), "selected": .bool(!draft.isPattern), "thumb": .string("wpPat:none:\(key):\(shown.rotation)")])]
        // The list is read when the pattern drawer can open.
        if !draft.isPhoto {
            for (index, raw) in self.patterns.enumerated() {
                guard let pattern = ChatBackground(raw) else { continue }
                let id = raw.int("id") ?? 0
                patterns.append(.record(["id": .string("\(id)"), "isNone": .bool(false), "selected": .bool(chosen != nil && chosen == pattern.file?.int("id")),
                                         "thumb": .string("wpPat:\(id):\(key):" + (wallpaperPath(pattern) ?? "")), "number": .int(index + 1)]))
            }
        }
        return .record([
            "ready": .bool(true), "wallpaperKind": .string(kind(shown)), "colors": .list(colors.map { .string(Self.hex($0)) }),
            "selectedColor": .int(draft.selected), "selectedHex": .string(colors.indices.contains(draft.selected) ? Self.hex(colors[draft.selected]).uppercased() : ""),
            "rotation": .int(shown.rotation), "patternImage": .string(missing && draft.isPhoto ? "" : "wpDraw:\(draft.revision)"), "patternIntensity": .int(100), "invert": .bool(false),
            "previewKey": .string("\(draft.isPhoto ? "photo" : "color"):\(palette.name)"), "showBlur": .bool(draft.isPhoto), "showColor": .bool(!draft.isPhoto),
            "showPattern": .bool(!draft.isPhoto), "showRotate": .bool(colors.count > 1), "isBlurred": .bool(draft.isBlurred), "hasPattern": .bool(draft.isPattern),
            "isMultiColor": .bool(colors.count > 2), "canShare": .bool(draft.file == nil), "forBothPeerName": peer.map { .string($0) } ?? .null,
            "forBoth": .bool(draft.forBoth), "requiresPremiumForBoth": .bool(!isPremium), "closeAllOnApply": .bool(true),
            "fetching": .bool(missing), "fetchProgress": .double(0.1),
            "pillTint": .string(service.rgbHex), "pillTintAlpha": .double(service.a), "pillTintSelected": .string(darker.rgbHex), "pillTintSelectedAlpha": .double(darker.a),
            "forBothTintSelected": .string(darker.rgbHex), "forBothTintSelectedAlpha": .double(darker.a),
            "patterns": .list(patterns), "intensity": .int(draft.intensity), "themeRev": .int(0),
        ])
    }

    // MARK: Applying

    static func fill(_ background: ChatBackground) -> [String: Any] {
        let colors = background.colors.map { Int($0 & 0xffffff) }
        switch colors.count {
        case 0, 1: return ["@type": "backgroundFillSolid", "color": colors.first ?? 0xffffff]
        case 2: return ["@type": "backgroundFillGradient", "top_color": colors[0], "bottom_color": colors[1], "rotation_angle": background.rotation]
        default: return ["@type": "backgroundFillFreeformGradient", "colors": colors]
        }
    }

    /// The `BackgroundType` of a wallpaper.
    static func backgroundType(_ background: ChatBackground) -> [String: Any] {
        switch background.kind {
        case let .image(blurred): return ["@type": "backgroundTypeWallpaper", "is_blurred": blurred, "is_moving": false]
        case let .pattern(intensity, inverted):
            return ["@type": "backgroundTypePattern", "fill": fill(background), "intensity": intensity, "is_inverted": inverted, "is_moving": false]
        case .fill: return ["@type": "backgroundTypeFill", "fill": fill(background)]
        case let .theme(name): return ["@type": "backgroundTypeChatTheme", "theme_name": name]
        }
    }

    private func applyWallpaper() {
        guard let draft = wallpapers.draft else { return }
        if let collect = wallpapers.collect {
            if let file = draft.file { collect(file, draft.isBlurred) }
            return
        }
        let dark = palette?.isDark ?? false
        if let chat = wallpapers.chat {
            var input: [String: Any]?
            if let file = draft.file { input = ["@type": "inputBackgroundLocal", "background": ["@type": "inputFileLocal", "path": file] as [String: Any]] }
            else if draft.shown.kind != .fill, draft.shown.id != 0 { input = ["@type": "inputBackgroundRemote", "background_id": String(draft.shown.id)] }
            return changeChatWallpaper(chat, input: input, type: Self.backgroundType(draft.shown), forBoth: draft.forBoth && isPremium)
        }
        if let file = draft.file {
            // moveWallpaperToCache: kept on this device.
            guard let kept = keepPicture(file) else { return }
            setWallpaper(["kind": "photo", "path": kept, "blurred": draft.isBlurred], theme: themeName)
            wallpaperChanged()
            return
        }
        var request: [String: Any] = ["type": Self.backgroundType(draft.shown), "for_dark_theme": dark]
        if draft.shown.kind != .fill { request["background"] = ["@type": "inputBackgroundRemote", "background_id": String(draft.shown.id)] as [String: Any] }
        var record = Self.record(draft.shown)
        if let name = draft.source?.string("name"), draft.shown.kind != .fill { record["name"] = name }
        if draft.shown.kind != .fill, let raw = draft.source { wallpapers.found.append(raw) }
        changeDefault(TDObject("setDefaultBackground", request), to: record)
    }

    /// `none`, the stock wallpaper: applied without a preview.
    private func applyStock(_ id: String) {
        let dark = palette?.isDark ?? false
        if let chat = wallpapers.chat {
            wallpapers.applied?()
            return removeChatWallpaper(chat)
        }
        if id == "default" {
            setWallpaper(["kind": "plain"], theme: themeName)
            wallpaperChanged(bubbles: false)
        } else if id == "builtin" {
            setWallpaper(["kind": "stock"], theme: themeName)
            wallpaperChanged(bubbles: false)
        }
    }

    /// Asks TDLib; until it has agreed, and after a refusal, the old one stays.
    private func changeDefault(_ request: TDObject, to record: WallpaperRecord) {
        let theme = themeName
        keepShownWallpapers()
        serverChange(request, apply: {}, revert: {}, done: { [weak self] sent in
            guard let self, sent else { return }
            self.setWallpaper(record, theme: theme)
            self.wallpaperChanged()
        })
    }

    private func wallpaperChanged(bubbles: Bool = true) {
        // Applying a wallpaper in the preview turns the bubbles on (applyWallpaper's withUpdatedBubbled).
        if bubbles, !appearance.bubbled { appearance.bubbled = true }
        wallpapers.drawn.removeAll()
        onWallpaper?()
        // The pages' own previews stand on it too.
        redraw()
        publish(["wallpaperPicker.items", "appearance.state"])
    }

    private func keepPicture(_ path: String) -> String? {
        let folder = wallpaperFolder
        if path.hasPrefix(folder.path + "/") { return path }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            // FNV-1a: another picture gets another name, so what is drawn is drawn again.
            let digest = data.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
            let url = folder.appendingPathComponent(String(digest, radix: 16))
            try data.write(to: url, options: .atomic)
            return url.path
        } catch {
            onError?(error.localizedDescription)
            return nil
        }
    }

    private func shareWallpaper() {
        guard let draft = wallpapers.draft else { return }
        // A colour's link is made of its type; a cloud wallpaper's of its name.
        let request = TDObject("getBackgroundUrl", ["name": draft.source?.string("name") ?? "", "type": Self.backgroundType(draft.shown)])
        account.client.send(request) { [weak self] result in
            guard let self else { return }
            if result.type == "httpUrl", let url = result.string("url") { self.onShareLink?(url) } else { self.onError?(result.string("message") ?? "") }
        }
    }

    // MARK: One chat

    func changeChatWallpaper(_ chat: Int64, input: [String: Any]?, type: [String: Any], forBoth: Bool) {
        var fields: [String: Any] = ["chat_id": chat, "type": type, "dark_theme_dimming": palette?.isDark == true ? 35 : 0, "only_for_self": !forBoth]
        if let input { fields["background"] = input }
        wallpapers.applied?()
        serverChange(TDObject("setChatBackground", fields), apply: {}, revert: {}, done: { [weak self] _ in self?.onWallpaper?() })
    }

    public func removeChatWallpaper(_ chat: Int64) {
        serverChange(TDObject("deleteChatBackground", ["chat_id": chat, "restore_previous": false]), apply: {}, revert: {}, done: { [weak self] _ in self?.onWallpaper?() })
    }
}

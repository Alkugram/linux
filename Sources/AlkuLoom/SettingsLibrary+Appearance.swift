import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI

/// Settings ▸ Appearance over the Mac's documents: themes and accents (`appearance`), the accent editor
/// (`customAccentColor`) and the night theme's schedule (`autoNight`). Everything here is this device's
/// (AppearanceSettings); TDLib has no requests for cloud themes, so there are none.
extension SettingsLibrary {
    /// The accent editor's state: the palette as edited, and the colours being picked.
    struct AccentDraft {
        var palette: Palette
        var accent: PaletteAccent
        /// 0 edits the accent, 1 the outgoing bubbles.
        var tab = 0
        var index = 0
        var revision = 0
        var colors: [RGBA] { tab == 0 ? [accent.color] : accent.messages }
    }

    static func argb(_ c: RGBA) -> Int {
        let a = Int((c.a * 255).rounded()), r = Int((c.r * 255).rounded()), g = Int((c.g * 255).rounded()), b = Int((c.b * 255).rounded())
        return (a << 24) | (r << 16) | (g << 8) | b
    }

    private static func hsb(_ c: RGBA) -> Value {
        let (h, s, b) = c.hsb
        return .record(["hue": .double(h * 360), "saturation": .double(s), "brightness": .double(b)])
    }

    func appearanceData() -> Value {
        guard let palette = palette, let built = appearance.base(themeName) else { return .record(["ready": .bool(false)]) }
        // A theme of the user's own: the page knows it as a cloud theme that has a file.
        let own = themeName.hasPrefix(CustomThemes.prefix)
        let parent = own ? built.parent : themeName
        var locals: [String: Value] = [:]
        for id in AppearanceSettings.themes {
            locals[id] = .record(["id": .string(id), "parent": .string(id), "creator": .null])
        }
        let schedule = appearance.schedule
        let scheduled: Bool
        switch schedule { case .hours, .sunrise: scheduled = true; default: scheduled = false }
        let grey = palette.isMonochrome && appearance.greysContent
        return .record([
            "ready": .bool(true), "bubbled": .bool(bubbled), "dark": .bool(palette.isDark),
            "parent": .string(parent), "activeParent": .string(parent), "paletteName": .string(parent),
            "localThemes": .record(LoomRecord(locals)), "cloudThemes": .list(customThemeRecords()), "cloudSettings": .list([]),
            "presentationTheme": own ? .record(["id": .string(themeName), "creator": .bool(true)]) : .null, "presentationSettings": .null, "activeCloud": own ? .string(themeName) : .null,
            "customAccent": .bool(!own && (palette.accent != built.accent || appearance.accent(parent) != nil)),
            "paletteAccents": .list(Palette.accents(parent).map { accent in
                .record(["color": .int(Self.argb(accent.color)), "messages": .list(accent.messages.map { .int(Self.argb($0)) }), "hsb": Self.hsb(accent.color)])
            }),
            "accentBubbles": .bool(bubbled), "currentAccent": .int(Self.argb(palette.accent)), "currentHSB": Self.hsb(palette.accent),
            "ring": .int(Self.argb(palette["background"])), "triedMonochrome": .bool(true),
            "saturation": .double(grey ? 0 : 1), "tint": .null,
            "fontSize": .double(appearance.fontSize), "families": .list(AppearanceSettings.families.map { .string($0) }), "fontFamily": .string(appearance.family),
            "systemBased": .bool(schedule == .system), "scheduled": .bool(scheduled), "dock": .list([]), "dockSelection": .null, "premium": .bool(isPremium),
            "nameColor": .string(nameColorImage().name), "nameColorWidth": .int(nameColorImage().width),
            "backdrop": .int(Self.argb(palette["chatBackground"])),
            "background": .record(["kind": .string(bubbled ? "tiled" : "color"), "color": .int(Self.argb(palette["chatBackground"])),
                                   "palette": .int(Self.argb(palette["background"]))]),
            "preview": .string("\(themeName):\(palette.accent.rgbHex):\(bubbled):\(Int(appearance.fontSize))"),
        ])
    }

    func installAppearance(_ libraries: LoomLibraries) {
        source(libraries, "appearance.state") { [weak self] _ in self?.appearanceData() ?? .null }
        action(libraries, "appearance.pickTheme") { [weak self] args in
            guard let self, let id = args.first?.asString, AppearanceSettings.themes.contains(id) || self.appearance.custom.palette(id) != nil else { return }
            guard self.appearance.schedule != .off else { return self.show(theme: id) }
            self.confirmLeavingSchedule { [weak self] in self?.show(theme: id) }
        }
        libraries.implementAction("appearance.toggleDark") { [weak self] args, call in
            defer { call.reply() }
            guard let self else { return }
            if args.first?.flag == true {
                self.appearance.schedule = .off
            } else if self.appearance.schedule != .off {
                call.send("confirmDark", [])
                return
            }
            self.toggleDark()
        }
        action(libraries, "appearance.bubbles") { [weak self] args in
            guard let self else { return }
            self.appearance.bubbled = args.first?.flag ?? true
            self.redraw()
        }
        action(libraries, "appearance.fontSize") { [weak self] args in
            guard let self, let size = args.first?.asDouble else { return }
            self.appearance.fontSize = size
            self.redraw()
        }
        action(libraries, "appearance.fontFamily") { [weak self] args in
            guard let self, let family = args.first?.asString, AppearanceSettings.families.contains(family), family != self.appearance.family else { return }
            self.appearance.family = family
            self.publish(["appearance.state"])
            // Loom reads its font once, at the start.
            self.modals?.toast(self.strings("AlkuGram.Linux.Font.Restart", fallback: "The font changes when AlkuGram starts next time."))
        }
        action(libraries, "appearance.monochrome") { [weak self] args in
            guard let self else { return }
            self.appearance.greysContent = args.first?.flag ?? true
            self.redraw()
        }
        action(libraries, "appearance.accent") { [weak self] args in
            guard let self, let id = args.first?.asString else { return }
            if id == "custom" { return self.openAccent() }
            let list = Palette.accents(self.themeName)
            guard let index = Int(id.dropFirst()), list.indices.contains(index) else { return }
            // The first is the theme's own.
            self.appearance.setAccent(index == 0 ? nil : list[index], for: self.themeName)
            self.redraw()
        }
        action(libraries, "appearance.reset") { [weak self] _ in
            guard let self else { return }
            let theme = self.palette?.isDark == true ? "nightAccent" : "dayClassic"
            self.appearance.setAccent(nil, for: theme)
            self.appearance.keep(theme)
            self.themeName = theme
            self.redraw()
        }
        action(libraries, "appearance.exportTheme") { [weak self] _ in self?.exportTheme() }
        action(libraries, "appearance.newTheme") { [weak self] _ in self?.openNewTheme() }
        action(libraries, "appearance.editTheme") { [weak self] args in if let id = args.first?.asString { self?.openEditTheme(id) } }
        action(libraries, "appearance.removeTheme") { [weak self] args in if let id = args.first?.asString { self?.removeTheme(id) } }
        // Their files are what one shares: there is no link to a theme on this computer.
        action(libraries, "appearance.shareTheme") { [weak self] args in
            if let self, let palette = args.first?.asString.flatMap({ self.appearance.custom.palette($0) }) { self.export(palette) }
        }
        action(libraries, "appearance.chatBackground") { [weak self] _ in self?.openWallpapers(chat: nil) }
        action(libraries, "appearance.autoNight") { [weak self] _ in self?.onPush?("settings.autonight", "AutoNight.Settings.Title", [:]) }
        action(libraries, "appearance.nameColor") { [weak self] _ in self?.openColors() }
        // The Dock icon and a theme's link: nothing on the page leads here (Linux has no Dock, TDLib no cloud themes).
        for name in ["dockIcon", "shareCurrent"] { action(libraries, "appearance." + name) { _ in } }
    }

    /// Draws the window with the theme and the switches as they are now.
    func redraw() {
        appearance.apply()
        onTheme?(themeName)
        publish(["appearance.state", "autoNight.settings", "autoNight.themes"])
    }

    func show(theme id: String) {
        appearance.keep(id)
        guard id != themeName else { return publish(["appearance.state"]) }
        themeName = id
        redraw()
    }

    private func toggleDark() {
        switch themeName {
        case _ where themeName.hasPrefix(CustomThemes.prefix): show(theme: palette?.isDark == true ? appearance.light : appearance.dark)
        case "monochrome": show(theme: "monochromeDark")
        case "monochromeDark": show(theme: "monochrome")
        default: show(theme: palette?.isDark == true ? appearance.light : appearance.dark)
        }
    }

    private func confirmLeavingSchedule(_ then: @escaping () -> Void) {
        guard let modals else { return }
        Task { @MainActor in
            guard await modals.confirm(title: strings("DarkMode.Confirm.NightMode.Header"), text: strings("DarkMode.Confirm.NightMode.Text"),
                                       ok: strings("DarkMode.Confirm.NightMode.OK")) else { return }
            appearance.schedule = .off
            then()
            publish(["appearance.state", "autoNight.settings"])
        }
    }

    /// The palette as the Mac's `.palette` file, in the download folder.
    private func exportTheme() {
        guard let palette = appearance.colors(themeName).map({ withWallpaper($0, of: themeName) }) else { return }
        let folder = URL(fileURLWithPath: DownloadFolder.path)
        var url = folder.appendingPathComponent(palette.name + ".palette"), n = 1
        while FileManager.default.fileExists(atPath: url.path) { n += 1; url = folder.appendingPathComponent("\(palette.name) \(n).palette") }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try palette.exported.write(to: url, atomically: true, encoding: .utf8)
            modals?.toast(url.path)
        } catch { modals?.info(text: error.localizedDescription) }
    }

    // MARK: The accent editor

    func accentRecord() -> Value {
        guard let draft = accentDraft else { return .record(["ready": .bool(false)]) }
        return .record([
            "ready": .bool(true), "bubbled": .bool(bubbled), "supportsTransparentFontDrawing": .bool(true), "selected": .int(draft.tab),
            "revision": .string("accent:\(draft.revision)"), "backdrop": .int(Self.argb((palette ?? draft.palette)["chatBackground"])),
            "colors": .list(draft.colors.map { .list([.double($0.r), .double($0.g), .double($0.b)]) }), "index": .int(draft.index),
        ])
    }

    func openAccent() {
        guard let base = appearance.colors(themeName) else { return }
        accentDraft = AccentDraft(palette: palette ?? base, accent: PaletteAccent(base.accent, base.outgoingBubble))
        var emit: ((Value) -> Void)?
        func change(_ body: (inout AccentDraft) -> Void) {
            guard var draft = accentDraft else { return }
            body(&draft)
            draft.revision += 1
            accentDraft = draft
            emit?(accentRecord())
        }
        func repaint(_ draft: inout AccentDraft) {
            guard let plain = appearance.base(themeName)?.withAccent(draft.accent) else { return }
            draft.palette = bubbled ? plain : plain.withoutBubbles
        }
        modals?.open("settings.accent_color", libraries: ["customAccentColor", "time"], implement: { libraries in
            libraries.implementSource("customAccentColor.state") { [weak self] _, _, update in
                emit = update
                update(self?.accentRecord() ?? .null)
                return { emit = nil }
            }
            func act(_ name: String, _ body: @escaping ([Value]) -> Void) {
                self.action(libraries, "customAccentColor." + name, body)
            }
            act("select") { args in change { $0.tab = args.first?.asInt == 1 ? 1 : 0; $0.index = 0 } }
            act("swatch") { args in change { $0.index = max(0, min(args.first?.asInt ?? 0, $0.colors.count - 1)) } }
            act("pick") { args in
                guard let color = args.first?.asString.flatMap(RGBA.init) else { return }
                change { draft in
                    if draft.tab == 0 { draft.accent.color = color } else if draft.accent.messages.indices.contains(draft.index) { draft.accent.messages[draft.index] = color }
                    repaint(&draft)
                }
            }
            act("add") { _ in
                change { draft in
                    guard draft.tab == 1, draft.accent.messages.count < 4 else { return }
                    draft.accent.messages.insert(draft.accent.messages[draft.index], at: draft.index)
                    draft.index += 1
                    repaint(&draft)
                }
            }
            act("remove") { _ in
                change { draft in
                    guard draft.tab == 1, draft.accent.messages.count > 1 else { return }
                    draft.accent.messages.remove(at: draft.index)
                    draft.index = min(draft.index, draft.accent.messages.count - 1)
                    repaint(&draft)
                }
            }
            act("save") { [weak self] _ in
                guard let self, let draft = self.accentDraft else { return }
                self.appearance.setAccent(draft.accent, for: self.themeName)
                self.redraw()
            }
        }) { [weak self] _ in self?.accentDraft = nil }
    }

    // MARK: The night theme

    func autoNightData() -> Value {
        var schedule = Value.null, sun = Value.null
        switch appearance.schedule {
        case .off, .system: break
        case let .hours(from, to): schedule = .record(["kind": .string("hours"), "from": .int(from), "to": .int(to)])
        case let .sunrise(latitude, longitude, place):
            schedule = .record(["kind": .string("sunrise"), "latitude": .double(latitude), "longitude": .double(longitude), "geo": place.map { .string($0) } ?? .null])
            if latitude != 0 || longitude != 0, let times = Sun.times(Date(), latitude: latitude, longitude: longitude, calendar: .current) {
                sun = .record(["sunset": .int(Int(times.sunset.timeIntervalSince1970)), "sunrise": .int(Int(times.sunrise.timeIntervalSince1970))])
            }
        }
        return .record(["ready": .bool(true), "schedule": schedule, "system": .bool(appearance.schedule == .system), "sun": sun])
    }

    func installAutoNight(_ libraries: LoomLibraries) {
        // The chat's clock (12 or 24 hours), not Foundation's.
        libraries.implement("format.time") { args in args.first?.asInt.map { .string(TimeFormat.messageTime($0)) } ?? .null }
        source(libraries, "autoNight.settings") { [weak self] _ in self?.autoNightData() ?? .null }
        source(libraries, "autoNight.themes") { [weak self] _ in
            // AutoNightLoomLibrary.palettes: the dark ones.
            let dark = AppearanceSettings.themes.filter { Palette.builtIn($0)?.isDark == true }
            return .record(["local": .list(dark.map { .record(["id": .string($0), "parent": .string($0), "image": .string("theme:" + $0)]) }),
                            "cloud": .list((self?.customThemeRecords() ?? []).filter { if case let .record(theme) = $0 { return theme["dark"] == .bool(true) } else { return false } }),
                            "localParent": .string(self?.appearance.nightTheme ?? ""), "extraCloud": .null,
                            "cloudSelection": self.flatMap { $0.appearance.nightTheme.hasPrefix(CustomThemes.prefix) ? .string($0.appearance.nightTheme) : nil } ?? .null])
        }
        func set(_ name: String, _ body: @escaping (SettingsLibrary, [Value]) -> AppearanceSettings.Schedule?) {
            action(libraries, "autoNight." + name) { [weak self] args in
                guard let self, let next = body(self, args) else { return }
                self.appearance.schedule = next
                self.publish(["autoNight.settings", "appearance.state"])
                self.followSchedule()
            }
        }
        // Turning it off keeps the theme that is on now.
        set("disable") { settings, _ in settings.appearance.keep(settings.themeName); return .off }
        set("schedule") { settings, _ in
            if case .hours = settings.appearance.schedule { return nil }
            if case .sunrise = settings.appearance.schedule { return nil }
            return .hours(from: 22, to: 9)
        }
        set("system") { _, _ in .system }
        set("sunrise") { _, args in args.first?.flag == true ? .sunrise(latitude: 0, longitude: 0, place: nil) : .hours(from: 22, to: 9) }
        set("from") { settings, args in
            guard case let .hours(_, to) = settings.appearance.schedule, let hour = args.first?.asInt, (0..<24).contains(hour) else { return nil }
            return .hours(from: hour, to: to)
        }
        set("to") { settings, args in
            guard case let .hours(from, _) = settings.appearance.schedule, let hour = args.first?.asInt, (0..<24).contains(hour) else { return nil }
            return .hours(from: from, to: hour)
        }
        libraries.implementAction("autoNight.locate") { [weak self] args, call in
            let place = Sun.place()
            if let place, let self {
                self.appearance.schedule = .sunrise(latitude: place.latitude, longitude: place.longitude, place: place.name)
                self.publish(["autoNight.settings"])
                self.followSchedule()
            }
            if let event = args.first?.asString, !event.isEmpty { call.send(event, [.bool(place != nil)]) }
            call.reply()
        }
        action(libraries, "autoNight.setTheme") { [weak self] args in
            guard let self, let id = args.first?.asString, self.appearance.base(id)?.isDark == true else { return }
            self.appearance.nightTheme = id
            self.publish(["autoNight.themes"])
            self.followSchedule()
        }
    }

    /// Shows the theme the schedule wants now; the host calls it each minute and when the desktop's look changes.
    public func followSchedule(at date: Date = Date()) {
        guard let wanted = appearance.scheduledTheme(at: date, system: systemIsDark), wanted != themeName else { return }
        themeName = wanted
        redraw()
    }
}

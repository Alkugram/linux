import AlkuCore
import Foundation
import LoomLinux
import TDClient

extension DemoSettings {
    /// Light grey dots in slanted rows on white, 2 pixels to a point.
    static func dots(_ width: Int = 2560, _ height: Int = 1660) -> [UInt8]? {
        guard let canvas = Canvas(width: width, height: height) else { return nil }
        func fill(_ path: PathBuilder, _ grey: Double) { canvas.fillPath(path, false, LoomLinux.Color(r: grey, g: grey, b: grey, a: 1)) }
        let page = PathBuilder()
        page.moveTo(0, 0); page.lineTo(Double(width), 0); page.lineTo(Double(width), Double(height)); page.lineTo(0, Double(height)); page.close()
        fill(page, 0.985)
        let step = 18.0, r = 4.6, k = r * 0.5523
        let circles = PathBuilder()
        for row in 0...Int(Double(height) / 14) {
            for column in 0...Int(Double(width) / step) {
                let x = Double(column) * step + (row % 2 == 0 ? 0 : step / 2), y = Double(row) * 14
                circles.moveTo(x - r, y); circles.cubicTo(x - r, y - k, x - k, y - r, x, y - r); circles.cubicTo(x + k, y - r, x + r, y - k, x + r, y)
                circles.cubicTo(x + r, y + k, x + k, y + r, x, y + r); circles.cubicTo(x - k, y + r, x - r, y + k, x - r, y); circles.close()
            }
        }
        fill(circles, 0.9)
        return canvas.png()
    }

    /// Puts a wallpaper behind all chats of every theme, as if it had been chosen.
    public func setWallpaper(_ kind: String, blurred: Bool, settings: SettingsLibrary) {
        func pattern(_ colors: [Int], _ intensity: Int) -> [String: Any] {
            ["kind": "cloud", "name": "light", "type": ["@type": "backgroundTypePattern", "fill": fill(colors), "intensity": intensity, "is_inverted": intensity < 0, "is_moving": false] as [String: Any]]
        }
        func fill(_ colors: [Int]) -> [String: Any] {
            SettingsLibrary.fill(ChatBackground(id: 0, kind: .fill, colors: colors.map { UInt32($0) }, rotation: 45))
        }
        let four = [0x7fa381, 0xfff5c5, 0x336f55, 0xfbe37d]
        let record: [String: Any]
        switch kind {
        case "dots":
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-demo-dots.png")
            if let png = Self.dots() { try? Data(png).write(to: url) }
            record = ["kind": "photo", "path": url.path, "blurred": blurred]
        case "photo": record = ["kind": "photo", "path": FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-demo-wallpaper.png").path, "blurred": blurred]
        case "pattern": record = pattern(four, 50)
        case "dark-pattern": record = pattern(four, -60)
        case "solid-pattern": record = pattern([0xa5c5fb], 40)
        case "gradient": record = ["kind": "cloud", "type": ["@type": "backgroundTypeFill", "fill": fill([0x6c5ce7, 0xfd79a8, 0xffeaa7, 0x74b9ff])] as [String: Any]]
        case "linear": record = ["kind": "cloud", "type": ["@type": "backgroundTypeFill", "fill": fill([0xa5c5fb, 0xf4d9ff])] as [String: Any]]
        case "solid": record = ["kind": "cloud", "type": ["@type": "backgroundTypeFill", "fill": fill([0xf3e4c8])] as [String: Any]]
        default: record = ["kind": kind]
        }
        settings.settings.set(SettingsLibrary.themeWallpapersKey, Dictionary(uniqueKeysWithValues: AppearanceSettings.themes.map { ($0, record) }))
        settings.onWallpaper?()
    }

    /// Cloud wallpapers with their files on disk: the bundled pattern in colours of its own, a drawn photo, fills.
    func installWallpapers() {
        func file(_ id: Int, _ path: String) -> [String: Any] {
            Self.object("file", ["id": id, "size": 1000, "local": Self.object("localFile", ["path": path, "is_downloading_completed": true])])
        }
        func document(_ id: Int, _ path: String, _ type: String) -> [String: Any] {
            Self.object("document", ["file_name": "wallpaper", "mime_type": type, "document": file(id, path)])
        }
        func background(_ id: Int, _ name: String, _ type: [String: Any], _ document: [String: Any]? = nil) -> [String: Any] {
            var fields: [String: Any] = ["id": String(id), "name": name, "is_default": false, "is_dark": false, "type": type]
            if let document { fields["document"] = document }
            return Self.object("background", fields)
        }
        func solid(_ c: Int) -> [String: Any] { Self.object("backgroundFillSolid", ["color": c]) }
        func freeform(_ c: [Int]) -> [String: Any] { Self.object("backgroundFillFreeformGradient", ["colors": c]) }
        func pattern(_ fill: [String: Any], _ intensity: Int) -> [String: Any] {
            Self.object("backgroundTypePattern", ["fill": fill, "intensity": intensity, "is_inverted": false, "is_moving": false])
        }
        let svg = Bundle.module.url(forResource: "builtin-wallpaper", withExtension: "svg", subdirectory: "Mac")?.path ?? ""
        let photo = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-demo-wallpaper.png")
        if let canvas = Canvas(width: 360, height: 640) {
            for i in 0..<64 {
                let t = Double(i) / 63
                let strip = PathBuilder()
                strip.moveTo(0, Double(i) * 10); strip.lineTo(360, Double(i) * 10); strip.lineTo(360, Double(i) * 10 + 11); strip.lineTo(0, Double(i) * 10 + 11); strip.close()
                canvas.fillPath(strip, false, LoomLinux.Color(r: 0.55 + 0.42 * t, g: 0.75 + 0.05 * t, b: 0.95 - 0.35 * t, a: 1))
            }
            for (y, shade) in [(420.0, 0.55), (500.0, 0.4), (570.0, 0.28)] {
                let hill = PathBuilder()
                hill.moveTo(0, y); hill.cubicTo(90, y - 90, 170, y + 40, 230, y - 30); hill.cubicTo(280, y - 80, 330, y - 20, 360, y - 40)
                hill.lineTo(360, 640); hill.lineTo(0, 640); hill.close()
                canvas.fillPath(hill, false, LoomLinux.Color(r: shade * 0.6, g: shade * 0.9, b: shade, a: 1))
            }
            try? Data(canvas.png()).write(to: photo)
        }
        /// Chat themes: an emoji (or a gift) with a look for the day and one for the night.
        func look(_ base: String, _ accent: Int, _ bubbles: [Int], _ colors: [Int], _ intensity: Int) -> [String: Any] {
            let fill = bubbles.count == 1 ? solid(bubbles[0]) : Self.object("backgroundFillGradient", ["top_color": bubbles[0], "bottom_color": bubbles[1], "rotation_angle": 0])
            return Self.object("themeSettings", ["base_theme": Self.object(base), "accent_color": accent, "outgoing_message_fill": fill,
                                                 "background": background(9900 + accent % 97, "theme", pattern(freeform(colors), intensity), document(9062, svg, "application/x-tgwallpattern"))])
        }
        themes = [
            ("🏠", 0x4f9d7c, [0xd9f7be], [0x8dd3b4, 0xd6efb8, 0x7fc4a5, 0xf0f3c1]), ("🐥", 0xd9822b, [0xffe9b8], [0xf7d794, 0xfff3cf, 0xf3b664, 0xffe29a]),
            ("⛄", 0x3a8fd8, [0xcfe9ff], [0xb8dcf8, 0xe9f5ff, 0x9ac9ee, 0xd7ecfb]), ("💜", 0x8b5cf6, [0xb794f6, 0x7c3aed], [0xd9c8fb, 0xf6e8ff, 0xb49bf0, 0xe8d7fd]),
        ].map { name, accent, bubbles, colors in
            Self.object("emojiChatTheme", ["name": name, "light_settings": look("builtInThemeDay", accent, bubbles, colors, 40), "dark_settings": look("builtInThemeTinted", accent, bubbles, colors, -50)])
        }
        let model = Self.object("upgradedGiftModel", ["name": "Demo"])
        var gift: [String: Any] = Self.object("upgradedGift", ["id": "31", "title": "Snow Globe", "name": "SnowGlobe-12", "number": 12, "is_theme_available": true, "used_theme_chat_id": 2002, "model": model])
        func giftTheme() -> [String: Any] {
            Self.object("giftChatTheme", ["gift": gift, "light_settings": look("builtInThemeDay", 0xd6336c, [0xffc9de], [0xffd6e7, 0xfff0f6, 0xf7a8c9, 0xffe3ec], 40),
                                                                                 "dark_settings": look("builtInThemeTinted", 0xd6336c, [0xa61e4d], [0xffd6e7, 0xfff0f6, 0xf7a8c9, 0xffe3ec], -50)])
        }
        server.on("getGiftChatThemes") { _ in TDObject("giftChatThemes", ["themes": [giftTheme()], "next_offset": ""]) }
        server.on("setChatTheme") { [unowned self] request in
            var fields: [String: Any] = ["chat_id": request.int("chat_id") ?? 0]
            if let theme = request.object("theme"), let name = theme.string("name") {
                if theme.type == "inputChatThemeEmoji" { fields["theme"] = Self.object("chatThemeEmoji", ["name": name]) } else {
                    gift["used_theme_chat_id"] = request.int("chat_id") ?? 0
                    fields["theme"] = Self.object("chatThemeGift", ["gift_theme": giftTheme()])
                }
            }
            server.push(TDObject("updateChatTheme", fields))
            return TDObject("ok")
        }
        var all = [
            background(61, "alps", Self.object("backgroundTypeWallpaper", ["is_blurred": false, "is_moving": false]), document(9061, photo.path, "image/png")),
            background(62, "light", pattern(freeform([0xf6eefb, 0xe3f1fd, 0xfdf3e3, 0xe9fbe9]), 30), document(9062, svg, "application/x-tgwallpattern")),
            background(63, "sea", pattern(freeform([0x7fa381, 0xfff5c5, 0x336f55, 0xfbe37d]), 50), document(9063, svg, "application/x-tgwallpattern")),
            background(64, "sky", Self.object("backgroundTypeFill", ["fill": Self.object("backgroundFillGradient", ["top_color": 0xa5c5fb, "bottom_color": 0xf4d9ff, "rotation_angle": 45])])),
            background(65, "sand", Self.object("backgroundTypeFill", ["fill": solid(0xf3e4c8)])),
            background(66, "dusk", Self.object("backgroundTypeFill", ["fill": freeform([0x6c5ce7, 0xfd79a8, 0xffeaa7, 0x74b9ff])])),
        ]
        server.on("getInstalledBackgrounds") { _ in TDObject("backgrounds", ["backgrounds": all]) }
        server.on("searchBackground") { request in
            all.map { TDObject($0) }.first { $0.string("name") == request.string("name") } ?? TDObject("error", ["code": 404, "message": "Not Found"])
        }
        server.on("removeInstalledBackground") { request in
            all.removeAll { TDObject($0).int("id") == request.int("background_id") }
            return TDObject("ok")
        }
        /// What a set request makes: the cloud wallpaper with the type asked for, or a new fill.
        func made(_ request: TDObject) -> [String: Any] {
            let id = request.object("background")?.int("background_id")
            var background = all.first { TDObject($0).int("id") == id } ?? Self.object("background", ["id": "777", "name": "fill"])
            if let type = request.object("type") { background["type"] = type.fields }
            return background
        }
        server.on("setDefaultBackground") { [unowned self] request in
            let background = made(request)
            server.push(TDObject("updateDefaultBackground", ["for_dark_theme": request.bool("for_dark_theme"), "background": background]))
            return TDObject(background)
        }
        server.on("deleteDefaultBackground") { [unowned self] request in
            server.push(TDObject("updateDefaultBackground", ["for_dark_theme": request.bool("for_dark_theme")]))
            return TDObject("ok")
        }
        server.on("setChatBackground") { [unowned self] request in
            var background = made(request)
            if let path = request.object("background")?.object("background")?.string("path") { background["id"] = "778"; background["document"] = document(9078, path, "image/jpeg") }
            server.push(TDObject("updateChatBackground", ["chat_id": request.int("chat_id") ?? 0,
                                                          "background": Self.object("chatBackground", ["background": background, "dark_theme_dimming": request.int("dark_theme_dimming") ?? 0])]))
            return TDObject("ok")
        }
        server.on("deleteChatBackground") { [unowned self] request in
            server.push(TDObject("updateChatBackground", ["chat_id": request.int("chat_id") ?? 0]))
            return TDObject("ok")
        }
        server.on("getBackgroundUrl") { request in TDObject("httpUrl", ["url": "https://t.me/bg/" + (request.string("name") ?? "")]) }
    }
}

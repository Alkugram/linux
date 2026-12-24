import Foundation

/// An sRGB colour with alpha, 0…1.
public struct RGBA: Equatable, Hashable {
    public var r: Double, g: Double, b: Double, a: Double

    public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }

    public init(hex: UInt32, alpha: Double = 1) {
        self.init(Double((hex >> 16) & 0xff) / 255, Double((hex >> 8) & 0xff) / 255, Double(hex & 0xff) / 255, alpha)
    }

    /// `#rrggbb` or `#rrggbbaa`.
    public init?(_ text: String) {
        var s = text
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let value = UInt64(s, radix: 16) else { return nil }
        if s.count == 6 {
            self.init(hex: UInt32(value))
        } else {
            self.init(hex: UInt32(value >> 8), alpha: Double(value & 0xff) / 255)
        }
    }

    /// `#rrggbbaa`, as Loom reads colours in host records.
    public var hex: String {
        func byte(_ v: Double) -> Int { Int((max(0, min(1, v)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x%02x", byte(r), byte(g), byte(b), byte(a))
    }

    public static let white = RGBA(1, 1, 1)
    public static let black = RGBA(0, 0, 0)
    public static let clear = RGBA(0, 0, 0, 0)

    /// Telegram for macOS's `NSColor.lightness` (Colors.swift): Rec. 709 weights over the encoded components.
    public var lightness: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }

    public func withAlpha(_ alpha: Double) -> RGBA { RGBA(r, g, b, alpha) }

    /// `NSColor.highlighted`: the same colour at 0.8 alpha.
    public var highlighted: RGBA { withAlpha(0.8) }

    /// `NSColor.lighter()` / `darker()`: brightness in HSB scaled by 1 ± amount.
    public func lighter(_ amount: Double = 0.15) -> RGBA { scaledBrightness(1 + amount) }
    public func darker(_ amount: Double = 0.15) -> RGBA { scaledBrightness(1 - amount) }

    private func scaledBrightness(_ factor: Double) -> RGBA {
        let maxV = max(r, g, b), minV = min(r, g, b)
        let delta = maxV - minV
        var h = 0.0
        if delta > 0 {
            if maxV == r { h = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
            else if maxV == g { h = (b - r) / delta + 2 }
            else { h = (r - g) / delta + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        let s = maxV == 0 ? 0 : delta / maxV
        let v = min(1, max(0, maxV * factor))
        return RGBA.hsb(h, s, v, a)
    }

    static func hsb(_ h: Double, _ s: Double, _ v: Double, _ a: Double) -> RGBA {
        let i = floor(h * 6), f = h * 6 - i
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        switch Int(i) % 6 {
        case 0: return RGBA(v, t, p, a)
        case 1: return RGBA(q, v, p, a)
        case 2: return RGBA(p, v, t, a)
        case 3: return RGBA(p, q, v, a)
        case 4: return RGBA(t, p, v, a)
        default: return RGBA(v, p, q, a)
        }
    }

    /// `NSColor.mixedWith(_:alpha:)`: this colour moved towards `other` by `alpha`.
    public func mixed(with other: RGBA, _ alpha: Double) -> RGBA {
        RGBA(r * (1 - alpha) + other.r * alpha, g * (1 - alpha) + other.g * alpha, b * (1 - alpha) + other.b * alpha, a * (1 - alpha) + other.a * alpha)
    }

    /// Luma of the colour, as Telegram for macOS's monochrome `ContentFilter` turns colours grey.
    public var luma: RGBA {
        let y = lightness
        return RGBA(y, y, y, a)
    }
}

/// One of Telegram for macOS's built-in palettes, read from `Resources/Palettes/<name>.json`
/// (written by `scripts/export-mac-palettes.py` from ColorPalette.swift), with the derived colours ColorPalette
/// computes.
public struct Palette {
    public internal(set) var name: String
    public let isDark: Bool
    public let parent: String
    public let fields: [String: RGBA]
    /// Colour lists, such as the outgoing bubble's gradient `bubbleBackground_outgoing` (top to bottom).
    public let gradients: [String: [RGBA]]
    /// Off for `withoutBubbles`: messages stand in a plain list on the page.
    public let bubbled: Bool

    /// The wallpaper the palette brings (PaletteWallpaper): "none" is the list's plain colour, "builtin" the stock pattern, else a
    /// colour or a wallpaper's link.
    public var ownWallpaper: String

    public init(name: String, isDark: Bool, parent: String, fields: [String: RGBA], gradients: [String: [RGBA]] = [:], bubbled: Bool = true) {
        self.bubbled = bubbled
        ownWallpaper = parent == "dayClassic" ? "builtin" : "none"
        self.name = name; self.isDark = isDark; self.parent = parent; self.fields = fields; self.gradients = gradients
    }

    public init(json data: Data) throws {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let colors = object["colors"] as? [String: String] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var fields: [String: RGBA] = [:]
        for (key, value) in colors { fields[key] = RGBA(value) }
        var gradients: [String: [RGBA]] = [:]
        for (key, value) in object["gradients"] as? [String: [String]] ?? [:] { gradients[key] = value.compactMap(RGBA.init) }
        self.init(name: object["name"] as? String ?? "", isDark: object["isDark"] as? Bool ?? false,
                  parent: object["parent"] as? String ?? "day", fields: fields, gradients: gradients)
    }

    public subscript(_ field: String) -> RGBA { fields[field] ?? .clear }

    /// The outgoing bubble's fill, top to bottom; one colour means a flat fill.
    public var outgoingBubble: [RGBA] {
        let stops = gradients["bubbleBackground_outgoing"] ?? []
        return stops.isEmpty ? [self["accent"]] : stops
    }

    public var isMonochrome: Bool { parent == "monochrome" || parent == "monochromeDark" }

    public var accent: RGBA { self["accent"] }
    public var background: RGBA { self["background"] }
    public var text: RGBA { self["text"] }

    /// `ColorPalette.computeUnderSelectedColor`.
    public var underSelectedColor: RGBA {
        if isMonochrome, abs(accent.lightness - background.lightness) > 0.5 { return background }
        return Palette.onFillColor(accent)
    }

    public var listSelectionBackground: RGBA {
        isMonochrome ? Palette.monochromeGray(isDark ? 0.38 : 0.91) : self["accentSelect"]
    }

    public var listSelectionText: RGBA { isMonochrome ? text : underSelectedColor }
    public var listSelectionGrayText: RGBA { isMonochrome ? self["darkGrayText"] : underSelectedColor }
    public var hasSubtleListSelection: Bool { isMonochrome }

    /// `ColorPalette.onFillColor`: white or black text on a fill, by APCA contrast.
    public static func onFillColor(_ fill: RGBA) -> RGBA {
        func luminance(_ c: RGBA) -> Double {
            let y = 0.2126729 * pow(c.r, 2.4) + 0.7151522 * pow(c.g, 2.4) + 0.0721750 * pow(c.b, 2.4)
            return y < 0.022 ? y + pow(0.022 - y, 1.414) : y
        }
        func contrast(text: RGBA, background: RGBA) -> Double {
            let textY = luminance(text), backgroundY = luminance(background)
            if abs(backgroundY - textY) < 0.0005 { return 0 }
            if backgroundY > textY {
                let sapc = (pow(backgroundY, 0.56) - pow(textY, 0.57)) * 1.14
                return sapc < 0.1 ? 0 : (sapc - 0.027) * 100
            }
            let sapc = (pow(backgroundY, 0.65) - pow(textY, 0.62)) * 1.14
            return sapc > -0.1 ? 0 : (sapc + 0.027) * 100
        }
        let onWhite = abs(contrast(text: .white, background: fill))
        let onBlack = abs(contrast(text: .black, background: fill))
        return onWhite < 45 && onBlack > onWhite + 15 ? .black : .white
    }

    /// ColorPalette.swift's `monochromeGray`.
    public static func monochromeGray(_ lightness: Double) -> RGBA {
        let linear = lightness * lightness * lightness
        let encoded = linear <= 0.0031308 ? 12.92 * linear : 1.055 * pow(linear, 1 / 2.4) - 0.055
        let value = max(0, min(255, (encoded * 255).rounded()))
        return RGBA(value / 255, value / 255, value / 255)
    }

    /// The colour names Loom documents use, as `LoomTheme.telegram` (LoomUIContextExtensions.swift) fills them.
    public var loomColors: [String: RGBA] {
        let premium = [RGBA(hex: 0x6b93ff), RGBA(hex: 0x976fff), RGBA(hex: 0xe46ace)]
        let subtle = hasSubtleListSelection
        var colors: [String: RGBA] = [
            "text": text, "secondary": self["grayText"], "grayText": self["grayText"], "listGray": self["listGrayText"], "muted": self["listGrayText"],
            "accent": accent, "accentText": underSelectedColor, "premiumAccent": premium[1],
            "background": self["listBackground"], "groupedBackground": self["listBackground"], "card": background,
            "chatBadge": self["badge"], "chatBadgeMuted": self["badgeMuted"],
            "badgeOnAccent": accent.lightness > 0.8 ? .black : .white,
            "chatListBannerPress": self["grayForeground"].withAlpha(0.1),
            "pickerSearch": self["vibrant"].mixed(with: .black, 0.1),
            "suggestionBorder": self["border"], "suggestionPressed": self["grayTransparent"], // settings.language.suggestion
            "surface": self["grayBackground"], "separator": self["border"], "track": self["grayForeground"], "tabFill": text.withAlpha(isDark ? 0.1 : 0.075), // GlassTabsView
            "progressTrack": self["grayUI"], "disabledTrack": self["grayTransparent"], "highlight": self["grayHighlight"],
            "red": self["redUI"], "green": self["greenUI"], "link": self["link"], "selection": self["selectText"],
            "focus": self["focusAnimationColor"], "grayIcon": self["grayIcon"], "accentIcon": self["accentIcon"],
            "indicator": self["indicatorColor"], "accentSelect": self["accentSelect"],
            "listSelection": listSelectionBackground, "listSelectionText": listSelectionText, "listSelectionGray": listSelectionGrayText,
            "chatBadgeSelected": subtle ? self["badge"] : underSelectedColor,
            "chatBadgeSelectedText": subtle ? background : self["accentSelect"],
            "chatHolderSelected": subtle ? self["grayText"].withAlpha(0.15) : underSelectedColor,
            "chatHolderSelectedText": subtle ? self["grayText"] : self["accentSelect"],
            "chatPillSelected": subtle ? accent : underSelectedColor,
            "chatPillSelectedText": subtle ? underSelectedColor : self["accentSelect"],
            "premiumViolet": premium[1], "darkenedGreen": self["greenUI"].darker(), "surfaceDarker": self["grayBackground"].darker(),
            "cardLighter": background.lighter(), "accentHighlight": accent.highlighted, "avatarOrange": self["peerAvatarOrangeBottom"],
            "premiumGradientStart": premium[0], "premiumGradientEnd": premium[2],
            "white": .white, "black": .black, "clear": .clear, "gray": self["grayText"], "blue": accent,
            "orange": RGBA(hex: 0xff9500), "purple": RGBA(hex: 0xaf52de), "pink": RGBA(hex: 0xff2d55),
            "indigo": RGBA(hex: 0x5856d6), "teal": RGBA(hex: 0x30b0c7), "yellow": RGBA(hex: 0xffcc00),
            // The accent editor (CustomAccentColorModalController).
            "accentModalBackground": background, "accentStrip": self["grayBackground"],
            "chartLightBlue": RGBA(hex: 0x5ac8fa), "chartBlue": RGBA(hex: 0x3478f6), "chartGreen": RGBA(hex: 0x34c759),
        ]
        for (key, color) in fields where key.hasPrefix(PaletteSkin.loomKey) { colors[String(key.dropFirst(PaletteSkin.loomKey.count))] = color }
        return colors
    }

    /// The font sizes `LoomTheme.telegram` sets.
    public static let loomFontSizes: [String: (Double, String)] = [
        "largeTitle": (18, "semibold"), "title": (15, "medium"), "title2": (14, "medium"), "headline": (13, "medium"),
        "body": (13, "regular"), "row": (14, "regular"), "callout": (12, "regular"), "subheadline": (12, "regular"),
        "caption": (11.5, "regular"), "footnote": (11, "regular"),
        "chatListFolderTag": (10, "bold"),
        // The list's search and the quick switcher (mac6-search).
        "chatListSearchTitle": (14, "medium"), "chatListSearchDate": (12, "regular"), "chatListSearchText": (13, "regular"),
        "chatListMiniApp": (13, "medium"), "chatListMonoForum": (11, "regular"),
        "chatListSearchApprovalTitle": (15, "medium"), "chatListSearchApprovalQuery": (15, "regular"),
        "quickSwitcherDescription": (11, "regular"),
        "suggestionTitle": (14, "regular"), "suggestionSubtitle": (13, "regular"),
    ]
}

extension Palette {
    /// The palettes shipped with the app: day, dayClassic, nightAccent, dark, monochrome, monochromeDark.
    public static func builtIn(_ name: String) -> Palette? { plain(name).map { PaletteSkin.current?.over($0) ?? $0 } }

    /// The Mac's own, whatever skin is worn.
    static func plain(_ name: String) -> Palette? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Palettes"),
              let data = try? Data(contentsOf: url) else { return nil }
        // Known by its file's name: the Mac's "dark" calls itself "Dark", which would not be found again.
        var palette = try? Palette(json: data)
        palette?.name = name
        return palette
    }
}

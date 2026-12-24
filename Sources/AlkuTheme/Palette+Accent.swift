import Foundation

/// An accent the user picked: the accent colour and the outgoing bubbles' colours (none: worked out from the accent).
public struct PaletteAccent: Equatable {
    public var color: RGBA
    public var messages: [RGBA]
    public init(_ color: RGBA, _ messages: [RGBA] = []) {
        self.color = color.withAlpha(1)
        self.messages = messages.map { $0.withAlpha(1) }
    }
}

extension RGBA {
    /// Hue, saturation and brightness, 0…1.
    public var hsb: (h: Double, s: Double, b: Double) {
        let most = max(r, g, b), least = min(r, g, b), d = most - least
        guard d > 0 else { return (0, 0, most) }
        let h = most == r ? (g - b) / d : most == g ? 2 + (b - r) / d : 4 + (r - g) / d
        return (((h / 6).truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1), d / most, most)
    }

    /// `NSColor.withMultiplied(hue:saturation:brightness:)`.
    func multiplied(_ hue: Double, _ saturation: Double, _ brightness: Double) -> RGBA {
        let c = hsb
        func clamp(_ v: Double) -> Double { max(0, min(1, v)) }
        return RGBA.hsb(clamp(c.h * hue), clamp(c.s * saturation), clamp(c.b * brightness), a)
    }

    /// `#rrggbb`, as the pages' colour fields write it.
    public var rgbHex: String { String(hex.prefix(7)) }
}

extension Palette {
    /// The accents Telegram for macOS offers with each built-in theme (ColorPalette.swift's `accentList`).
    public static func accents(_ theme: String) -> [PaletteAccent] {
        let common: [UInt32] = [0xf83b4c, 0xff7519, 0xeba239, 0x29b327, 0x00c2ed, 0x7748ff, 0xff5da2]
        switch theme {
        case "dayClassic":
            let pairs: [(UInt32, UInt32)] = [(0x2481cc, 0xdcf8c6), (0x5a9e29, 0xdcf8c6), (0xf55783, 0xd6f5ff), (0x7e5fe5, 0xf5e2ff),
                                             (0xff5fa9, 0xfff4d7), (0x199972, 0xfffec7), (0x009eee, 0x94fff9)]
            return pairs.map { PaletteAccent(RGBA(hex: $0.0), [RGBA(hex: $0.1), RGBA(hex: $0.1)]) }
        case "day": return ([0x2481cc] + common).map { PaletteAccent(RGBA(hex: $0)) }
        case "nightAccent": return ([0x2ea6ff] + common).map { PaletteAccent(RGBA(hex: $0)) }
        default: return []
        }
    }

    /// `ColorPalette.withAccentColor`: the palette with another accent; the night theme takes its whole tone from it.
    public func withAccent(_ accent: PaletteAccent) -> Palette {
        var f = fields.filter { !PaletteSkin.followsAccent($0.key) }, gradients = gradients
        let color = accent.color, hsb = color.hsb
        let tone = RGBA.hsb(hsb.h, hsb.s, max(hsb.b, 0.18), 1)
        if name == "nightAccent" {
            func t(_ s: Double, _ b: Double) -> RGBA { tone.multiplied(1.024, s, b) }
            f["background"] = t(0.585, 0.25)
            f["border"] = t(0.585, 0.3)
            f["grayForeground"] = t(0.573, 0.18)
            f["grayBackground"] = t(0.573, 0.18)
            f["bubbleBackground_incoming"] = t(0.573, 0.28)
            f["bubbleBorder_incoming"] = t(0.573, 0.38)
            f["bubbleBackgroundHighlight_incoming"] = t(0.573, 0.38)
            f["chatBackground"] = t(0.570, 0.14)
            f["selectMessage"] = t(0.570, 0.3)
            f["listBackground"] = t(0.572, 0.16)
            f["grayHighlight"] = t(0.585, 0.25).darker(0.08)
        }
        for key in ["accent", "accentSelect", "accentIcon", "badge", "fileActivityBackground", "waveformForeground", "webPreviewActivity", "chatReplyTitle",
                    "chatReplyTitleBubble_incoming", "waveformForegroundBubble_incoming", "fileActivityBackgroundBubble_incoming", "link", "linkBubble_incoming"] where fields[key] != nil {
            f[key] = color
        }
        f["waveformBackgroundBubble_incoming"] = color.withAlpha(0.6)
        f["fileActivityForegroundBubble_incoming"] = .white

        // The outgoing bubbles, and their texts: dark on a light bubble, white on a dark one.
        var tint = accent.messages.first ?? color
        if accent.messages.isEmpty {
            if parent == "dayClassic" { tint = RGBA.hsb(tone.hsb.h, tone.hsb.s > 0 && tone.hsb.b > 0 ? 0.14 : 0, 0.79 + tone.hsb.b * 0.21, 1) }
        } else {
            tint = accent.messages.reduce(accent.messages[0]) { $0.mixed(with: $1, 0.5) }
        }
        let bubble = accent.messages.isEmpty ? [tint] : accent.messages
        gradients["bubbleBackground_outgoing"] = bubble
        f["bubbleBackground_outgoing"] = bubble[0]
        f["bubbleBorder_outgoing"] = tint.withAlpha(0.7)
        f["bubbleBackgroundHighlight_outgoing"] = tint.multiplied(1.024, 0.9, 0.9)
        let primary, secondary: RGBA
        if bubble[0].lightness > 0.75 {
            let tone = bubble[0].multiplied(1.344 * 0.75, 4.554 * 1.1, 0.549)
            primary = .black
            secondary = tone.withAlpha(0.8)
            f["fileActivityForegroundBubble_outgoing"] = .white
            f["fileActivityBackgroundBubble_outgoing"] = tone
            f["webPreviewActivityBubble_outgoing"] = tone
            f["waveformBackgroundBubble_outgoing"] = tone.withAlpha(0.4)
            f["waveformForegroundBubble_outgoing"] = tone.withAlpha(0.8)
            f["selectTextBubble_outgoing"] = bubble[0].lighter(0.2)
            f["linkBubble_outgoing"] = secondary
            f["accentIconBubble_outgoing"] = secondary
            f["chatReplyTextEnabledBubble_outgoing"] = primary
        } else {
            primary = .white
            secondary = .white
            f["fileActivityForegroundBubble_outgoing"] = color
            f["fileActivityBackgroundBubble_outgoing"] = .white
            f["webPreviewActivityBubble_outgoing"] = .white
            // The Mac clears these and draws the wave in the bubble's text colour; here the colours carry it.
            f["waveformBackgroundBubble_outgoing"] = RGBA.white.withAlpha(0.6)
            f["waveformForegroundBubble_outgoing"] = .white
            f["linkBubble_outgoing"] = .white
            f["accentIconBubble_outgoing"] = .white
            f["chatReplyTextEnabledBubble_outgoing"] = .white
        }
        for key in ["textBubble_outgoing", "monospacedPreBubble_outgoing", "monospacedCodeBubble_outgoing"] { f[key] = primary }
        for key in ["grayTextBubble_outgoing", "grayIconBubble_outgoing", "chatReplyTextDisabledBubble_outgoing", "chatReplyTitleBubble_outgoing"] { f[key] = secondary }
        return Palette(name: name, isDark: isDark, parent: parent, fields: f, gradients: gradients)
    }

    /// The palette a chat without bubbles is drawn with: every message on the page itself, in the page's colours.
    public var withoutBubbles: Palette {
        var f = fields
        for side in ["incoming", "outgoing"] {
            f["bubbleBackground_" + side] = self["chatBackground"]
            f["bubbleBorder_" + side] = .clear
            for (bubble, page) in [("textBubble", "text"), ("grayTextBubble", "grayText"), ("grayIconBubble", "grayIcon"), ("linkBubble", "link"), ("accentIconBubble", "accentIcon"),
                                   ("monospacedPreBubble", "monospacedPre"), ("monospacedCodeBubble", "monospacedCode"), ("webPreviewActivityBubble", "webPreviewActivity"),
                                   ("fileActivityBackgroundBubble", "fileActivityBackground"), ("fileActivityForegroundBubble", "fileActivityForeground"),
                                   ("waveformBackgroundBubble", "waveformBackground"), ("waveformForegroundBubble", "waveformForeground"),
                                   ("chatReplyTitleBubble", "chatReplyTitle"), ("chatReplyTextEnabledBubble", "chatReplyTextEnabled"),
                                   ("chatReplyTextDisabledBubble", "chatReplyTextDisabled"), ("redBubble", "redUI"), ("greenBubble", "greenUI"), ("selectTextBubble", "selectText")] {
                if let color = fields[page] { f[bubble + "_" + side] = color }
            }
        }
        // The delivery checks stand on the page.
        f["grayIconBubble_outgoing"] = self["accentIcon"]
        var gradients = gradients
        gradients["bubbleBackground_outgoing"] = [self["chatBackground"]]
        return Palette(name: name, isDark: isDark, parent: parent, fields: f, gradients: gradients, bubbled: false)
    }

    /// Whether pictures turn grey with a monochrome theme (Appearance ▸ Monochrome content; off at first, as on the Mac).
    public static var greysContent = false
    public var filtersContent: Bool { isMonochrome && Palette.greysContent }

    /// The Mac's `.palette` file (`ColorPalette.toString`).
    public var exported: String {
        func hex(_ c: RGBA) -> String { c.a < 1 ? "\(c.rgbHex):\((c.a * 100).rounded() / 100)" : c.rgbHex }
        var lines = ["isDark = \(isDark ? 1 : 0)", "tinted = \(name == "nightAccent" ? 1 : 0)", "name = \(name)",
                     "//Fallback for parameters which didn't define. Available values: day, dayClassic, dark, nightAccent",
                     "parent = \(parent)", "copyright = Telegram"]
        for (key, color) in fields.sorted(by: { $0.key < $1.key }) where key != "bubbleBackground_outgoing" && !key.hasPrefix(PaletteSkin.loomKey) { lines.append("\(key) = \(hex(color))") }
        lines.append("bubbleBackground_outgoing = " + outgoingBubble.map(hex).joined(separator: ","))
        lines.append("wallpaper = \(ownWallpaper)")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Reads such a file (`importPalette`): what it does not name comes from its parent.
    public init?(exported text: String) {
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) where !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { values[parts[0]] = parts[1] }
        }
        guard let name = values["name"], !name.isEmpty else { return nil }
        let parents = ["dayClassic", "day", "dark", "nightAccent", "monochrome", "monochromeDark"]
        let parent = values["parent"].flatMap { parents.contains($0) ? $0 : nil } ?? "dayClassic"
        guard let base = Palette.plain(parent) else { return nil }
        // "#rrggbb", "#rrggbb:0.5"; Telegram for macOS takes the last six digits.
        func color(_ text: String) -> RGBA? {
            let parts = text.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let digits = parts.first?.suffix(6), digits.count == 6, let hex = UInt32(digits, radix: 16) else { return nil }
            guard parts.count == 2 else { return RGBA(hex: hex) }
            return Double(parts[1]).map { RGBA(hex: hex, alpha: max(0, min(1, $0))) }
        }
        var fields = base.fields, gradients = base.gradients
        for (key, value) in values { if fields[key] != nil, let color = color(value) { fields[key] = color } }
        if let old = values["blueIcon"].flatMap(color), values["accentIcon"] == nil { fields["accentIcon"] = old }
        var bubble = (values["bubbleBackground_outgoing"] ?? "").split(separator: ",").compactMap { color(String($0)) }
        if bubble.isEmpty { bubble = ["bubbleBackgroundTop_outgoing", "bubbleBackgroundBottom_outgoing"].compactMap { values[$0].flatMap(color) } }
        if !bubble.isEmpty { gradients["bubbleBackground_outgoing"] = bubble; fields["bubbleBackground_outgoing"] = bubble[0] }
        self.init(name: name, isDark: values["isDark"] == "1", parent: parent, fields: fields, gradients: gradients)
        if let wallpaper = values["wallpaper"], !wallpaper.isEmpty { ownWallpaper = wallpaper }
    }

    public func named(_ name: String) -> Palette {
        let line = name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        var palette = Palette(name: line.isEmpty ? "Theme" : line, isDark: isDark, parent: parent, fields: fields, gradients: gradients, bubbled: bubbled)
        palette.ownWallpaper = ownWallpaper
        return palette
    }
}

import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore
import TDClient

/// A coloured profile, as the Mac draws it (PeerInfoHeaderPalette, PeerInfoCardAppearance): the owner's profile colour or
/// that of the collectible worn as status fills the page, the cards are a darker tone of it, the texts are white.
public struct ProfileLook: Equatable {
    /// The gradient's upper and lower colours.
    let first: RGBA, edge: RGBA
    /// The status under the name.
    let status: RGBA
    let isGift: Bool
    /// The custom emoji strewn round the photo, in this colour; 0: none.
    let pattern: Int64
    let patternColor: RGBA
    let fill: RGBA, label: RGBA
    /// The page's colours in place of the theme's.
    public let palette: Palette
    /// Tells one look from another.
    public let key: String

    public static func == (a: ProfileLook, b: ProfileLook) -> Bool { a.key == b.key }

    /// `raw`: the user or chat. nil: the page is plain.
    init?(_ raw: TDObject?, colors: AccountColors, base: Palette) {
        guard let raw else { return nil }
        func color(_ object: TDObject, _ name: String) -> RGBA { RGBA(hex: UInt32(truncatingIfNeeded: object.int(name) ?? 0) & 0xffffff) }
        var first: RGBA, edge: RGBA, status = RGBA.white.withAlpha(0.6), ink = RGBA.black, id = raw.int("profile_background_custom_emoji_id") ?? 0
        if let worn = raw.object("emoji_status")?.object("type"), worn.type == "emojiStatusTypeUpgradedGift", let tones = worn.object("backdrop_colors") {
            first = color(tones, "center_color"); edge = color(tones, "edge_color")
            status = color(tones, "text_color").withAlpha(0.75); ink = color(tones, "symbol_color")
            id = worn.int("symbol_custom_emoji_id") ?? 0
            isGift = true
        } else if let found = colors.profile(Int(raw.int("profile_accent_color_id") ?? -1), dark: base.isDark), let main = found.background.first {
            edge = RGBA(hex: main); first = found.background.count > 1 ? RGBA(hex: found.background[1]) : edge
            isGift = false
        } else { return nil }
        if base.filtersContent { first = first.luma; edge = edge.luma; status = status.luma; ink = ink.luma }
        self.first = first; self.edge = edge; self.status = status
        pattern = id
        patternColor = isGift ? ink : .black
        (fill, label) = Self.card(edge)
        palette = Self.colored(base, fill: fill, label: label, edge: edge)
        key = [first, edge, status, ink].map(\.hex).joined() + "|\(id)|\(base.name)|\(base.isDark)"
    }

    /// The bar over the large photo: white on dark glass, whatever the page's colours are.
    init(overPhoto base: Palette) {
        first = .black; edge = .black; status = .white; isGift = false; pattern = 0; patternColor = .black
        fill = RGBA(0.1, 0.1, 0.1); label = RGBA.white.withAlpha(0.75)
        palette = Self.colored(base, fill: fill, label: label, edge: edge)
        key = "photo|\(base.name)|\(base.isDark)"
    }

    /// Top, 306 and 437 points down.
    var gradient: [RGBA] {
        let top = first.mixed(with: .black, 0.085)
        return [top, top.mixed(with: edge, 0.75), edge]
    }

    /// controlTint: the glass of the round buttons.
    var control: RGBA {
        let high = max(first.r, first.g, first.b), low = min(first.r, first.g, first.b)
        guard high > 0 else { return RGBA(0.1, 0.1, 0.1, 0.84) }
        let saturation = (high - low) / high, value = min(1, high * 1.28), wanted = min(1, saturation * 1.18)
        func channel(_ c: Double) -> Double { saturation == 0 ? value : value * (1 - wanted * (1 - c / high) / saturation) }
        return RGBA(channel(first.r), channel(first.g), channel(first.b), 0.84)
    }

    // MARK: - PeerInfoCardAppearance

    static func luminance(_ c: RGBA) -> Double {
        func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
    }
    private static func overlay(_ c: RGBA, _ source: Double, _ amount: Double) -> RGBA {
        func one(_ d: Double) -> Double {
            let blended = d <= 0.5 ? 2 * d * source : 1 - 2 * (1 - d) * (1 - source)
            return d + (blended - d) * amount
        }
        return RGBA(one(c.r), one(c.g), one(c.b))
    }
    static func card(_ edge: RGBA) -> (fill: RGBA, label: RGBA) {
        let light = luminance(edge), lightness = light > 0.008856 ? 116 * pow(light, 1.0 / 3) - 16 : 903.3 * light
        let x = min(max((lightness - 52) / 14, 0), 1)
        let fill = lightness < 26 ? edge.mixed(with: .white, 0.06) : overlay(edge, 0, 0.12).mixed(with: .black, 0.06 + 0.048 * x * x * (3 - 2 * x))
        let soft = overlay(overlay(fill, 1, 1), 1, 0.5)
        var label = soft, step = 0.0
        func saturation(_ c: RGBA) -> Double { let high = max(c.r, c.g, c.b); return high == 0 ? 0 : (high - min(c.r, c.g, c.b)) / high }
        while step < 0.7, saturation(label) > 0.3 || (luminance(label) + 0.05) / (luminance(fill) + 0.05) < 3.5 {
            step += 0.02
            label = soft.mixed(with: .white, step)
        }
        return (fill, label)
    }

    private static func colored(_ base: Palette, fill: RGBA, label: RGBA, edge: RGBA) -> Palette {
        var fields = base.fields
        for name in ["text", "link"] { fields[name] = .white }
        for name in ["grayText", "listGrayText", "darkGrayText", "accent", "accentIcon", "grayIcon"] { fields[name] = label }
        fields["background"] = fill
        fields["listBackground"] = edge
        fields["border"] = RGBA.white.withAlpha(0.15)
        for name in ["grayBackground", "grayForeground"] { fields[name] = fill.mixed(with: .white, 0.1) }
        for name in ["grayTransparent", "grayHighlight"] { fields[name] = RGBA.white.withAlpha(0.1) }
        // Not monochrome: its greys would paint over the tones, which are grey already.
        return Palette(name: base.name, isDark: true, parent: base.isDark ? "dark" : "day", fields: fields, gradients: base.gradients, bubbled: base.bubbled)
    }
}

extension AppTheme {
    /// A page in other colours: its own icons, everything else drawn as elsewhere.
    public func colored(_ palette: Palette) -> (theme: LoomTheme, icons: IconStore) {
        let own = AppTheme(palette: palette, scale: scale)
        own.avatars = avatars
        own.generated = generated
        own.generated["peerRows"] = { [icons = own.icons] in ProfileLook.rowIcon($0, icons) }
        own.generated["peerActions"] = { [icons = own.icons, scale] in ProfilePills.image($0, icons, scale: scale) }
        own.wallpaper = wallpaper
        // The provider asks the theme it was made with: it lives as long as the views' theme does.
        return (own.loomTheme, own.icons)
    }
}

extension ProfileLook {
    /// "peerRows:<copy|gift|qr>.<colour>"
    public static func rowIcon(_ name: String, _ icons: IconStore) -> LoomCGImage? {
        icons.image("icon.peerRow." + (name.dropFirst(9).split(separator: ".").first ?? "copy"))
    }
}

extension ProfileLibrary {
    /// The page's colours: the theme's, or those of a coloured profile.
    public func palette() -> Palette { look?.palette ?? appPalette() }

    /// What the profile's colour is now.
    func makeLook() -> ProfileLook? {
        // Saved Messages has no colour of its own.
        guard isOpen, !(kind == .saved && current?.fromChat == true) else { return nil }
        return ProfileLook(userId != nil ? userRaw : chat?.raw, colors: AccountColors(account.store), base: appPalette())
    }

    // MARK: - The emoji round the photo (PeerInfoSpawnEmojiView)

    /// The Mac's patternScaleValueAt with its curve (0.6, 0, 0.4, 1).
    static func patternScale(_ fraction: Double, _ t: Double) -> Double {
        let window = 0.8
        let effective = min(1, max(0, (fraction - t * (1 - window)) / window))
        var low = 0.0, high = 1.0
        func bezier(_ s: Double, _ a: Double, _ b: Double) -> Double { 3 * (1 - s) * (1 - s) * s * a + 3 * (1 - s) * s * s * b + s * s * s }
        for _ in 0..<20 { let mid = (low + high) / 2; if bezier(mid, 0.6, 0.4) < effective { low = mid } else { high = mid } }
        return bezier((low + high) / 2, 0, 1)
    }

    /// alkugram.profile.pattern.loom's items while the page is scrolled by `offset`.
    /// `spread`: how far they have come out from behind the photo.
    func patternRecord(offset: Double, spread: Double = 1) -> Value {
        guard let look, look.pattern != 0 else { return .list([]) }
        let collapse = min(1, max(0, 0.341 + offset / 224) - 0.341) / 0.659
        guard collapse < 1, spread > 0, !isPhotoOpen else { return .list([]) }
        let media = CustomEmoji.media(look.pattern) + String(look.patternColor.withAlpha(1).hex.prefix(7))
        let cx = width / 2, cy = 82.0
        var items: [Value] = []
        for row in 0..<4 {
            for i in 0..<8 {
                let full = 80 + 28 * Double(row), angle = -Double.pi / 2 + Double(i) * .pi / 4 + (row % 2 == 1 ? .pi / 8 : 0)
                let gather = Self.patternScale(collapse, min(1, full / 140)), distance = full + (20 - full) * gather
                let noise = abs(sin(Double(row * 8 + i + 1) * 12.9898) * 43758.5453).truncatingRemainder(dividingBy: 1)
                let side = (26 * (0.7 + 0.3 * noise)).rounded(.down)
                let x = cos(angle) * distance * spread, y = sin(angle) * distance * spread
                var alpha = (1 - Double(row) / 5) * (1 - gather)
                alpha *= look.isGift ? 0.5 : 0.35 * max(0.25, 1 - hypot(x / 190, y / 90) / 2.0.squareRoot())
                items.append(.record(["id": .int(row * 8 + i), "media": .string(media), "side": .num(side), "x": .num((cx + x - side / 2).rounded()), "y": .num((cy + y - side / 2).rounded()),
                                      "scale": .num(1 - 0.6 * gather), "alpha": .num(alpha)]))
            }
        }
        return .list(items)
    }
}

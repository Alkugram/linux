import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore

extension RGBA {
    public var loom: LoomCGColor { LoomCGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var canvas: LoomLinux.Color { LoomLinux.Color(r: r, g: g, b: b, a: a) }
}

/// Builds the `LoomTheme` Telegram for macOS builds in `LoomTheme.telegram`, from one of its palettes, and answers
/// image names: icons from `Resources/Icons` tinted with palette colours, and avatars.
public final class AppTheme {
    public private(set) var palette: Palette
    public let icons: IconStore
    public var avatars: ((String) -> LoomCGImage?)?
    /// Other generated images, by name prefix (`bubble:` from the history).
    public var generated: [String: (String) -> LoomCGImage?] = [:]
    public let scale: Double

    /// Loom keeps drawn images by name, text colour and image scale, for all themes together: two palettes with one accent
    /// would show each other's icons. A scale that differs in its last digits keeps them apart.
    private static var serial = 0
    private var stamp = 0
    private func restamp() { AppTheme.serial += 1; stamp = AppTheme.serial }

    public init(palette: Palette, scale: Double = 2) {
        defer { restamp() }
        self.palette = palette
        self.scale = scale
        self.icons = IconStore(palette: palette, scale: scale)
        let icons = icons
        generated["tagShape"] = { icons.tagShape($0) }
    }

    /// Another palette (Settings ▸ Appearance): icons are tinted again and `loomTheme` answers with its colours.
    public func setPalette(_ palette: Palette) {
        self.palette = palette
        icons.setPalette(palette)
        restamp()
    }

    /// The chat's wallpaper as `Wallpaper()` of a page draws it (settings' previews): a picture and its size.
    public var wallpaper: (() -> (image: LoomCGImage, size: CGSize)?)?

    public var loomTheme: LoomTheme {
        var colors: [String: LoomCGColor] = [:]
        for (name, color) in palette.loomColors { colors[name] = color.loom }
        var fonts: [String: (CGFloat, String)] = [:]
        for (name, value) in Palette.loomFontSizes { fonts[name] = (CGFloat(value.0), value.1) }
        let icons = self.icons
        let avatars = self.avatars
        var theme = LoomTheme(colors: colors, fontSizes: fonts, isDark: palette.isDark, images: { name in
            if name.hasPrefix("avatar:") { return avatars?(name) }
            // Looked up at the time of drawing: a feature may add its images after this theme was made.
            if let colon = name.firstIndex(of: ":"), let provider = self.generated[String(name[..<colon])] { return provider(name) }
            return icons.image(name)
        })
        theme.imageScale = CGFloat(scale * (1 + Double(stamp) * 1e-10))
        if let wallpaper {
            let base = palette["chatBackground"].loom
            // One colour under a whole picture: Loom lays the "pattern" over it as it is.
            theme.wallpaperProvider = { (wallpaper().map { .pattern($0.image, size: $0.size, colors: [base], intensity: 100, rotation: 0) } ?? .color(base), 0) }
        }
        return theme
    }
}

/// Icons exported from Telegram for macOS (`scripts/export-mac-icons.py`): alpha masks at 1x and 2x plus
/// `icons.json`, which names the palette colour the Mac tints each with, and the layers of composed icons.
public final class IconStore {
    struct Layer: Decodable {
        let file: String
        let tint: String?
    }
    struct Entry: Decodable {
        let file: String
        let tint: String?
        let layers: [Layer]?
    }
    struct Manifest: Decodable {
        let icons: [String: Entry]
    }

    private(set) var palette: Palette
    func color(_ name: String) -> RGBA { palette[name] }
    let scale: Double
    private var entries: [String: Entry] = [:]
    private var cache: [String: LoomCGImage] = [:]
    private var missing = Set<String>()

    init(palette: Palette, scale: Double) {
        self.palette = palette
        self.scale = scale
        if let url = Bundle.module.url(forResource: "icons", withExtension: "json", subdirectory: "Icons"),
           let data = try? Data(contentsOf: url),
           let manifest = try? JSONDecoder().decode(Manifest.self, from: data) {
            entries = manifest.icons
            // The warning beside Notifications in Settings goes grey with the other icons there.
            entries["icon.settings.notificationsDenied"] = entries["icon.messageSentFailed"]
            // A skin's colours for icons of one layer.
            for (name, role) in Skin.current?.iconRoles ?? [:] {
                for key in [name, "icon." + name] { if let entry = entries[key], entry.layers == nil, palette.iconTint(role) != nil { entries[key] = Entry(file: entry.file, tint: role, layers: nil) } }
            }
        }
    }

    func setPalette(_ palette: Palette) {
        self.palette = palette
        cache.removeAll()
    }

    /// Icons a feature draws itself, by name (GiftArt); made again with each palette.
    public var drawn: [String: (Palette) -> LoomCGImage?] = [:]

    public func image(_ name: String) -> LoomCGImage? {
        if let image = cache[name] { return image }
        if let image = drawn[name]?(palette) { cache[name] = image; return image }
        // "<name>@#<colour>": the icon in that colour instead of its own.
        let parts = name.components(separatedBy: "@#")
        guard var result = parts.count == 2 ? pixels(parts[0], tint: "#" + parts[1]) : pixels(name) else { return nil }
        // Settings icons are drawn grey in the monochrome themes (the Mac's settingsIcon → monochromeIcon).
        if palette.isMonochrome, ["icon.settings.", "icon.notify.", "icon.privacy."].contains(where: { name.hasPrefix($0) }), !name.hasSuffix("Active") {
            for i in stride(from: 0, to: result.pixels.count, by: 4) {
                let gray = UInt8((0.114 * Double(result.pixels[i]) + 0.587 * Double(result.pixels[i + 1]) + 0.299 * Double(result.pixels[i + 2])).rounded())
                result.pixels[i] = gray; result.pixels[i + 1] = gray; result.pixels[i + 2] = gray
            }
        }
        guard let image = LoomCGImage.bgra(result.pixels, width: result.width, height: result.height) else { return nil }
        cache[name] = image
        return image
    }

    /// A tag of Saved Messages, `tagShape:<icon>:<width>x<height>:<colour>`: the Mac's label with its hole and its point, as
    /// large as asked (drawInRect withCapInsets: 5 and 15 at the sides, 3 above and below stay as they are).
    /// (Loom's `slice 3 5 3 15` bends a picture whose scale is not the screen's; our icons are always at 2x.)
    func tagShape(_ name: String) -> LoomCGImage? {
        if let image = cache[name] { return image }
        let parts = name.split(separator: ":"), size = parts.count == 4 ? parts[2].split(separator: "x").compactMap { Int($0) } : []
        guard size.count == 2, let icon = pixels("icon." + parts[1], tint: String(parts[3])), icon.width > 0 else { return nil }
        let k = max(1, icon.width / 30), wide = max(20 * k + 1, size[0] * k), high = max(6 * k + 1, size[1] * k)
        let columns = Self.stretched(icon.width, to: wide, from: 5 * k, 15 * k), rows = Self.stretched(icon.height, to: high, from: 3 * k, 3 * k)
        var pixels = [UInt8](repeating: 0, count: wide * high * 4)
        for (y, row) in rows.enumerated() {
            for (x, column) in columns.enumerated() {
                for i in 0..<4 {
                    func at(_ dx: Int, _ dy: Int) -> Double { Double(icon.pixels[(min(icon.height - 1, row.at + dy) * icon.width + min(icon.width - 1, column.at + dx)) * 4 + i]) }
                    let top = at(0, 0) * (1 - column.part) + at(1, 0) * column.part, bottom = at(0, 1) * (1 - column.part) + at(1, 1) * column.part
                    pixels[(y * wide + x) * 4 + i] = UInt8((top * (1 - row.part) + bottom * row.part).rounded())
                }
            }
        }
        guard let image = LoomCGImage.bgra(pixels, width: wide, height: high) else { return nil }
        cache[name] = image
        return image
    }

    /// For each pixel of `length` the pixel of `source` it shows and the part of the next: the two ends as they are, the middle
    /// stretched.
    static func stretched(_ source: Int, to length: Int, from low: Int, _ high: Int) -> [(at: Int, part: Double)] {
        (0..<length).map { x in
            if x < low { return (x, 0) }
            if x >= length - high { return (source - (length - x), 0) }
            let place = Double(low) + (Double(x - low) + 0.5) / Double(length - low - high) * Double(source - low - high) - 0.5
            let clamped = min(Double(source - high - 1), max(Double(low), place))
            return (Int(clamped), clamped - clamped.rounded(.down))
        }
    }

    /// An icon's tinted premultiplied BGRA pixels at the store's scale.
    public func pixels(_ name: String, tint own: String? = nil) -> (pixels: [UInt8], width: Int, height: Int)? {
        guard let entry = entries[name] else {
            if let word = Self.wordIcon(name, scale: scale, palette: palette) { return word }
            if ProcessInfo.processInfo.environment["ALKUGRAM_DEBUG_ICONS"] != nil, missing.insert(name).inserted {
                FileHandle.standardError.write(Data("alkugram: no icon \(name)\n".utf8))
            }
            return nil
        }
        let layers = entry.layers ?? [Layer(file: entry.file, tint: entry.tint)]
        var result: (pixels: [UInt8], width: Int, height: Int)?
        for layer in layers {
            guard let decoded = load(layer.file) else { continue }
            var pixels = decoded.bgra
            if let tintName = own ?? layer.tint, let tint = palette.iconTint(tintName) {
                for i in stride(from: 0, to: pixels.count, by: 4) {
                    let alpha = Double(pixels[i + 3]) / 255 * tint.a
                    pixels[i] = UInt8((tint.b * alpha * 255).rounded())
                    pixels[i + 1] = UInt8((tint.g * alpha * 255).rounded())
                    pixels[i + 2] = UInt8((tint.r * alpha * 255).rounded())
                    pixels[i + 3] = UInt8((alpha * 255).rounded())
                }
            }
            if var below = result, below.width == decoded.width, below.height == decoded.height {
                // Source-over of premultiplied pixels.
                for i in stride(from: 0, to: pixels.count, by: 4) {
                    let a = Double(pixels[i + 3]) / 255
                    for c in 0..<4 { below.pixels[i + c] = UInt8(min(255, (Double(pixels[i + c]) + Double(below.pixels[i + c]) * (1 - a)).rounded())) }
                }
                result = below
            } else if result == nil {
                result = (pixels, decoded.width, decoded.height)
            }
        }
        return result
    }

    private func load(_ file: String) -> DecodedImage? {
        let base = (file as NSString).deletingPathExtension
        let candidates = scale >= 2 ? [base + "@2x", base] : [base, base + "@2x"]
        for candidate in candidates {
            if let url = Skin.current?.iconFiles[candidate], let data = try? Data(contentsOf: url), let decoded = ImageCodec.decode([UInt8](data)) { return decoded }
            if let url = Bundle.module.url(forResource: candidate, withExtension: "png", subdirectory: "Icons"),
               let data = try? Data(contentsOf: url), let decoded = ImageCodec.decode([UInt8](data)) {
                return decoded
            }
        }
        return nil
    }
}

extension Palette {
    /// A tint named in `icons.json`: `none`, a palette field or Loom colour name, one of the derived colours listed
    /// under `derivedTints`, optionally with `@alpha`.
    func iconTint(_ spec: String) -> RGBA? {
        if spec == "none" || spec.isEmpty { return nil }
        let parts = spec.split(separator: "@", maxSplits: 1).map(String.init)
        let name = parts[0]
        let alpha = parts.count > 1 ? Double(parts[1]) ?? 1 : 1
        let subtle = hasSubtleListSelection
        let color: RGBA
        if name.hasPrefix("#") { return RGBA(name)?.withAlpha(alpha) }
        switch name {
        case "underSelectedColor": color = underSelectedColor
        case "listSelectionText": color = listSelectionText
        case "listSelectionBackground": color = listSelectionBackground
        case "selectedRowBadgeBackground": color = subtle ? self["badge"] : underSelectedColor
        case "selectedRowBadgeForeground": color = subtle ? background : self["accentSelect"]
        case "onFillColor(basicAccent)": color = Palette.onFillColor(self["basicAccent"])
        case "white": color = RGBA(1, 1, 1)
        // Dark monochrome has a white accent, on which the white box would not show.
        case "archiveAvatarBackground": color = self[isDark && isMonochrome ? "revealAction_neutral2_background" : "revealAction_accent_background"]
        case "black": color = RGBA(0, 0, 0)
        case "selectedRowVerifiedCheck": color = subtle ? Palette.onFillColor(listSelectionText) : self["accentIcon"]
        case "selectedRowVerifiedStar": color = subtle ? listSelectionText : underSelectedColor
        default:
            if let field = fields[name] { color = field }
            else if let loom = loomColors[name] { color = loom }
            else { return nil }
        }
        return color.withAlpha(color.a * alpha)
    }
}

extension LoomCGImage {
    /// The picture's middle square.
    func middleSquare() -> LoomCGImage { middle(1) }

    /// The middle part with these proportions (width by height).
    func middle(_ aspect: Double) -> LoomCGImage {
        let w = max(1, min(width, Int((Double(height) * aspect).rounded()))), h = max(1, min(height, Int((Double(width) / aspect).rounded()))), pixel = bitsPerPixel / 8
        guard w != width || h != height, let space = colorSpace, let data = dataProvider?.data, data.count >= bytesPerRow * height else { return self }
        let left = (width - w) / 2 * pixel, top = (height - h) / 2
        var rows = Data(capacity: w * h * pixel)
        for y in top..<(top + h) {
            let start = data.startIndex + y * bytesPerRow + left
            rows.append(data[start..<(start + w * pixel)])
        }
        guard let provider = LoomDataProvider(data: rows) else { return self }
        return LoomCGImage(width: w, height: h, bitsPerComponent: bitsPerComponent, bitsPerPixel: bitsPerPixel, bytesPerRow: w * pixel, space: space,
                           bitmapInfo: bitmapInfo, provider: provider, decode: nil, shouldInterpolate: true, intent: renderingIntent) ?? self
    }

    /// An image from premultiplied BGRA pixels, as `LoomCoreImage(encoded:)` makes them.
    public static func bgra(_ pixels: [UInt8], width: Int, height: Int) -> LoomCGImage? {
        guard let provider = LoomDataProvider(data: Data(pixels)), let space = LoomColorSpace(name: LoomColorSpace.sRGB) else { return nil }
        let info = LoomBitmapInfo(rawValue: LoomImageAlphaInfo.premultipliedFirst.rawValue | LoomBitmapInfo.byteOrder32Little.rawValue)
        return LoomCGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                           bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

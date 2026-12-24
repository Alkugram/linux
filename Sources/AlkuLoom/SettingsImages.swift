import AlkuTheme
import Foundation
import LoomLinux
import LoomUICore

/// Images the Settings pages name that the host draws: `theme:<palette>` (Appearance's theme cards, a chat in that
/// palette), `settings:nameColor:…`, `settings:fill:…` and `settings:ring:…` (name and profile colours), `settings:photo:<path>` and `settings:session:<kind>` (Devices: the Mac's coloured
/// square per device kind, here with a plain device outline).
public final class SettingsImages {
    private let scale: Double
    private var palette: Palette
    private var cache: [String: LoomCGImage] = [:]

    /// What draws a theme's own wallpaper (ThemeWallpapers.swift); nil: its plain colour. And whether chats have bubbles.
    public var themeWallpaper: ((String) -> Wallpaper?)?
    public var bubbled: () -> Bool = { true }

    /// The cards are drawn again: a theme has another wallpaper.
    public func forgetThemes() { cache = cache.filter { !$0.key.hasPrefix("theme:") } }

    public init(palette: Palette, scale: Double) {
        self.palette = palette
        self.scale = scale
    }

    public func setPalette(_ palette: Palette) {
        self.palette = palette
        cache.removeAll()
    }

    /// The preview's check boxes (WallpaperPreviewImageSource.drawCheckbox): a white ring, filled with the check cut out.
    static func wallpaperCheck(_ on: Bool, scale: Double) -> LoomCGImage? {
        let n = Int(16 * scale)
        var pixels = [UInt8](repeating: 0, count: n * n * 4)
        func distance(_ x: Double, _ y: Double, _ a: (Double, Double), _ b: (Double, Double)) -> Double {
            let dx = b.0 - a.0, dy = b.1 - a.1
            let t = max(0, min(1, ((x - a.0) * dx + (y - a.1) * dy) / (dx * dx + dy * dy)))
            return hypot(x - a.0 - dx * t, y - a.1 - dy * t)
        }
        for y in 0..<n { for x in 0..<n {
            let px = (Double(x) + 0.5) / scale, py = (Double(y) + 0.5) / scale
            func cover(_ d: Double) -> Double { max(0, min(1, 0.5 - d * scale)) }
            let r = hypot(px - 8, py - 8)
            var alpha = cover(r - 8)
            if on { alpha *= 1 - cover(min(distance(px, py, (12, 6), (7, 12)), distance(px, py, (7, 12), (4, 9))) - 1) } else { alpha *= 1 - cover(r - 6) }
            for c in 0..<4 { pixels[(y * n + x) * 4 + c] = UInt8((alpha * 255).rounded()) }
        } }
        return LoomCGImage.bgra(pixels, width: n, height: n)
    }

    static func rounded(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> PathBuilder {
        let r = min(r, w / 2, h / 2), k = 0.5522847498 * r
        let p = PathBuilder()
        p.moveTo(x + r, y); p.lineTo(x + w - r, y)
        p.cubicTo(x + w - r + k, y, x + w, y + r - k, x + w, y + r)
        p.lineTo(x + w, y + h - r)
        p.cubicTo(x + w, y + h - r + k, x + w - r + k, y + h, x + w - r, y + h)
        p.lineTo(x + r, y + h)
        p.cubicTo(x + r - k, y + h, x, y + h - r + k, x, y + h - r)
        p.lineTo(x, y + r)
        p.cubicTo(x, y + r - k, x + r - k, y, x + r, y)
        p.close()
        return p
    }

    public func image(_ name: String) -> LoomCGImage? {
        if let image = cache[name] { return image }
        let image: LoomCGImage?
        if name.hasPrefix("theme:") {
            image = themeCard(String(name.dropFirst(6)))
        } else if name.hasPrefix("settings:nameColor:") {
            image = nameColor(name.split(separator: ":").dropFirst(2).map(String.init))
        } else if name.hasPrefix("settings:fill:") {
            image = colorSwatch(String(name.dropFirst(14)), ring: false)
        } else if name.hasPrefix("settings:ring:") {
            image = colorSwatch(String(name.dropFirst(14)), ring: true)
        } else if name.hasPrefix("settings:photo:") {
            // The file's own size: not kept.
            guard let data = FileManager.default.contents(atPath: String(name.dropFirst(15))) else { return nil }
            return ChatHistoryLibrary.decodePicture([UInt8](data))
        } else if name.hasPrefix("settings:session:") {
            image = session(String(name.dropFirst(17)))
        } else {
            image = nil
        }
        if let image { cache[name] = image }
        return image
    }

    private func draw(_ w: Double, _ h: Double, _ body: (Canvas, Double) -> Void) -> LoomCGImage? {
        let s = scale
        guard let canvas = Canvas(width: Int(w * s), height: Int(h * s)) else { return nil }
        body(canvas, s)
        return LoomCGImage.bgra(canvas.pixels(), width: Int(w * s), height: Int(h * s))
    }

    /// ThemeCard's 78 × 53 preview (generateThumb): the theme's wallpaper with an incoming and an outgoing bubble of the palette,
    /// or two rows without bubbles.
    private func themeCard(_ id: String) -> LoomCGImage? {
        guard let theme = AppearanceSettings(.shared).colors(id) else { return nil }
        return draw(78, 53) { canvas, s in
            let card = Self.rounded(0, 0, 78 * s, 53 * s, 9 * s)
            canvas.fillPath(card, false, theme["chatBackground"].canvas)
            guard bubbled() else {
                for y in [6.0, 30] {
                    canvas.fillPath(Self.rounded(9 * s, y * s, 17 * s, 17 * s, 8.5 * s), false, theme["accent"].canvas)
                    canvas.fillPath(Self.rounded(29 * s, (y + 2) * s, 20 * s, 4 * s, 2 * s), false, theme["accent"].canvas)
                    canvas.fillPath(Self.rounded(29 * s, (y + 10) * s, 40 * s, 4 * s, 2 * s), false, theme["grayText"].withAlpha(0.5).canvas)
                }
                return
            }
            let w = Int(78 * s), h = Int(53 * s)
            if let pixels = themeWallpaper?(id)?.pixels(w, h, scale: s), let picture = LoomLinux.Bitmap(bgra: pixels, width: w, height: h, stride: w * 4) {
                canvas.pushClip(card, false)
                canvas.paint(picture, at: 0, 0)
                canvas.popClip()
            }
            canvas.fillPath(Self.bubble(9 * s, 8 * s, s, incoming: true), false, theme["bubbleBackground_incoming"].canvas)
            let outgoing = theme.outgoingBubble.first ?? theme["accent"]
            canvas.fillPath(Self.bubble(22 * s, 29.5 * s, s, incoming: false), false, outgoing.canvas)
        }
    }

    /// Icon_ThemeBubble: 44 × 15.5 with a small tail at the lower outer corner.
    private static func bubble(_ x: Double, _ y: Double, _ s: Double, incoming: Bool) -> PathBuilder {
        let w = 44 * s, h = 15.5 * s, r = 7.5 * s, k = 0.5522847498 * r, p = PathBuilder()
        func at(_ px: Double) -> Double { incoming ? x + px : x + w - px }
        p.moveTo(at(r), y); p.lineTo(at(w - r), y)
        p.cubicTo(at(w - r + k), y, at(w), y + r - k, at(w), y + r); p.lineTo(at(w), y + h - r)
        p.cubicTo(at(w), y + h - r + k, at(w - r + k), y + h, at(w - r), y + h); p.lineTo(at(r), y + h)
        p.cubicTo(at(r - 2 * s), y + h, at(3.5 * s), y + h - 0.4 * s, at(2.5 * s), y + h - 1.4 * s)
        p.cubicTo(at(1.5 * s), y + h - 0.4 * s, at(-0.5 * s), y + h, at(-2 * s), y + h - 0.2 * s)
        p.cubicTo(at(-0.6 * s), y + h - 1 * s, at(0), y + h - 3 * s, at(0), y + h - 5 * s); p.lineTo(at(0), y + r)
        p.cubicTo(at(0), y + r - k, at(r - k), y, at(r), y); p.close()
        return p
    }

    static func rgb(_ value: UInt32) -> RGBA { RGBA(hex: value) }

    /// generatePeerNameColorImage: a circle in one to three tones: the second under the diagonal, the third in a turned
    /// square in the middle.
    private func swatch(_ canvas: Canvas, _ tones: [UInt32], x: Double, side: Double, inner: Double) {
        guard let main = tones.first else { return }
        let circle = Self.rounded(x, 0, side, side, side / 2)
        canvas.fillPath(circle, false, Self.rgb(tones.count > 1 ? tones[1] : main).canvas)
        guard tones.count > 1 else { return }
        canvas.pushClip(circle, false)
        let half = PathBuilder()
        half.moveTo(x, 0); half.lineTo(x + side, 0); half.lineTo(x, side); half.close()
        canvas.fillPath(half, false, Self.rgb(main).canvas)
        if tones.count > 2 {
            let r = inner / 2 * 1.2, c = side / 2
            let square = PathBuilder()
            square.moveTo(x + c, c - r); square.lineTo(x + c + r, c); square.lineTo(x + c, c + r); square.lineTo(x + c - r, c); square.close()
            canvas.fillPath(square, false, Self.rgb(tones[2]).canvas)
        }
        canvas.popClip()
    }

    private static func tones(_ text: String) -> [UInt32] { text.split(separator: "-").compactMap { UInt32($0, radix: 16) } }

    /// The name colour (and the profile's beside it, over a gap): "settings:nameColor:<tones>[:<tones>]".
    private func nameColor(_ parts: [String]) -> LoomCGImage? {
        draw(parts.count > 1 ? 42 : 24, 24) { canvas, s in
            for (i, part) in parts.prefix(2).enumerated() {
                let x = Double(i) * 18 * s
                if i > 0 { canvas.clearPath(Self.rounded(x - 2 * s, -2 * s, 28 * s, 28 * s, 14 * s)) }
                swatch(canvas, Self.tones(part), x: x, side: 24 * s, inner: 11 * s)
            }
        }
    }

    /// settings.selectcolor.loom's swatches: the filled circle, and the ring round the chosen one.
    private func colorSwatch(_ text: String, ring: Bool) -> LoomCGImage? {
        let tones = Self.tones(text)
        return draw(35, 35) { canvas, s in
            if ring {
                canvas.fillPath(Self.rounded(0, 0, 35 * s, 35 * s, 17.5 * s), false, Self.rgb(tones.first ?? 0).canvas)
                canvas.clearPath(Self.rounded(2 * s, 2 * s, 31 * s, 31 * s, 15.5 * s))
            } else {
                swatch(canvas, tones, x: 0, side: 35 * s, inner: 16 * s)
            }
        }
    }

    /// The Mac's colours per device kind (iconForSession), as a 24-point rounded square with a white outline glyph.
    private func session(_ kind: String) -> LoomCGImage? {
        let colors: [String: UInt32] = ["mac": 0x0079ff, "iphone": 0x0079ff, "ipad": 0x0079ff, "windows": 0x0079ff, "ubuntu": 0x0079ff,
                                        "safari": 0x0079ff, "android": 0x35c759, "chrome": 0x35c759, "firefox": 0xff9500, "linux": 0x8e8e93]
        let rgb = colors[kind] ?? 0x0079ff
        var fill = RGBA(Double((rgb >> 16) & 0xff) / 255, Double((rgb >> 8) & 0xff) / 255, Double(rgb & 0xff) / 255)
        if palette.isMonochrome {
            let gray = 0.2126 * fill.r + 0.7152 * fill.g + 0.0722 * fill.b
            fill = RGBA(gray, gray, gray)
        }
        let phone = kind == "iphone" || kind == "android"
        return draw(24, 24) { canvas, s in
            canvas.fillPath(Self.rounded(0, 0, 24 * s, 24 * s, 6 * s), false, fill.canvas)
            let white = RGBA(1, 1, 1).canvas
            let (x, y, w, h): (Double, Double, Double, Double) = phone ? (8, 5, 8, 14) : (5, 7, 14, 9)
            let outline = Self.rounded(x * s, y * s, w * s, h * s, 1.5 * s)
            let inner = Self.rounded((x + 1.5) * s, (y + 1.5) * s, (w - 3) * s, (h - 3) * s, 0.5 * s)
            canvas.fillPath(outline, false, white)
            canvas.fillPath(inner, false, fill.canvas)
            if !phone { canvas.fillPath(Self.rounded(4 * s, 16.5 * s, 16 * s, 1.5 * s, 0.75 * s), false, white) }
        }
    }
}

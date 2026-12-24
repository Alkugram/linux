import AlkuCore
import CAlkuMedia
import Foundation
import LoomLinux
import LoomUICore
import AlkuTheme

/// The chat's wallpaper: the account's or the chat's own (a picture, a pattern over a fill, a fill), else the stock one,
/// the chat background the Mac shows by default (TelegramPresentationTheme.defaultBackground): Telegram's four-colour
/// freeform gradient (#dbddbb, #6ba587, #d5d88d, #88b884) under the bundled pattern (builtin-wallpaper-svg).
/// In a light theme the black pattern is soft-light blended at 50% over the gradient; in a dark one the Mac first
/// turns the pattern into black with the pattern's shapes at 50% (builtinBackgound(isDark:)), so the gradient shows
/// only through the shapes, dimmed. How it is laid over the chat: WallpaperPainter.swift.
public final class Wallpaper {
    static let colors: [UInt32] = [0xdbddbb, 0x6ba587, 0xd5d88d, 0x88b884]
    /// The gradient's colour points at phase 0 (AnimatedGradientBackgroundView's base positions 0, 2, 4, 6; y goes up).
    static let base: [(x: Double, y: Double)] = [(0.80, 0.10), (0.60, 0.20), (0.35, 0.25), (0.25, 0.60), (0.20, 0.90), (0.40, 0.80), (0.65, 0.75), (0.75, 0.40)]
    static func positions(_ phase: Int) -> [(x: Double, y: Double)] { (0..<4).map { base[($0 * 2 + phase) % 8] } }
    /// The gradient's step, 0–7 (the preview's play button).
    public var phase = 0

    /// How a pattern lies: repeated side by side at the chat's height (BackgroundView), or once over all of a small
    /// picture (drawBg, the thumbnails).
    public enum Layout { case chat, thumbnail }
    public var layout = Layout.chat

    private var palette: Palette

    /// Another palette: the wallpaper is drawn again in its colours.
    public func setPalette(_ palette: Palette) {
        self.palette = palette
        last = nil
        service = nil
    }

    /// The account's or the chat's wallpaper with its downloaded file; nil draws the stock one. A chat theme's
    /// wallpaper, and one whose file has not come yet, are drawn as the stock one too.
    public private(set) var background: ChatBackground?
    public private(set) var path: String?
    /// Returns true when the picture changed.
    @discardableResult
    public func set(_ background: ChatBackground?, path: String?) -> Bool {
        var next = background
        switch background?.kind {
        case .theme: next = nil
        case .image, .pattern: if path == nil { next = nil }
        default: break
        }
        guard next != self.background || (next != nil && path != self.path) else { return false }
        // Another intensity or other colours keep the shapes that are read already.
        let sameFile = next != nil && path == self.path && path != nil
        self.background = next
        self.path = next == nil ? nil : path
        last = nil; service = nil
        if !sameFile { picture = nil; pattern = nil; coverage = nil }
        blurred = nil
        return true
    }

    private let scale: Double
    private var last: (size: CGSize, image: LoomCGImage)?
    private static let builtin: Pattern = builtinPattern()
    private var picture: Bitmap?
    private var blurred: Bitmap?
    private var pattern: Pattern?
    /// The pattern's shapes at the size they were drawn last.
    private var coverage: Coverage?

    public init(palette: Palette, scale: Double) {
        self.palette = palette
        self.scale = scale
    }

    /// The wallpaper for an area of `size` points.
    public func image(size: CGSize) -> LoomCGImage? {
        let size = CGSize(width: max(1, size.width.rounded()), height: max(1, size.height.rounded()))
        if let last, last.size == size { return last.image }
        let pw = Int((size.width * scale).rounded()), ph = Int((size.height * scale).rounded())
        guard let out = pixels(pw, ph), let image = LoomCGImage.bgra(out, width: pw, height: ph) else { return nil }
        last = (size, image)
        return image
    }

    /// What to draw while a window of `size` is being resized, and how large to show it from the window's top left corner: up to
    /// `step` points larger each way, so that most steps show the picture they have. A repeated pattern starts at the left and
    /// takes its scale from the height (BackgroundView stretches its tile), so another height only scales it; a gradient that
    /// much wider cannot be told from the right one. A picture is centred and needs its own size: nil.
    /// `sameHeight`: only the width changes, and the picture keeps the window's height.
    public func roomy(_ size: CGSize, sameHeight: Bool = false, step: CGFloat = 64) -> (drawn: CGSize, shown: CGSize)? {
        let tile: CGSize
        switch background?.kind {
        case .image, .theme: return nil
        case .fill: tile = .zero
        case .pattern:
            guard let pattern = loadPattern() else { return nil }
            tile = pattern.tile
        case nil: tile = Self.builtin.tile
        }
        guard size.width > 0, size.height >= 500 else { return nil } // lower, the tile no longer follows the height
        if tile.height > 0, tile.width * size.height / tile.height >= size.width { return nil }
        let height = sameHeight ? size.height : (size.height / step).rounded(.up) * step, k = size.height / height
        let width = (size.width / k / step).rounded(.up) * step
        return (CGSize(width: width, height: height), CGSize(width: width * k, height: size.height))
    }

    /// What the folder column shows (MacGlass.column), `width` points at the left of a window: the wallpaper under it so blurred
    /// that a few pixels, stretched, are enough. `plain`: chats stand on this colour.
    public func column(window: CGSize, width: CGFloat, plain: RGBA?) -> LoomCGImage? {
        let pw = max(8, Int(window.width / 16)), ph = max(8, Int(window.height / 16)), part = PixelRect(x: 0, y: 0, width: max(1, min(pw, Int(width / 16))), height: ph)
        var under: [UInt8]?
        switch background?.kind {
        case _ where plain != nil: break
        case .image: under = pixels(pw, ph, part: part, scale: 1.0 / 16)
        case .pattern where palette.isDark, nil where palette.isDark: break // black but for its shapes
        default:
            let colors = background?.colors ?? Self.colors
            under = compose(Area(width: pw, height: ph, part: part, scale: 1.0 / 16, layout: .thumbnail),
                            fill: Fill(colors: colors.map(Self.rgb), rotation: background?.rotation ?? 0, phase: phase), pattern: nil, blend: .plain(0))
        }
        let flat = plain ?? RGBA(0, 0, 0)
        var out = [UInt8](repeating: 255, count: part.width * ph * 4)
        for i in 0..<part.width * ph {
            let c = under.map { RGBA(Double($0[i * 4 + 2]) / 255, Double($0[i * 4 + 1]) / 255, Double($0[i * 4]) / 255) } ?? flat
            let shown = MacGlass.column(over: c, background: palette["background"], dark: palette.isDark)
            for (at, value) in [shown.b, shown.g, shown.r].enumerated() { out[i * 4 + at] = UInt8((max(0, min(1, value)) * 255).rounded()) }
        }
        return LoomCGImage.bgra(out, width: part.width, height: ph)
    }

    /// BGRA pixels of the wallpaper for an area of pw × ph pixels, or of a part of it.
    func pixels(_ pw: Int, _ ph: Int, part: PixelRect? = nil, scale: Double? = nil) -> [UInt8]? {
        let area = Area(width: pw, height: ph, part: part ?? PixelRect(x: 0, y: 0, width: pw, height: ph), scale: scale ?? self.scale, layout: layout)
        guard let background else {
            let fill = Fill(colors: Self.colors.map { Self.rgb($0) }, rotation: 0, phase: phase)
            return compose(area, fill: fill, pattern: Self.builtin, blend: palette.isDark ? .shapes(0.5) : .softLight(0.5))
        }
        let fill = Fill(colors: background.colors.map(Self.rgb), rotation: background.rotation, phase: phase)
        switch background.kind {
        case let .image(blurs):
            guard var bitmap = loadPicture() else { return nil }
            if blurs {
                if blurred == nil { blurred = bitmap.blurred() }
                bitmap = blurred!
            }
            // moveWallpaperToCache: black over the picture at (1 - intensity).
            let keep = palette.isDark && background.dimming > 0 ? Double(min(100, background.dimming)) / 100 : 1
            let k = max(Double(pw) / Double(bitmap.width), Double(ph) / Double(bitmap.height)), w = Double(bitmap.width) * k, h = Double(bitmap.height) * k
            return bitmap.sampled(part: area.part, origin: ((Double(pw) - w) / 2, (Double(ph) - h) / 2), size: (w, h), keep: keep)
        case let .pattern(intensity, _):
            guard let pattern = loadPattern() else { return nil }
            // BackgroundView: soft light in a light theme, even when the pattern asks to be inverted; in a dark one the fill
            // shows through the shapes only. Over one colour the shapes are plain black.
            let strength = Double(min(100, abs(intensity))) / 100
            return compose(area, fill: fill, pattern: pattern, blend: fill.colors.count < 2 ? .plain(strength) : palette.isDark ? .shapes(strength) : .softLight(strength))
        case .fill:
            return compose(area, fill: fill, pattern: nil, blend: .plain(0))
        case .theme:
            return nil
        }
    }

    private static func rgb(_ hex: UInt32) -> (Float, Float, Float) {
        let c = RGBA(hex: hex)
        return (Float(c.r), Float(c.g), Float(c.b))
    }

    private func compose(_ area: Area, fill: Fill, pattern: Pattern?, blend: Blend) -> [UInt8] {
        guard let pattern else { return area.composed(fill: fill, coverage: nil, blend: blend) }
        let tiles = area.tiles(pattern.tile), first = tiles[0]
        let w = max(1, Int(first.width)), h = max(1, Int(first.height))
        if coverage?.width != w || coverage?.height != h { coverage = Coverage(width: w, height: h, alpha: pattern.coverage(w, h)) }
        return area.composed(fill: fill, coverage: coverage.map { ($0, Int(first.minX), Int(first.minY), tiles.count > 1) }, blend: blend)
    }

    // MARK: - What is drawn over the wallpaper

    private var service: (fill: RGBA, text: RGBA)?

    /// TableBackgroundMode.hasWallpaper: one plain colour is none. Buttons and marks outside the bubbles have the theme's own
    /// colours over it.
    public var isPlain: Bool { background.map { $0.kind == .fill && $0.colors.count == 1 } ?? false }

    /// TelegramPresentationTheme.chatServiceItemColor and chatServiceItemTextColor: day labels, service messages and
    /// the empty chat's caption.
    public var serviceColors: (fill: RGBA, text: RGBA) {
        if let service { return service }
        let white = RGBA(1, 1, 1)
        func ink(_ c: RGBA) -> RGBA { (max(c.r, c.g, c.b) + min(c.r, c.g, c.b)) / 2 > 0.7 ? RGBA(0, 0, 0) : white }
        let value: (fill: RGBA, text: RGBA)
        func overColors(_ colors: [RGBA]) -> RGBA {
            let blended = Self.deepened(Self.average(colors))
            // The dark pattern is black but for its shapes.
            return palette.isDark ? Self.average([Self.deepened(RGBA(0, 0, 0)), blended]) : blended
        }
        switch background?.kind {
        case .image:
            value = (Self.deepened(loadPicture()?.average ?? palette["chatBackground"]), white)
        case .pattern:
            value = (overColors(background!.colors.map { RGBA(hex: $0) }), white)
        case .fill where background!.colors.count == 1:
            let color = RGBA(hex: background!.colors[0])
            value = (color, color.rgbHex == palette["background"].rgbHex ? palette["grayText"] : ink(color))
        case .fill:
            let colors = background!.colors.map { RGBA(hex: $0) }
            let color = Self.deepened(colors.dropFirst().reduce(colors[0]) { Self.average([$0, $1]) })
            value = (color, ink(color))
        default:
            value = (overColors(Self.colors.map { RGBA(hex: $0) }), white)
        }
        service = value
        return value
    }

    /// ChatControllerView.computeEdgeColor: the shade at the chat's top and bottom.
    public var edgeColor: RGBA {
        switch background?.kind {
        case .image: return loadPicture()?.average ?? palette["chatBackground"]
        case .fill: return Self.average(background!.colors.map { RGBA(hex: $0) })
        case .pattern where !palette.isDark: return Self.average(background!.colors.map { RGBA(hex: $0) })
        case nil where !palette.isDark: return Self.average(Self.colors.map { RGBA(hex: $0) })
        default: return RGBA(0, 0, 0)
        }
    }

    static func average(_ colors: [RGBA]) -> RGBA {
        let n = Double(max(1, colors.count))
        return RGBA(colors.reduce(0) { $0 + $1.r } / n, colors.reduce(0) { $0 + $1.g } / n, colors.reduce(0) { $0 + $1.b } / n,
                    colors.reduce(0) { $0 + $1.a } / n)
    }

    /// getAverageColor: a little more saturated, a third darker, at half strength. Greys stay as red as the Mac makes
    /// them (their hue is 0).
    static func deepened(_ c: RGBA) -> RGBA {
        let high = max(c.r, c.g, c.b), low = min(c.r, c.g, c.b), delta = high - low
        var hue = 0.0
        if delta > 0 {
            if high == c.r { hue = ((c.g - c.b) / delta).truncatingRemainder(dividingBy: 6) }
            else if high == c.g { hue = (c.b - c.r) / delta + 2 }
            else { hue = (c.r - c.g) / delta + 4 }
            if hue < 0 { hue += 6 }
        }
        var s = high > 0 ? delta / high : 0
        s = min(1, s + 0.1 + 0.1 * (1 - s))
        let v = max(0, high * 0.65)
        let chroma = v * s, x = chroma * (1 - abs(hue.truncatingRemainder(dividingBy: 2) - 1)), m = v - chroma
        let (r, g, b): (Double, Double, Double)
        switch hue {
        case ..<1: (r, g, b) = (chroma, x, 0)
        case ..<2: (r, g, b) = (x, chroma, 0)
        case ..<3: (r, g, b) = (0, chroma, x)
        case ..<4: (r, g, b) = (0, x, chroma)
        case ..<5: (r, g, b) = (x, 0, chroma)
        default: (r, g, b) = (chroma, 0, x)
        }
        return RGBA(r + m, g + m, b + m, 0.5)
    }

    // MARK: - Files

    struct Bitmap {
        var pixels: [UInt8]
        var width: Int
        var height: Int

        var average: RGBA {
            var sum = (0, 0, 0), count = 0
            let step = max(1, width * height / 40_000)
            for p in stride(from: 0, to: width * height, by: step) {
                sum.0 += Int(pixels[p * 4 + 2]); sum.1 += Int(pixels[p * 4 + 1]); sum.2 += Int(pixels[p * 4]); count += 1
            }
            let n = Double(max(1, count)) * 255
            return RGBA(Double(sum.0) / n, Double(sum.1) / n, Double(sum.2) / n)
        }

        /// Scaled to cover w × h, centred.
        func filled(_ w: Int, _ h: Int) -> [UInt8] {
            let k = max(Double(w) / Double(width), Double(h) / Double(height)), size = (Double(width) * k, Double(height) * k)
            return sampled(part: PixelRect(x: 0, y: 0, width: w, height: h), origin: ((Double(w) - size.0) / 2, (Double(h) - size.1) / 2), size: size, keep: 1)
        }
    }

    /// A pattern's shapes: SVG paths, or a picture whose alpha is the pattern.
    enum Pattern {
        case paths([[PathOp]], CGSize)
        case mask([UInt8], Int, Int)

        /// The size it is laid with, in points: the Mac draws an SVG at 400 × 800 (drawSvgImageNano), a picture as it is.
        var tile: CGSize {
            switch self {
            case .paths: return CGSize(width: 400, height: 800)
            case let .mask(_, w, h): return CGSize(width: w, height: h)
            }
        }

        /// How much of each pixel it covers, 0 to 255, aspect-filled as the Mac's SVG code does.
        func coverage(_ pw: Int, _ ph: Int) -> [UInt8] {
            switch self {
            case let .paths(paths, box):
                guard let canvas = Canvas(width: pw, height: ph) else { return [UInt8](repeating: 0, count: pw * ph) }
                let fill = max(Double(pw) / box.width, Double(ph) / box.height)
                // createSvgImageNano moves the drawing after scaling it, so that only a part of the centring is left: the shapes
                // lie some points lower than centred ones would.
                let drawn = max(tile.width / box.width, tile.height / box.height)
                let ox = (tile.width - box.width * drawn) / 2 * drawn * Double(pw) / tile.width
                let oy = (tile.height - box.height * drawn) / 2 * drawn * Double(ph) / tile.height
                let path = PathBuilder()
                for ops in paths {
                    for op in ops {
                        switch op {
                        case let .move(x, y): path.moveTo(ox + x * fill, oy + y * fill)
                        case let .line(x, y): path.lineTo(ox + x * fill, oy + y * fill)
                        case let .cubic(x1, y1, x2, y2, x, y):
                            path.cubicTo(ox + x1 * fill, oy + y1 * fill, ox + x2 * fill, oy + y2 * fill, ox + x * fill, oy + y * fill)
                        case .close: path.close()
                        }
                    }
                }
                canvas.fillPath(path, false, LoomLinux.Color(r: 0, g: 0, b: 0, a: 1))
                let pixels = canvas.pixels()
                return (0..<(pw * ph)).map { pixels[$0 * 4 + 3] }
            case let .mask(alpha, w, h):
                var bgra = [UInt8](repeating: 0, count: w * h * 4)
                for i in 0..<(w * h) { bgra[i * 4] = alpha[i] }
                let scaled = Bitmap(pixels: bgra, width: w, height: h).filled(pw, ph)
                return (0..<(pw * ph)).map { scaled[$0 * 4] }
            }
        }
    }

    private func loadPicture() -> Bitmap? {
        if let picture { return picture }
        guard let path, let data = FileManager.default.contents(atPath: path) else { return nil }
        let bytes = [UInt8](data)
        if let (pixels, w, h) = WebP.decodeAny(bytes) {
            picture = Bitmap(pixels: pixels, width: w, height: h)
        } else if let decoded = ImageCodec.decode(bytes) {
            picture = Bitmap(pixels: decoded.bgra, width: decoded.width, height: decoded.height)
        }
        // No more of it than a window shows (decodedBackgroundMode's maxPixelSize), or for a pattern than its shapes need.
        while let large = picture, max(large.width, large.height) / 2 >= Int(1580 * max(1, scale)) { picture = large.halved() }
        return picture
    }

    private func loadPattern() -> Pattern? {
        if let pattern { return pattern }
        guard let path else { return nil }
        if background?.mimeType == "image/png" || path.hasSuffix(".png") {
            guard let bitmap = loadPicture() else { return nil }
            pattern = .mask((0..<(bitmap.width * bitmap.height)).map { bitmap.pixels[$0 * 4 + 3] }, bitmap.width, bitmap.height)
            return pattern
        }
        var size: Int32 = 0
        guard let bytes = am_gunzip_file(path, &size) else { return nil }
        defer { free(bytes) }
        pattern = Self.pattern(svg: String(cString: bytes))
        return pattern
    }

    // MARK: - The pattern

    enum PathOp {
        case move(Double, Double)
        case line(Double, Double)
        case cubic(Double, Double, Double, Double, Double, Double)
        case close
    }

    static func builtinPattern() -> Pattern {
        guard let url = Bundle.module.url(forResource: "builtin-wallpaper", withExtension: "svg", subdirectory: "Mac"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return .paths([], CGSize(width: 1440, height: 2960)) }
        return pattern(svg: text)
    }

    /// The paths of a pattern's SVG and the area its `viewBox` gives them (Telegram's are 1440 × 2960).
    static func pattern(svg text: String) -> Pattern {
        var box = CGSize(width: 1440, height: 2960)
        if let start = text.range(of: "viewBox=\""), let end = text[start.upperBound...].firstIndex(of: "\"") {
            let numbers = text[start.upperBound..<end].split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
            if numbers.count == 4, numbers[2] > 0, numbers[3] > 0 { box = CGSize(width: numbers[2], height: numbers[3]) }
        }
        var result: [[PathOp]] = []
        var rest = Substring(text)
        while let start = rest.range(of: " d=\"") {
            rest = rest[start.upperBound...]
            guard let end = rest.firstIndex(of: "\"") else { break }
            result.append(parsePath(String(rest[..<end])))
            rest = rest[rest.index(after: end)...]
        }
        return .paths(result, box)
    }

    /// SVG path data with M, L, H, V, C, S, Q, T and Z, absolute and relative (arcs become lines).
    static func parsePath(_ d: String) -> [PathOp] {
        var ops: [PathOp] = []
        var tokens: [Character] = Array(d)
        var i = 0
        func skip() { while i < tokens.count, tokens[i] == " " || tokens[i] == "," || tokens[i] == "\n" || tokens[i] == "\t" || tokens[i] == "\r" { i += 1 } }
        func number() -> Double? {
            skip()
            guard i < tokens.count else { return nil }
            let start = i
            if tokens[i] == "-" || tokens[i] == "+" { i += 1 }
            var dot = false, digits = false
            while i < tokens.count {
                let ch = tokens[i]
                if ch.isNumber { digits = true; i += 1 }
                else if ch == ".", !dot { dot = true; i += 1 }
                else if (ch == "e" || ch == "E"), digits {
                    i += 1
                    if i < tokens.count, tokens[i] == "-" || tokens[i] == "+" { i += 1 }
                } else { break }
            }
            guard digits else { i = start; return nil }
            return Double(String(tokens[start..<i]))
        }
        var x = 0.0, y = 0.0, sx = 0.0, sy = 0.0
        var lastControl: (Double, Double)?, lastQuad: (Double, Double)?
        var command: Character = "M"
        tokens.append(" ")
        while true {
            skip()
            guard i < tokens.count - 1 else { break }
            if tokens[i].isLetter, tokens[i] != "e", tokens[i] != "E" { command = tokens[i]; i += 1 }
            let rel = command.isLowercase
            let bx = rel ? x : 0, by = rel ? y : 0
            var control: (Double, Double)?, quad: (Double, Double)?
            switch command.uppercased().first! {
            case "M":
                guard let a = number(), let b = number() else { return ops }
                x = bx + a; y = by + b; sx = x; sy = y
                ops.append(.move(x, y))
                command = rel ? "l" : "L"
            case "L":
                guard let a = number(), let b = number() else { return ops }
                x = bx + a; y = by + b; ops.append(.line(x, y))
            case "H":
                guard let a = number() else { return ops }
                x = bx + a; ops.append(.line(x, y))
            case "V":
                guard let b = number() else { return ops }
                y = (rel ? y : 0) + b; ops.append(.line(x, y))
            case "C":
                guard let x1 = number(), let y1 = number(), let x2 = number(), let y2 = number(), let ex = number(), let ey = number() else { return ops }
                ops.append(.cubic(bx + x1, by + y1, bx + x2, by + y2, bx + ex, by + ey))
                control = (bx + x2, by + y2); x = bx + ex; y = by + ey
            case "S":
                guard let x2 = number(), let y2 = number(), let ex = number(), let ey = number() else { return ops }
                let c1 = lastControl.map { (2 * x - $0.0, 2 * y - $0.1) } ?? (x, y)
                ops.append(.cubic(c1.0, c1.1, bx + x2, by + y2, bx + ex, by + ey))
                control = (bx + x2, by + y2); x = bx + ex; y = by + ey
            case "Q", "T":
                let q: (Double, Double)
                if command.uppercased() == "Q" {
                    guard let qx = number(), let qy = number() else { return ops }
                    q = (bx + qx, by + qy)
                } else {
                    q = lastQuad.map { (2 * x - $0.0, 2 * y - $0.1) } ?? (x, y)
                }
                guard let ex = number(), let ey = number() else { return ops }
                let end = (bx + ex, by + ey)
                ops.append(.cubic(x + 2 / 3 * (q.0 - x), y + 2 / 3 * (q.1 - y), end.0 + 2 / 3 * (q.0 - end.0), end.1 + 2 / 3 * (q.1 - end.1), end.0, end.1))
                quad = q; x = end.0; y = end.1
            case "A":
                guard number() != nil, number() != nil, number() != nil, number() != nil, number() != nil,
                      let ex = number(), let ey = number() else { return ops }
                x = bx + ex; y = by + ey; ops.append(.line(x, y))
            case "Z":
                ops.append(.close); x = sx; y = sy
                skip()
                // Z takes no numbers: anything but a new command ends the path.
                if i < tokens.count - 1, !tokens[i].isLetter { return ops }
            default:
                return ops
            }
            lastControl = control; lastQuad = quad
        }
        return ops
    }
}

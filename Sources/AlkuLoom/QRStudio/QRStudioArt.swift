import AlkuCore
import AlkuTheme
import CAlkuMedia
import Foundation
import LoomLinux

/// What a QR studio's card and poster are made of, drawn without its window: the Mac's QrStudioCodePaths, QrStudioCardExport
/// and QrStudioExportRenderer. The Mac lets the pictures behind the card drift; here they stand where it starts them.
struct QRStudioArt {
    enum Backdrop {
        case color(QRPalette)
        /// A chat theme's wallpaper; `path` is its pattern, once here.
        case theme(id: String, ChatBackground, path: String?)
        case emoji([Bitmap?], QRPalette)
        case gift(inner: RGBA, outer: RGBA, pattern: RGBA, symbol: Bitmap?, model: Bitmap?)
    }
    var backdrop: Backdrop
    var link: String
    /// Without the @; "" when the code is for something without a name.
    var username: String

    // MARK: Colours

    private var themeColors: [RGBA] { if case let .theme(_, background, _) = backdrop { return background.colors.map { RGBA(hex: $0) } }; return [] }
    var ink: RGBA {
        switch backdrop {
        case let .color(palette), let .emoji(_, palette): return palette.ink
        case let .gift(inner, outer, _, _, _): return .qrInk(center: inner, edge: outer)
        case .theme:
            guard let first = themeColors.first, let last = themeColors.last else { return RGBA(hex: 0x3e88f7).qrInk }
            return .qrInk(center: first, edge: last)
        }
    }
    var base: RGBA {
        switch backdrop {
        case let .color(palette), let .emoji(_, palette): return palette.colors[4]
        case let .gift(_, outer, _, _, _): return outer
        case .theme: return themeColors.first ?? .white
        }
    }
    var isLight: Bool { if case .theme = backdrop { return true }; return false }
    /// A theme's colours run through the code and the name; empty: they are in the ink.
    var fill: [RGBA] {
        let dimmed = themeColors.map { RGBA.mix($0, .black, 0.3) }
        return dimmed.count == 1 ? [dimmed[0], dimmed[0]] : dimmed
    }
    /// The glass of its buttons (QrStudioGlass).
    var glass: RGBA {
        var color = base
        if case let .gift(inner, outer, _, _, _) = backdrop { color = .mix(outer, inner, 0.1) }
        if !themeColors.isEmpty { let n = Double(themeColors.count); color = RGBA(themeColors.reduce(0) { $0 + $1.r } / n, themeColors.reduce(0) { $0 + $1.g } / n, themeColors.reduce(0) { $0 + $1.b } / n) }
        let light = (max(color.r, color.g, color.b) + min(color.r, color.g, color.b)) / 2 > 0.8
        func overlay(_ c: Double) -> Double { c + ((c < 0.5 ? (light ? 2 * c : 0) : (light ? 1 : 1 - 2 * (1 - c))) - c) * 0.25 }
        return RGBA(overlay(color.r), overlay(color.g), overlay(color.b))
    }
    var glassIsDark: Bool { let c = glass; return (max(c.r, c.g, c.b) + min(c.r, c.g, c.b)) / 2 <= 0.8 }

    // MARK: The code

    static let codeSide = 200.0
    /// The part of the code its middle circle takes (in modules, of `size`).
    static func logoRadius(_ size: Int) -> Double { Double(size) * 0.135 }
    static func isInLogo(_ x: Int, _ y: Int, _ size: Int) -> Bool {
        let middle = Double(size - 1) / 2
        return hypot(Double(x) - middle, Double(y) - middle) < logoRadius(size) + 0.5
    }

    struct Paths { var body = PathBuilder(), frames = PathBuilder(), balls = PathBuilder(), logo = PathBuilder(); var logoDiameter = 0.0 }

    /// The code's shapes in a square of `side` pixels at (x, y): modules that touch flow into each other, the three eyes are
    /// rounded, the middle is left for the plane.
    static func paths(_ code: QRCode, side: Double, x ox: Double = 0, y oy: Double = 0) -> Paths {
        var paths = Paths()
        let n = code.size, unit = side / Double(n), k = 1 - 0.5522847498
        func isEye(_ x: Int, _ y: Int) -> Bool { (x < 7 && y < 7) || (x >= n - 7 && y < 7) || (x < 7 && y >= n - 7) }
        func dark(_ x: Int, _ y: Int) -> Bool { code[x, y] && !isEye(x, y) && !isInLogo(x, y, n) }
        /// A rectangle with corners of its own radius each: top left, top right, bottom right, bottom left.
        func rect(_ path: PathBuilder, _ x: Double, _ y: Double, _ side: Double, _ r: (Double, Double, Double, Double)) {
            let right = x + side, bottom = y + side
            path.moveTo(x + r.0, y)
            path.lineTo(right - r.1, y)
            path.cubicTo(right - r.1 * k, y, right, y + r.1 * k, right, y + r.1)
            path.lineTo(right, bottom - r.2)
            path.cubicTo(right, bottom - r.2 * k, right - r.2 * k, bottom, right - r.2, bottom)
            path.lineTo(x + r.3, bottom)
            path.cubicTo(x + r.3 * k, bottom, x, bottom - r.3 * k, x, bottom - r.3)
            path.lineTo(x, y + r.0)
            path.cubicTo(x, y + r.0 * k, x + r.0 * k, y, x + r.0, y)
            path.close()
        }
        let convex = unit / 3, concave = unit / 4
        for y in 0..<n {
            for x in 0..<n {
                let px = ox + Double(x) * unit, py = oy + Double(y) * unit
                if dark(x, y) {
                    let left = dark(x - 1, y), right = dark(x + 1, y), top = dark(x, y - 1), bottom = dark(x, y + 1)
                    rect(paths.body, px, py, unit, (left || top ? 0 : convex, right || top ? 0 : convex, right || bottom ? 0 : convex, left || bottom ? 0 : convex))
                } else {
                    // The inner corner between two modules, filled round.
                    for (dx, dy) in [(-1, -1), (1, -1), (1, 1), (-1, 1)] where dark(x + dx, y) && dark(x, y + dy) && dark(x + dx, y + dy) {
                        let cx = dx < 0 ? px : px + unit, cy = dy < 0 ? py : py + unit, sx = Double(-dx) * concave, sy = Double(-dy) * concave
                        paths.body.moveTo(cx, cy)
                        // Every shape runs the same way round, so that they add up where they touch.
                        if dx * dy > 0 {
                            paths.body.lineTo(cx + sx, cy)
                            paths.body.cubicTo(cx + sx * k, cy, cx, cy + sy * k, cx, cy + sy)
                        } else {
                            paths.body.lineTo(cx, cy + sy)
                            paths.body.cubicTo(cx, cy + sy * k, cx + sx * k, cy, cx + sx, cy)
                        }
                        paths.body.close()
                    }
                }
            }
        }
        for (x, y) in [(0, 0), (n - 7, 0), (0, n - 7)] {
            let px = ox + Double(x) * unit, py = oy + Double(y) * unit
            func same(_ r: Double) -> (Double, Double, Double, Double) { (r, r, r, r) }
            rect(paths.frames, px, py, unit * 7, same(unit * 7 * 0.3))
            rect(paths.frames, px + unit, py + unit, unit * 5, same(unit * 5 * 0.24))
            rect(paths.balls, px + unit * 2, py + unit * 2, unit * 3, same(unit * 3 * 0.3))
        }
        paths.logoDiameter = side * (logoRadius(n) * 2 - 1.3) / Double(n)
        let d = paths.logoDiameter, start = (side - d) / 2
        rect(paths.logo, ox + start, oy + start, d, (d / 2, d / 2, d / 2, d / 2))
        return paths
    }

    /// The code in a card that starts at (x, y) of the canvas, `scale` pixels a point.
    private func drawCode(_ canvas: Canvas, cardHeight: Double, x: Double, y: Double, scale: Double) {
        // A quarter of a code may be lost: the middle takes 7 % of it.
        guard let code = QRCode.encode(link, correction: .quartile) else { return }
        let side = Self.codeSide * scale, left = x + 50 * scale, top = y + 50 * scale, paths = Self.paths(code, side: side, x: left, y: top)
        let ink = ink.canvas, fill = fill
        for (path, evenOdd) in [(paths.body, false), (paths.frames, true), (paths.balls, false), (paths.logo, false)] {
            guard !fill.isEmpty else { canvas.fillPath(path, evenOdd, ink); continue }
            canvas.pushClip(path, evenOdd)
            gradient(canvas, cardHeight: cardHeight, x: x, y: y, scale: scale)
            canvas.popClip()
        }
        // The plane's animation, its first picture.
        let planeSide = paths.logoDiameter + 8 * scale, pixels = max(8, Int(planeSide.rounded(.up)))
        if let path = AuthAnimationLayer.path("PlaneLogoPlain"), let plane = FrameSource(path: path),
           let bitmap = Bitmap(bgra: StickerPixels.repaint(plane.render(frame: 0, width: pixels, height: pixels), .white), width: pixels, height: pixels, stride: pixels * 4) {
            canvas.drawBitmap(bitmap, Matrix(1, 0, 0, 1, left + (side - planeSide) / 2, top + (side - planeSide) / 2 - scale), alpha: 1, smooth: true)
        }
    }

    private func gradient(_ canvas: Canvas, cardHeight: Double, x: Double, y: Double, scale: Double) {
        let fill = fill
        for (i, color) in fill.enumerated() { canvas.addStop(Double(i) / Double(max(1, fill.count - 1)), color.canvas) }
        // The line across the card's unit square, which a card higher than wide turns.
        let w = Self.cardWidth * scale, h = cardHeight * scale, length = 2 / (1 / (w * w) + 1 / (h * h))
        canvas.fillLinearGradient(x, y, x + length / w, y + length / h)
    }

    // MARK: The card

    static let cardWidth = 300.0, cardRadius = 40.0
    static func cardHeight(_ username: String) -> Double { username.isEmpty ? 300 : 319 }
    /// The name under the code: "@" and capitals, 24 points and smaller until it fits, its line's middle here.
    static func nameMiddle(_ height: Double) -> Double { (250 + height) / 2 }
    static func nameFont(_ username: String) -> (points: Double, width: Double, ascent: Double, descent: Double) {
        var points = 24.0, line = nameLine(username, points)
        while let long = line, Double(long.width) > 260, points > 12 {
            points = max(12, min(points - 0.25, (points * 260 / Double(long.width) * 4).rounded(.down) / 4))
            line = nameLine(username, points)
        }
        return (points, Double(line?.width ?? 0), Double(line?.ascent ?? 0), Double(line?.descent ?? 0))
    }
    static func nameText(_ username: String) -> String { "@" + username.uppercased() }
    private static func nameLine(_ username: String, _ points: Double) -> TextLine? {
        guard let layout = try? FontSystem.createTextLayout(nameText(username)) else { return nil }
        try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float(points), 700, false, 0, 0, 0)
        return try? layout.createLine(0, layout.length)
    }

    func drawCard(_ canvas: Canvas, x: Double, y: Double, scale: Double) {
        let height = Self.cardHeight(username), card = PathBuilder()
        let r = Self.cardRadius * scale, w = Self.cardWidth * scale, h = height * scale, k = r * (1 - 0.5522847498)
        card.moveTo(x + r, y)
        card.lineTo(x + w - r, y)
        card.cubicTo(x + w - k, y, x + w, y + k, x + w, y + r)
        card.lineTo(x + w, y + h - r)
        card.cubicTo(x + w, y + h - k, x + w - k, y + h, x + w - r, y + h)
        card.lineTo(x + r, y + h)
        card.cubicTo(x + k, y + h, x, y + h - k, x, y + h - r)
        card.lineTo(x, y + r)
        card.cubicTo(x, y + k, x + k, y, x + r, y)
        card.close()
        canvas.setShadow(0, 12 * scale, 22 * scale, Color(r: 0, g: 0, b: 0, a: isLight ? 0.12 : 0.08))
        canvas.fillPath(card, false, Color(r: 1, g: 1, b: 1, a: 1))
        canvas.setShadow(0, 0, 0, nil)
        drawCode(canvas, cardHeight: height, x: x, y: y, scale: scale)
        guard !username.isEmpty, let line = Self.nameLine(username, Self.nameFont(username).points * scale) else { return }
        let left = x + (w - Double(line.width)) / 2, base = y + Self.nameMiddle(height) * scale + (Double(line.ascent) - Double(line.descent)) / 2
        let colors = fill, width = max(1, Double(line.width))
        // Text takes one colour a letter's run here, where the Mac's gradient runs through it: the name in narrow strips.
        let strips = colors.isEmpty ? 1 : 48
        for i in 0..<strips {
            let part = PathBuilder(), step = width / Double(strips)
            if strips > 1 {
                part.rect((left + Double(i) * step).rounded(), y, (left + Double(i + 1) * step).rounded() - (left + Double(i) * step).rounded(), h)
                canvas.pushClip(part, false)
            }
            let share = ((left + (Double(i) + 0.5) * step - x) / w + Self.nameMiddle(height) / height) / 2, at = share * Double(colors.count - 1), j = max(0, min(colors.count - 2, Int(at)))
            let color = colors.isEmpty ? ink : RGBA.mix(colors[j], colors[j + 1], min(1, max(0, at - Double(j))))
            for run in 0..<4 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, left, base), color.canvas) }
            if strips > 1 { canvas.popClip() }
        }
    }

    /// The code alone in its square (the window draws the card round it).
    func code(pixels side: Int) -> [UInt8]? {
        guard let canvas = Canvas(width: side, height: side) else { return nil }
        let scale = Double(side) / Self.codeSide
        drawCode(canvas, cardHeight: Self.cardHeight(username), x: -50 * scale, y: -50 * scale, scale: scale)
        return canvas.pixels()
    }

    // MARK: Behind the card

    /// One picture of a pattern, in points.
    struct Item { var symbol = false; var index = 0; var x: Double; var y: Double; var side: Double; var degrees: Double }

    private static func part(_ x: Double) -> Double { x - x.rounded(.down) }
    static func hash(_ r: Int, _ c: Int) -> Double {
        var h = UInt64(bitPattern: Int64(r)) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(bitPattern: Int64(c)) &* 0xC2B2_AE3D_27D4_EB4F
        h ^= h >> 31; h &*= 0xBF58_476D_1CE4_E5B9; h ^= h >> 27; h &*= 0x94D0_49BB_1331_11EB; h ^= h >> 31
        return Double(h >> 11) / Double(UInt64(1) << 53)
    }

    /// QrStudioLattice.cells at its first moment: rows shifted by half a step, each cell a little off its place.
    private static func cells(_ size: CGSize, dx: Double, dy: Double, orbit: ClosedRange<Double>, margin: Double) -> [(r: Int, c: Int, x: Double, y: Double, hash: Double)] {
        var out: [(Int, Int, Double, Double, Double)] = []
        for r in Int((-margin / dy).rounded(.down))...Int(((Double(size.height) + margin) / dy).rounded(.up)) {
            let shift = r % 2 == 0 ? 0 : dx / 2
            for c in Int(((-margin - shift) / dx).rounded(.down))...Int(((Double(size.width) + margin - shift) / dx).rounded(.up)) {
                let h = hash(r, c), radius = orbit.lowerBound + (orbit.upperBound - orbit.lowerBound) * part(h * 31.7), a = h * 6.283
                out.append((r, c, Double(c) * dx + shift + radius * cos(a), Double(r) * dy + radius * sin(a), h))
            }
        }
        return out
    }

    private static let margin = 90 * 1.3

    static func emojiItems(_ size: CGSize, count: Int) -> [Item] {
        guard count > 0 else { return [] }
        return cells(size, dx: 86, dy: 70, orbit: 3...10, margin: margin).map { cell in
            let phase = cell.hash * 2 * .pi, q = cell.c - (cell.r - (cell.r & 1)) / 2, value = (q - cell.r) % count
            return Item(index: value < 0 ? value + count : value, x: cell.x, y: cell.y + 3 * sin(phase), side: 38 * (cell.r % 2 == 0 ? 1.3 : 0.9) * (0.92 + 0.16 * cell.hash),
                        degrees: (cell.hash - 0.5) * 26 + 4 * sin(phase))
        }
    }

    static func giftItems(_ size: CGSize) -> [Item] {
        let models = cells(size, dx: 170, dy: 150, orbit: 5...12, margin: margin + 60).map { cell -> Item in
            let h = cell.hash
            return Item(x: cell.x + (part(h * 3.7) - 0.5) * 76, y: cell.y + (part(h * 5.3) - 0.5) * 64, side: 62 + 32 * part(h * 11.9), degrees: (part(h * 17.3) - 0.5) * 22)
        }
        let symbols = cells(size, dx: 44, dy: 38, orbit: 2...7, margin: margin).compactMap { cell -> Item? in
            let h = cell.hash, x = cell.x + (part(h * 3.1) - 0.5) * 38, y = cell.y + (part(h * 6.7) - 0.5) * 32
            guard part(h * 23.17) > 0.24, !models.contains(where: { hypot($0.x - x, $0.y - y) < $0.side * 0.66 }) else { return nil }
            let large = part(h * 41.9)
            return Item(symbol: true, x: x, y: y, side: 21 * (0.55 + 0.75 * large * large), degrees: (part(h * 7.31) - 0.5) * 70)
        }
        return symbols + models
    }

    /// QrStudioEdgeSqueeze: pictures crowd and shrink towards the edges instead of being cut.
    static func squeezed(_ x: Double, _ y: Double, _ size: CGSize) -> (x: Double, y: Double, scale: Double, alpha: Double) {
        func axis(_ v: Double, _ length: Double) -> (Double, Double) {
            if v < 90, v <= length - v { let g = exp(v / 90 - 1); return (90 * g, g) }
            let w = length - v
            if w < 90 { let g = exp(w / 90 - 1); return (length - 90 * g, g) }
            return (v, 1)
        }
        let (px, sx) = axis(x, Double(size.width)), (py, sy) = axis(y, Double(size.height)), k = min(sx, sy), a = min(1, max(0, (k - 0.08) / 0.17))
        return (px, py, k, a * a * (3 - 2 * a))
    }

    /// Fills the canvas (`size` points at `scale`). `card`: where the card's middle is and how large it is drawn; the pattern
    /// lies round it as in the window, whose size is `screen`.
    func drawBackground(_ canvas: Canvas, size: CGSize, scale: Double, screen: CGSize, card: (x: Double, y: Double, scale: Double), screenCard: (x: Double, y: Double)) {
        let w = Double(size.width) * scale, h = Double(size.height) * scale
        func mesh(_ palette: QRPalette) {
            let small = palette.mesh(width: 72, height: 128)
            if let bitmap = Bitmap(bgra: small, width: 72, height: 128, stride: 288) { canvas.drawBitmap(bitmap, Matrix(w / 72, 0, 0, h / 128, 0, 0), alpha: 1, smooth: true) }
        }
        func pattern(_ items: [Item], _ picture: (Item) -> (Bitmap, Double)?) {
            for item in items {
                let place = Self.squeezed(card.x + (item.x - screenCard.x) * card.scale, card.y + (item.y - screenCard.y) * card.scale, size)
                guard place.alpha > 0, let (bitmap, opacity) = picture(item) else { continue }
                let side = item.side * card.scale * place.scale * scale, k = side / Double(bitmap.width), a = item.degrees * .pi / 180, half = Double(bitmap.width) / 2
                let c = cos(a) * k, s = sin(a) * k
                canvas.drawBitmap(bitmap, Matrix(c, s, -s, c, place.x * scale - c * half + s * half, place.y * scale - s * half - c * half), alpha: place.alpha * opacity, smooth: true)
            }
        }
        switch backdrop {
        case let .color(palette): mesh(palette)
        case let .emoji(pictures, palette):
            mesh(palette)
            pattern(Self.emojiItems(screen, count: pictures.count)) { item in pictures[item.index].map { ($0, 1) } }
        case let .theme(_, background, path):
            guard let palette = Palette.builtIn("dayClassic") else { return }
            let painter = Wallpaper(palette: palette, scale: scale)
            var shown = background
            if path == nil { shown.kind = .fill }
            painter.set(shown, path: path)
            if let pixels = painter.pixels(Int(w), Int(h)), let bitmap = Bitmap(bgra: pixels, width: Int(w), height: Int(h), stride: Int(w) * 4) { canvas.drawBitmap(bitmap, Matrix(1, 0, 0, 1, 0, 0), alpha: 1, smooth: false) }
        case let .gift(inner, outer, _, symbol, model):
            canvas.clear(outer.canvas)
            canvas.addStop(0, inner.canvas)
            canvas.addStop(1, outer.canvas)
            let x = (card.x + (Double(screen.width) / 2 - screenCard.x) * card.scale) * scale, y = (card.y + (Double(screen.height) / 2 - screenCard.y) * card.scale) * scale
            canvas.fillRadialGradient(center: x, y, radius: 500 * card.scale * scale, origin: x, y, Matrix(1, 0, 0, 1, 0, 0))
            pattern(Self.giftItems(screen)) { $0.symbol ? symbol.map { ($0, 0.42) } : model.map { ($0, 1) } }
        }
    }

    /// The window's middle for a card with its pill under it (QrStudioCardMetrics.cardCenterY).
    static func cardMiddle(_ size: CGSize, username: String) -> Double { Double(size.height) / 2 - 9.5 - 20 }

    /// What stands behind the card in the window.
    func stage(_ size: CGSize, scale: Double) -> (pixels: [UInt8], width: Int, height: Int)? {
        let w = Int(Double(size.width) * scale), h = Int(Double(size.height) * scale), y = Self.cardMiddle(size, username: username)
        guard w > 0, h > 0, let canvas = Canvas(width: w, height: h) else { return nil }
        drawBackground(canvas, size: size, scale: scale, screen: size, card: (Double(size.width) / 2, y, 1), screenCard: (Double(size.width) / 2, y))
        return (canvas.pixels(), w, h)
    }

    /// The picture to save and send: the card on its background, 1080 × 1920.
    func poster(screen: CGSize) -> (pixels: [UInt8], width: Int, height: Int)? {
        let size = CGSize(width: 360, height: 640), scale = 3.0, height = Self.cardHeight(username)
        guard let canvas = Canvas(width: 1080, height: 1920) else { return nil }
        let k = min(1, 360 * 0.74 / Self.cardWidth, 640 * 0.62 / height)
        drawBackground(canvas, size: size, scale: scale, screen: screen, card: (180, 320, k), screenCard: (Double(screen.width) / 2, Self.cardMiddle(screen, username: username)))
        drawCard(canvas, x: (180 - Self.cardWidth * k / 2) * scale, y: (320 - height * k / 2) * scale, scale: k * scale)
        return (canvas.pixels(), 1080, 1920)
    }

    func writePoster(screen: CGSize) -> String? {
        guard let picture = poster(screen: screen) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-qr-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent("qr-code.jpg").path
        return am_write_jpeg(path, picture.pixels, Int32(picture.width), Int32(picture.height), 92) == 0 ? path : nil
    }
}

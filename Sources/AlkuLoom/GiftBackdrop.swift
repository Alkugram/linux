import AlkuTheme
import Foundation
import LoomLinux
import LoomUI
import LoomUICore

/// Where a collectible's backdrop has its light and its symbols: the Mac's UniqueGiftBackgroundGeometry, number for number.
struct GiftBackdrop: Equatable {
    enum Density { case small, compact, regular }
    struct Glyph: Equatable { var x, y, side, alpha: Double }

    var width, height: Double
    /// The gift's middle.
    var centerY: Double
    var defaultHeight: Double
    var fromTop = false
    var density: Density
    var radius = 0.0

    init(_ style: GiftArt.Style, width: Double, height: Double, centerY: Double, radius: Double = 0) {
        (self.width, self.height, self.centerY, self.radius) = (width, height, centerY, min(radius, min(width, height) / 2))
        defaultHeight = style == .header ? 300 : height
        fromTop = style == .header
        density = width <= 60 ? .small : style == .item || width < 150 ? .compact : .regular
    }

    /// The gradient's place and, in it, its ellipse around the gift.
    var gradient: (x: Double, y: Double, width: Double, height: Double) { ((width - defaultHeight) / 2, fromTop ? 0 : height - defaultHeight, defaultHeight, defaultHeight) }
    var ellipse: (x: Double, y: Double, rx: Double, ry: Double) {
        let frame = gradient, start = frame.height > 0 ? centerY / frame.height : 0.5
        return (frame.x + frame.width / 2, frame.y + start * frame.height, frame.width / 2, abs(1 - start) * frame.height)
    }

    /// Five circles of six symbols; `fraction`: how far they have flown into the gift.
    func glyphs(_ fraction: Double = 0) -> [Glyph] {
        let k: (Double, Double, Double) = density == .small ? (0.35, 0.3, 0.4) : density == .compact ? (0.6, 0.6, 0.83) : (1, 1, 1)
        let base = 72 * k.0, step = 28 * k.1, side = 26 * k.2, span = Double.pi / 3
        var random = Random(123)
        return (0..<5).flatMap { row in
            (0..<6).map { i in
                let far = base + Double(row) * step, gone = Self.gone(fraction * 1.6, max(0, min(1, far / (base * 2))))
                let distance = far * (1 - gone) + 20 * gone, angle = -Double.pi / 2 + Double(i) * span + (row % 2 != 0 ? span / 2 : 0)
                let size = (side * (0.7 + Double(random.next()) * (1 - 0.7))).rounded(.down)
                return Glyph(x: width / 2 + cos(angle) * distance - size / 2, y: centerY + sin(angle) * distance - size / 2, side: size, alpha: 1 - gone)
            }
        }
    }

    /// uniqueGiftPatternScaleValue: a window of 0.8 passes over the circles, the nearest first.
    static func gone(_ fraction: Double, _ t: Double) -> Double {
        let at = (1 - fraction) * -0.8 + fraction
        return 1 - bezier(max(0, min(0.8, t - at)) / 0.8)
    }
    /// cubic-bezier(0.6, 0, 0.4, 1)
    private static func bezier(_ x: Double) -> Double {
        func value(_ t: Double, _ a: Double, _ b: Double) -> Double { ((((1 - 3 * b + 3 * a) * t) + (3 * b - 6 * a)) * t + 3 * a) * t }
        var t = x
        for _ in 0..<4 {
            let slope = 3 * (1 - 3 * 0.4 + 3 * 0.6) * t * t + 2 * (3 * 0.4 - 6 * 0.6) * t + 3 * 0.6
            if slope == 0 { break }
            t -= (value(t, 0.6, 0.4) - x) / slope
        }
        let y = value(t, 0, 1)
        return y >= 0.997 ? 1 : y
    }

    /// Metal's Loki generator, in the Mac's single precision.
    struct Random {
        private var seed: Float
        init(_ s0: UInt32, _ s1: UInt32 = 0, _ s2: UInt32 = 0) {
            seed = Float(Self.mix(Self.mix(Self.mix(s0 &* 1_099_087_573) ^ (s1 &* 1_099_087_573)) ^ (s2 &* 1_099_087_573))) * 2.3283064365387e-10
        }
        mutating func next() -> Float {
            defer { seed = Float(Self.mix(UInt32(seed * Float(1_099_087_573 as UInt32)))) * 2.3283064365387e-10 }
            return seed
        }
        private static func taus(_ z: UInt32, _ a: UInt32, _ b: UInt32, _ c: UInt32, _ mask: UInt32) -> UInt32 { ((z & mask) &<< c) ^ (((z &<< a) ^ z) &>> b) }
        private static func mix(_ z: UInt32) -> UInt32 {
            taus(z, 13, 19, 12, 429_496_729) ^ taus(z, 2, 25, 4, 4_294_967_288) ^ taus(z, 3, 11, 17, 429_496_280) ^ (z &* 1_664_525 &+ 1_013_904_223)
        }
    }

    /// The side of the symbol's mask in pixels.
    static let glyphSide = 96

    /// `glyph`: the symbol in white, `glyphSide` pixels square; nil until it is here.
    func draw(_ canvas: Canvas, scale s: Double, center: RGBA, edge: RGBA, pattern: RGBA, glyph: [UInt8]?) {
        if radius > 0 { canvas.pushClip(SettingsImages.rounded(0, 0, width * s, height * s, radius * s), false) }
        let whole = PathBuilder()
        whole.rect(0, 0, width * s, height * s)
        canvas.fillPath(whole, false, edge.canvas)
        let frame = gradient, light = ellipse
        if light.rx > 0, light.ry > 0 {
            let clip = PathBuilder()
            clip.rect(frame.x * s, frame.y * s, frame.width * s, frame.height * s)
            canvas.pushClip(clip, false)
            canvas.addStop(0, center.canvas)
            canvas.addStop(1, edge.canvas)
            canvas.fillRadialGradient(center: 0, 0, radius: 1, origin: 0, 0, Matrix(light.rx * s, 0, 0, light.ry * s, light.x * s, light.y * s))
            canvas.popClip()
        }
        if let glyph { drawSymbols(canvas, scale: s, pattern: pattern, glyph: glyph) }
        if radius > 0 { canvas.popClip() }
    }

    func drawSymbols(_ canvas: Canvas, scale s: Double, pattern: RGBA, glyph: [UInt8]) {
        if let marks = symbols(glyph, pattern, canvas.width, canvas.height, s) { canvas.drawBitmap(marks, .identity, alpha: 1, smooth: false) }
    }

    /// The symbols, together one mask for a light of their colour that ends 190 points from the gift.
    private func symbols(_ glyph: [UInt8], _ color: RGBA, _ w: Int, _ h: Int, _ s: Double) -> Bitmap? {
        guard let mask = Canvas(width: w, height: h) else { return nil }
        var sizes: [Int: Bitmap] = [:]
        for item in glyphs() where item.alpha > 0 && item.x < width && item.y < height && item.x + item.side > 0 && item.y + item.side > 0 {
            let side = Int((item.side * s).rounded())
            guard side > 0 else { continue }
            if sizes[side] == nil {
                let (small, sw, sh) = StickerPixels.fit(glyph, Self.glyphSide, Self.glyphSide, into: (side, side))
                sizes[side] = Bitmap(bgra: small, width: sw, height: sh, stride: sw * 4)
            }
            guard let bitmap = sizes[side] else { continue }
            let k = item.side * s / Double(bitmap.width)
            mask.drawBitmap(bitmap, Matrix(k, 0, 0, k, item.x * s, item.y * s), alpha: 0.8 * item.alpha, smooth: true)
        }
        var pixels = mask.pixels()
        let tall = defaultHeight.rounded(.down) / 2, cx = width / 2 * s, cy = centerY * s
        for y in 0..<h {
            let dy = (Double(y) + 0.5 - cy) / (tall * s)
            for x in 0..<w {
                let i = (y * w + x) * 4
                guard pixels[i + 3] > 0 else { continue }
                let dx = (Double(x) + 0.5 - cx) / (190 * s), a = Double(pixels[i + 3]) * 0.6 * max(0, 1 - (dx * dx + dy * dy).squareRoot())
                pixels[i] = UInt8((color.b * a).rounded()); pixels[i + 1] = UInt8((color.g * a).rounded()); pixels[i + 2] = UInt8((color.r * a).rounded()); pixels[i + 3] = UInt8(a.rounded())
            }
        }
        return Bitmap(bgra: pixels, width: w, height: h, stride: w * 4)
    }
}

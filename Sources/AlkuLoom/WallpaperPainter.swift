import Foundation
import LoomUICore

/// How the Mac lays a wallpaper over the chat (BackgroundView): the area is at least 500 points high for the pattern, which is
/// fitted to its height and repeated from the left, or covers it once when it is wider; a picture covers the area, centred.
/// So a wider window shows more of a pattern at the same size, and only a higher one makes it larger.
extension Wallpaper {
    struct PixelRect: Equatable { var x: Int, y: Int, width: Int, height: Int }

    /// A pattern over its fill: soft light in black, the fill through the shapes alone, or black shapes.
    enum Blend { case softLight(Double), shapes(Double), plain(Double) }

    struct Coverage {
        var width: Int, height: Int
        var alpha: [UInt8]
    }

    /// The drawn area in pixels, and the part of it that is wanted.
    struct Area {
        var width: Int, height: Int
        var part: PixelRect
        var scale: Double
        var layout: Layout

        /// Where a pattern of `size` points goes, in pixels (TileControl.update).
        func tiles(_ size: CGSize) -> [CGRect] {
            let w = Double(width) / scale, h = layout == .chat ? max(500, Double(height) / scale) : Double(height) / scale
            let iw = max(1, Double(size.width)), ih = max(1, Double(size.height))
            func pixels(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CGRect {
                CGRect(x: (x * scale).rounded(), y: (y * scale).rounded(), width: max(1, (w * scale).rounded()), height: max(1, (h * scale).rounded()))
            }
            let fit = min(w / iw, h / ih), tw = max(1, (iw * fit).rounded(.down)), th = max(1, (ih * fit).rounded(.down))
            guard layout == .chat, tw < w else {
                let fill = max(w / iw, h / ih), fw = (iw * fill).rounded(.up), fh = (ih * fill).rounded(.up)
                return [pixels((w - fw) / 2, (h - fh) / 2, fw, fh)]
            }
            let one = pixels(0, (h - th) / 2, tw, th)
            return (0..<Int((Double(width) / Double(one.width)).rounded(.up))).map { one.offsetBy(dx: CGFloat($0) * one.width, dy: 0) }
        }

        /// The part's BGRA pixels: `fill`, and the pattern's `coverage` from its first tile's corner on.
        /// Red, green and blue go through it as rows of their own, in loops without a branch: the compiler makes eight pixels
        /// of a step of them, and a window's wallpaper takes a millisecond on one core instead of ten.
        func composed(fill: Fill, coverage: (shapes: Coverage, x: Int, y: Int, repeats: Bool)?, blend: Blend) -> [UInt8] {
            var out = [UInt8](repeating: 255, count: part.width * part.height * 4)
            let painter = fill.painter(width: width, height: height), part = part, n = part.width
            out.withUnsafeMutableBytes { out in
                nonisolated(unsafe) let base = out.baseAddress!
                func rows(_ range: Range<Int>) {
                    let line = UnsafeMutablePointer<Float>.allocate(capacity: n * 4), shade = line + n * 3
                    defer { line.deallocate() }
                    for row in range {
                        let y = part.y + row, dst = (base + row * n * 4).assumingMemoryBound(to: UInt32.self)
                        painter.row(y, from: part.x, count: n, into: line)
                        let ty = coverage.map { y - $0.y } ?? -1
                        guard let coverage, ty >= 0, ty < coverage.shapes.height else {
                            // Beside the pattern the dark one is black, as its picture is.
                            var light: Float = 1
                            if coverage != nil, case .shapes = blend { light = 0 }
                            Self.put(line, n, dst) { g, _ in g * light }
                            continue
                        }
                        coverage.shapes.alpha.withUnsafeBufferPointer { alpha in
                            let tw = coverage.shapes.width, shapes = alpha.baseAddress! + ty * tw
                            var tx = part.x - coverage.x, i = 0
                            if coverage.repeats { tx %= tw; if tx < 0 { tx += tw } }
                            while i < n {
                                let inside = tx >= 0 && tx < tw, count = min(n - i, inside ? tw - tx : tx < 0 ? -tx : n - i), to = shade + i
                                if inside { let from = shapes + tx; for k in 0..<count { to[k] = Float(from[k]) * (1 / 255) } } else { to.update(repeating: 0, count: count) }
                                i += count
                                tx += count
                                if coverage.repeats, tx == tw { tx = 0 }
                            }
                        }
                        switch blend {
                        // Soft light with a black source is g².
                        case let .softLight(k): let k = Float(k); Self.put(line, n, dst) { g, a in g + (g * g - g) * (a * k) }
                        case let .shapes(k): let k = Float(k); Self.put(line, n, dst) { g, a in g * (k * a) }
                        case let .plain(k): let k = Float(k); Self.put(line, n, dst) { g, a in g * (1 - a * k) }
                        }
                    }
                }
                // Waiting for other cores costs more than a small picture does.
                if n * part.height > 2_000_000 { Wallpaper.inParallel(part.height, rows) } else { rows(0..<part.height) }
            }
            return out
        }

        /// A row's pixels: `mix` of each colour and of what the pattern has there (the fourth row of `line`).
        @inline(__always)
        private static func put(_ line: UnsafeMutablePointer<Float>, _ n: Int, _ dst: UnsafeMutablePointer<UInt32>, _ mix: (Float, Float) -> Float) {
            // Added to 2²³ a number has its whole part in its last bits: rounded, and without the check of a conversion.
            @inline(__always) func byte(_ v: Float) -> UInt32 { (max(0, min(255, v * 255)) + 8_388_608).bitPattern & 0xff }
            let green = line + n, blue = green + n, shade = blue + n
            for i in 0..<n {
                let a = shade[i]
                dst[i] = 0xff00_0000 | byte(mix(line[i], a)) << 16 | byte(mix(green[i], a)) << 8 | byte(mix(blue[i], a))
            }
        }
    }

    struct Fill {
        var colors: [(Float, Float, Float)]
        var rotation: Int
        var phase = 0

        func painter(width: Int, height: Int) -> Painter {
            guard colors.count > 2 else { return Painter(fill: self, width: width, height: height) }
            let size = Wallpaper.gradientSize(Double(width), Double(height))
            let grid = Wallpaper.gradient(size.width, size.height, colors: colors, positions: Wallpaper.positions(phase)), spots = (0..<width).map { Painter.spot($0, width, size.width) }
            var wide: [Float] = []
            wide.reserveCapacity(width * 3 * size.height)
            for y in 0..<size.height {
                for c in 0..<3 { for (l, r, f) in spots { let a = grid[(y * size.width + l) * 3 + c]; wide.append(a + (grid[(y * size.width + r) * 3 + c] - a) * f) } }
            }
            return Painter(fill: self, width: width, height: height, grid: (wide, size.height))
        }

        struct Painter {
            var fill: Fill
            var width: Int, height: Int
            /// A freeform gradient's own few rows, each stretched over the area's width: its reds, its greens, its blues.
            var grid: (rows: [Float], height: Int)?

            /// The two of a gradient's `n` pixels that pixel `p` of `size` lies between, and how much of the second.
            static func spot(_ p: Int, _ size: Int, _ n: Int) -> (Int, Int, Float) {
                let g = (Float(p) + 0.5) / Float(size) * Float(n) - 0.5, low = max(0, min(n - 1, Int(g.rounded(.down))))
                return (low, min(n - 1, low + 1), max(0, min(1, g - Float(low))))
            }

            /// `count` pixels of row `y`, 0 to 1: the reds, then the greens, then the blues.
            func row(_ y: Int, from x0: Int, count: Int, into line: UnsafeMutablePointer<Float>) {
                if let grid {
                    let (ya, yb, f) = Self.spot(y, height, grid.height)
                    grid.rows.withUnsafeBufferPointer { rows in
                        for c in 0..<3 {
                            let a = rows.baseAddress! + (ya * 3 + c) * width + x0, b = rows.baseAddress! + (yb * 3 + c) * width + x0, to = line + c * count
                            for i in 0..<count { to[i] = a[i] + (b[i] - a[i]) * f }
                        }
                    }
                    return
                }
                let top = fill.colors.first ?? (0, 0, 0), bottom = fill.colors.last ?? top
                // BackgroundGradientView.updatePoints: 45° brings the first colour to the top right.
                let angle = Float(fill.rotation) * .pi / 180
                let vx = -Float(width) * sin(angle) / Float(height), vy = cos(angle)
                let start = 0.5 + ((Float(y) + 0.5) / Float(height) - 0.5) * vy, from = Float(x0) + 0.5, step = 1 / Float(width)
                for (c, (a, b)) in [(top.0, bottom.0), (top.1, bottom.1), (top.2, bottom.2)].enumerated() {
                    let to = line + c * count
                    for i in 0..<count { to[i] = a + (b - a) * max(0, min(1, start + ((from + Float(i)) * step - 0.5) * vx)) }
                }
            }
        }
    }

    /// The freeform gradient's own size: the area's, fitted into 16 × 16.
    static func gradientSize(_ width: Double, _ height: Double) -> (width: Int, height: Int) {
        var w = width, h = height
        if w > 16 { h = (h * 16 / w).rounded(.up); w = 16 }
        if h > 16 { w = (w * 16 / h).rounded(.up); h = 16 }
        return (max(1, Int(w)), max(1, Int(h)))
    }

    /// SoftwareGradientBackground's generateGradient: each pixel swirled about the centre, then the colours weighted by
    /// max(0, 0.92 - distance)³ to their points, whose y goes up.
    static func gradient(_ width: Int, _ height: Int, colors: [(Float, Float, Float)], positions: [(x: Double, y: Double)]) -> [Float] {
        var out = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            let dy = Float(y) / Float(height) - 0.5
            for x in 0..<width {
                let dx = Float(x) / Float(width) - 0.5
                let swirl = 0.35 * (dx * dx + dy * dy).squareRoot(), theta = swirl * swirl * 0.8 * 8
                let s = sin(theta), c = cos(theta)
                let px = max(0, min(1, 0.5 + dx * c - dy * s)), py = max(0, min(1, 0.5 + dx * s + dy * c))
                var sum: Float = 0, r: Float = 0, g: Float = 0, b: Float = 0
                for (color, position) in zip(colors, positions) {
                    let ex = px - Float(position.x), ey = py - Float(1 - position.y)
                    let d = max(0, 0.92 - (ex * ex + ey * ey).squareRoot()), weight = d * d * d
                    sum += weight; r += weight * color.0; g += weight * color.1; b += weight * color.2
                }
                let o = (y * width + x) * 3
                if sum > 0 { out[o] = r / sum; out[o + 1] = g / sum; out[o + 2] = b / sum }
            }
        }
        return out
    }

    /// The rows on every core: a window being resized draws its wallpaper anew at each step.
    static func inParallel(_ rows: Int, _ body: (Range<Int>) -> Void) {
        let parts = min(rows, max(1, ProcessInfo.processInfo.activeProcessorCount) * 2)
        guard parts > 1, rows > 64 else { return body(0..<rows) }
        withoutActuallyEscaping(body) { body in
            nonisolated(unsafe) let body = body
            DispatchQueue.concurrentPerform(iterations: parts) { body(rows * $0 / parts..<rows * ($0 + 1) / parts) }
        }
    }
}

extension Wallpaper.Bitmap {
    /// Half the size, each pixel the average of four.
    func halved() -> Wallpaper.Bitmap {
        let w = max(1, width / 2), h = max(1, height / 2)
        var out = [UInt8](repeating: 255, count: w * h * 4)
        pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { out in
                nonisolated(unsafe) let dst = out.baseAddress!
                nonisolated(unsafe) let src = src.baseAddress!
                Wallpaper.inParallel(h) { rows in
                    for y in rows {
                        let a = src + min(height - 1, y * 2) * width * 4, b = src + min(height - 1, y * 2 + 1) * width * 4
                        for x in 0..<w {
                            let l = min(width - 1, x * 2) * 4, r = min(width - 1, x * 2 + 1) * 4
                            for c in 0..<4 { dst[(y * w + x) * 4 + c] = UInt8((Int(a[l + c]) + Int(a[r + c]) + Int(b[l + c]) + Int(b[r + c]) + 2) / 4) }
                        }
                    }
                }
            }
        }
        return Wallpaper.Bitmap(pixels: out, width: w, height: h)
    }

    /// A part of the picture stretched to `size` pixels with its corner at `origin`; `keep` dims it.
    func sampled(part: Wallpaper.PixelRect, origin: (x: Double, y: Double), size: (width: Double, height: Double), keep: Double) -> [UInt8] {
        var source = self
        while Double(source.width) / size.width >= 2, source.width > 1, source.height > 1 { source = source.halved() }
        let sw = source.width, sh = source.height
        /// The two source pixels and how much of the second, in 256ths.
        func spots(_ start: Int, _ count: Int, _ origin: Double, _ k: Double, _ n: Int) -> [(Int, Int, Int)] {
            (0..<count).map { i in
                let s = (Double(start + i) + 0.5 - origin) * k - 0.5, low = max(0, min(n - 1, Int(s.rounded(.down))))
                return (low, min(n - 1, low + 1), max(0, min(256, Int(((s - Double(low)) * 256).rounded()))))
            }
        }
        let xs = spots(part.x, part.width, origin.x, Double(sw) / size.width, sw), ys = spots(part.y, part.height, origin.y, Double(sh) / size.height, sh)
        let dim = Int((keep * 256).rounded())
        var out = [UInt8](repeating: 255, count: part.width * part.height * 4)
        source.pixels.withUnsafeBufferPointer { src in
            xs.withUnsafeBufferPointer { xs in
                out.withUnsafeMutableBufferPointer { out in
                    nonisolated(unsafe) let dst = out.baseAddress!
                    nonisolated(unsafe) let src = src.baseAddress!
                    nonisolated(unsafe) let xs = xs
                    Wallpaper.inParallel(part.height) { rows in
                        for y in rows {
                            let (ya, yb, fy) = ys[y], a = src + ya * sw * 4, b = src + yb * sw * 4, line = dst + y * part.width * 4
                            for x in 0..<part.width {
                                let (xa, xb, fx) = xs[x]
                                for c in 0..<3 {
                                    let top = Int(a[xa * 4 + c]) * (256 - fx) + Int(a[xb * 4 + c]) * fx, bottom = Int(b[xa * 4 + c]) * (256 - fx) + Int(b[xb * 4 + c]) * fx
                                    line[x * 4 + c] = UInt8((((top * (256 - fy) + bottom * fy) >> 8) * dim) >> 16)
                                }
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    /// blurredImage(radius: 70): three box blurs of 71 pixels, done here on an eighth of the picture.
    func blurred() -> Wallpaper.Bitmap {
        var small = self, box = 71.0
        while box > 12, small.width > 8, small.height > 8 { small = small.halved(); box /= 2 }
        let reach = max(1, Int((box / 2).rounded(.down))), w = small.width, h = small.height
        func pass(_ src: [UInt8], count: Int, step: Int, lines: Int, lineStep: Int) -> [UInt8] {
            var out = src
            for line in 0..<lines {
                for c in 0..<3 {
                    let start = line * lineStep * 4 + c
                    func at(_ i: Int) -> Int { Int(src[start + max(0, min(count - 1, i)) * step * 4]) }
                    var sum = (-reach...reach).reduce(0) { $0 + at($1) }
                    for i in 0..<count {
                        out[start + i * step * 4] = UInt8(sum / (2 * reach + 1))
                        sum += at(i + reach + 1) - at(i - reach)
                    }
                }
            }
            return out
        }
        for _ in 0..<3 {
            small.pixels = pass(small.pixels, count: w, step: 1, lines: h, lineStep: w)
            small.pixels = pass(small.pixels, count: h, step: w, lines: w, lineStep: 1)
        }
        return small
    }
}

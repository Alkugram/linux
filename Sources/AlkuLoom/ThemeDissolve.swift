import Foundation

/// The window as it was, blown away over its new look (packages/DustLayer: ThemeDissolve.swift, ThemeDissolveShaders.metal): blocks of
/// 2 points go one after another from one side to the other within 0.38 seconds; most shrink in 0.09, one in 25 flies off with the wind.
public final class ThemeDissolve {
    static let sweep: Float = 0.38, jitter: Float = 0.18, ragged: Float = 0.16, drag: Float = 3.9, kick: Float = 125, lifeMin: Float = 0.32, lifeMax: Float = 0.6
    static let windX: Float = -1500, windY: Float = 870, specks: Float = 0.04, vanish: Float = 0.09, maxBlocks = 480_000
    public static let duration = Double(sweep + lifeMax)

    /// BGRA, premultiplied, `scale` pixels a point.
    private let source: [UInt8]
    public let width: Int, height: Int
    private let scale: Int
    let block: Int, columns: Int, rows: Int
    private let salt: UInt32, side: Float
    private var departures: [Float]

    /// `mirrored`: from the left to the right.
    public init?(pixels: [UInt8], width: Int, height: Int, scale: Int, mirrored: Bool, seed: UInt32 = .random(in: 0..<100_000)) {
        guard scale > 0, width > scale * 4, height > scale * 4, pixels.count >= width * height * 4 else { return nil }
        (source, self.width, self.height, self.scale, salt, side) = (pixels, width, height, scale, seed, mirrored ? -1 : 1)
        var block = 2
        func count(_ length: Int) -> Int { (length + block * scale - 1) / (block * scale) }
        while count(width) * count(height) > Self.maxBlocks, block < 16 { block += 1 }
        (self.block, columns, rows) = (block, count(width), count(height))
        departures = [Float](repeating: 0, count: columns * rows)
        let span = 0.64 + Self.ragged + Self.jitter
        for row in 0..<rows {
            let y = (Float(row) + 0.5) / Float(rows)
            for column in 0..<columns {
                let x = (Float(column) + 0.5) / Float(columns), across = mirrored ? 1 - x : x, index = row * columns + column
                let wave = Self.noise((y + across * 0.35) * 5, seed &+ 11) * 0.65 + Self.noise(y * 19 - across * 3, seed &+ 29) * 0.35 - 0.5
                let front = 0.64 * (1 - across) + Self.ragged * wave + Self.jitter * Self.hash(UInt32(index) &* 8 &+ seed)
                departures[index] = Self.sweep * max(0, min(1, (front + Self.ragged * 0.5) / span))
            }
        }
    }

    static func hash(_ value: UInt32) -> Float {
        var n = value
        n = (n << 13) ^ n
        n = n &* (n &* n &* 15731 &+ 789221) &+ 1376312589
        return Float(n & 0x7fffffff) / Float(0x7fffffff)
    }
    static func noise(_ x: Float, _ salt: UInt32) -> Float {
        let cell = floor(x), f = x - cell, i = UInt32(bitPattern: Int32(cell) + 4096)
        let a = hash(i &* 7 &+ salt), b = hash((i &+ 1) &* 7 &+ salt), u = f * f * (3 - 2 * f)
        return a + (b - a) * u
    }
    private static func smooth(_ from: Float, _ to: Float, _ x: Float) -> Float {
        let t = max(0, min(1, (x - from) / (to - from)))
        return t * t * (3 - 2 * t)
    }

    /// Everything as it is `time` seconds after the start.
    public func draw(at time: Double) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height * 4)
        let time = Float(time), side = block * scale
        out.withUnsafeMutableBufferPointer { out in
            source.withUnsafeBufferPointer { source in
                var moving: [(index: Int, age: Float)] = []
                for row in 0..<rows {
                    // The shader counts rows from the bottom.
                    let top = height - (row + 1) * side
                    var column = 0
                    while column < columns {
                        let index = row * columns + column
                        guard departures[index] >= time else { moving.append((index, time - departures[index])); column += 1; continue }
                        var end = column + 1
                        while end < columns, departures[row * columns + end] >= time { end += 1 }
                        let left = column * side, bytes = (min(width, end * side) - left) * 4
                        for y in max(0, top)..<(top + side) {
                            let at = (y * width + left) * 4
                            out.baseAddress!.advanced(by: at).update(from: source.baseAddress!.advanced(by: at), count: bytes)
                        }
                        column = end
                    }
                }
                for (index, age) in moving { fly(index, age, source, out) }
            }
        }
        return out
    }

    private func fly(_ index: Int, _ age: Float, _ source: UnsafeBufferPointer<UInt8>, _ out: UnsafeMutableBufferPointer<UInt8>) {
        let key = UInt32(index) &* 8 &+ salt, column = index % columns, row = index / columns
        let r1 = Self.hash(key &+ 1), size: Float, alpha: Float, glow: Float
        var dx: Float = 0, dy: Float = 0
        let (windX, windY) = (Self.windX * self.side, Self.windY)
        if Self.hash(key &+ 6) >= Self.specks {
            let progress = age / (Self.vanish * (0.7 + 0.6 * r1))
            guard progress < 1 else { return }
            let length = (windX * windX + windY * windY).squareRoot()
            (dx, dy) = (windX / length * 4 * progress * progress, windY / length * 4 * progress * progress)
            (size, alpha, glow) = (1 - progress * progress, 1 - progress, (1 - progress) * 0.12)
        } else {
            let progress = age / (Self.lifeMin + (Self.lifeMax - Self.lifeMin) * r1)
            guard progress < 1 else { return }
            let r2 = Self.hash(key &+ 2), r3 = Self.hash(key &+ 3), r4 = Self.hash(key &+ 4), r5 = Self.hash(key &+ 5), turn: Float = 2 * .pi
            let push = Self.kick * (0.35 + 0.65 * r3), k = Self.drag, wind = (0.6 + 0.8 * r4) / k
            let (endX, endY) = (windX * wind, windY * wind)
            let settle = (1 - exp(-k * age)) / k, sway = 9 * progress * progress
            dx = endX * age + (cos(r2 * turn) * push - 0.3 * self.side * Self.kick - endX) * settle + sin(age * 5.3 + r5 * turn) * sway
            dy = endY * age + (sin(r2 * turn) * push + 0.45 * Self.kick - endY) * settle + cos(age * 4.1 + r1 * turn) * sway
            (size, alpha, glow) = (1.5 - 1.25 * Self.smooth(0, 1, progress), 1 - Self.smooth(0.3, 1, progress), (1 - Self.smooth(0, 0.35, progress)) * 0.22)
        }
        let side = Float(block * scale), wide = max(1, Int((side * size).rounded()))
        let left = Int(((Float(column) + 0.5) * side + dx * Float(scale) - Float(wide) / 2).rounded())
        let top = Int((Float(height) - (Float(row) + 0.5) * side - dy * Float(scale) - Float(wide) / 2).rounded())
        let fromX = column * block * scale, fromY = height - (row + 1) * block * scale, whole = Int(alpha * 256), light = Int(glow * 255)
        for y in 0..<wide where top + y >= 0 && top + y < height {
            let sy = min(height - 1, max(0, fromY + y * block * scale / wide))
            for x in 0..<wide where left + x >= 0 && left + x < width {
                let from = (sy * width + min(width - 1, fromX + x * block * scale / wide)) * 4, to = ((top + y) * width + left + x) * 4
                let own = Int(source[from + 3]), rest = 255 - own * whole / 256
                for channel in 0..<3 {
                    let color = min(own, Int(source[from + channel]) + light * own / 255) * whole / 256
                    out[to + channel] = UInt8(min(255, color + Int(out[to + channel]) * rest / 255))
                }
                out[to + 3] = UInt8(min(255, own * whole / 256 + Int(out[to + 3]) * rest / 255))
            }
        }
    }
}

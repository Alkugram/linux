import AlkuTheme
import Foundation
import LoomLinux
import LoomUICore

/// FeatureBadgeArtwork.generateDisclosureActionBoostLevelBadgeImage: "Level 5" in white with a lock on a violet pill, 20
/// points high, beside what a chat's boosts have yet to open. Images are named "boostBadge:<text>".
public final class BoostBadge {
    public static let shared = BoostBadge()
    static let prefix = "boostBadge:"
    private var cache: [String: LoomCGImage] = [:]

    private static func line(_ text: String, _ scale: Double) -> LoomLinux.TextLine? {
        guard let layout = try? FontSystem.createTextLayout(text) else { return nil }
        try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float(12 * scale), 500, false, 0, 0, 0)
        return try? layout.createLine(0, layout.length)
    }

    /// The pill's width in points: 16 for the lock, the text, 4.
    static func width(_ text: String) -> Int { text.isEmpty ? 0 : 20 + Int(Double(line(text, 1)?.width ?? 0).rounded(.up)) }

    public func image(_ name: String, icons: IconStore, scale: Double) -> LoomCGImage? {
        let key = "\(name)@\(scale)"
        if let image = cache[key] { return image }
        let text = String(name.dropFirst(Self.prefix.count))
        let w = Int(Double(Self.width(text)) * scale), h = Int(20 * scale)
        guard w > 0, let pill = Canvas(width: w, height: h), let words = Canvas(width: w, height: h), let line = Self.line(text, scale) else { return nil }
        let white = LoomLinux.Color(r: 1, g: 1, b: 1, a: 1)
        pill.fillPath(SettingsImages.rounded(0, 0, Double(w), Double(h), 4 * scale), false, white)
        let y = (Double(h) + Double(line.ascent) - Double(line.descent)) / 2
        for run in 0..<4 { words.drawRun(line, run, Matrix(1, 0, 0, 1, 16 * scale, y), white) }
        let mask = pill.pixels(), letters = words.pixels(), lock = icons.pixels("icon.emojiLock", tint: "white")
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let from = (r: 0x90, g: 0x76, b: 0xff), to = (r: 0xb8, g: 0x6d, b: 0xea), side = 14 * scale
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 4, cover = Double(mask[i + 3]) / 255, t = (Double(x) + 0.5) / Double(w)
            var ink = Double(letters[i + 3]) / 255
            if let lock {
                // The lock's 16 points in 14.
                let u = Int((Double(x) + 0.5 - 2 * scale) / side * Double(lock.width)), v = Int((Double(y) + 0.5 - 3 * scale) / side * Double(lock.height))
                if Double(x) >= 2 * scale, u >= 0, v >= 0, u < lock.width, v < lock.height { ink = max(ink, Double(lock.pixels[(v * lock.width + u) * 4 + 3]) / 255) }
            }
            func channel(_ a: Int, _ b: Int) -> UInt8 {
                let base = Double(a) + Double(b - a) * t
                return UInt8(max(0, min(255, (base * (1 - ink) + 255 * ink) * cover)))
            }
            pixels[i] = channel(from.b, to.b)
            pixels[i + 1] = channel(from.g, to.g)
            pixels[i + 2] = channel(from.r, to.r)
            pixels[i + 3] = UInt8(255 * cover)
        } }
        let image = LoomCGImage.bgra(pixels, width: w, height: h)
        cache[key] = image
        return image
    }
}

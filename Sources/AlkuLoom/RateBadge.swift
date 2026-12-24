import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore

/// PlaybackRateImage.optionsRateImage (large): the 30-point gear outline (playspeed_30) in white with "1.5x" in
/// 11-point semibold letters drawn closer together.
public enum RateBadge {
    public static func image(_ rate: String, icons: IconStore, scale: Double, color: RGBA? = nil) -> LoomCGImage? {
        guard let icon = icons.pixels("icon.playspeed"), let canvas = Canvas(width: icon.width, height: icon.height),
              let layout = try? FontSystem.createTextLayout(rate) else { return nil }
        let kern = rate == "0.5x" ? -0.8 : rate.count >= 3 ? -0.5 : 0
        try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float(11 * scale), 600, false, 0, Float(kern * scale), 0)
        guard let line = try? layout.createLine(0, layout.length) else { return nil }
        let x = (Double(icon.width) - Double(line.width)) / 2
        let y = (Double(icon.height) + Double(line.ascent) - Double(line.descent)) / 2
        for run in 0..<4 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, x, y), LoomLinux.Color(r: 1, g: 1, b: 1, a: 1)) }
        // White over white: the larger coverage.
        var pixels = canvas.pixels()
        for i in pixels.indices { pixels[i] = max(pixels[i], icon.pixels[i]) }
        if let color {
            for i in stride(from: 0, to: pixels.count, by: 4) {
                let a = Double(pixels[i + 3]) * color.a
                pixels[i] = UInt8(color.b * a); pixels[i + 1] = UInt8(color.g * a); pixels[i + 2] = UInt8(color.r * a); pixels[i + 3] = UInt8(a)
            }
        }
        return LoomCGImage.bgra(pixels, width: icon.width, height: icon.height)
    }
}

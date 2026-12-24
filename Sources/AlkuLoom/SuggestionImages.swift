import AlkuTheme
import Foundation
import LoomLinux
import LoomUICore

/// The images chat.inputcontext.loom names itself (InputContextLoomImages): `inputContext:hash`, the "#" in an accent
/// circle beside a hashtag, and `inputContext:disablePrediction`, the grey cross that turns the first word's emoji off.
public final class SuggestionImages {
    private var palette: Palette
    private let scale: Double
    private var cache: [String: LoomCGImage] = [:]

    public init(palette: Palette, scale: Double) {
        self.palette = palette
        self.scale = scale
    }

    public func setPalette(_ palette: Palette) {
        self.palette = palette
        cache.removeAll()
    }

    public func image(_ name: String) -> LoomCGImage? {
        if let image = cache[name] { return image }
        let side = name == "inputContext:hash" ? 28.0 : 24, pixels = Int(side * scale)
        guard let canvas = Canvas(width: pixels, height: pixels) else { return nil }
        let path = PathBuilder()
        // Bars between two points, `width` thick, with their ends cut square.
        func bar(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ width: Double) {
            let length = ((x1 - x0) * (x1 - x0) + (y1 - y0) * (y1 - y0)).squareRoot()
            let dx = -(y1 - y0) / length * width / 2, dy = (x1 - x0) / length * width / 2
            path.moveTo((x0 + dx) * scale, (y0 + dy) * scale)
            path.lineTo((x1 + dx) * scale, (y1 + dy) * scale)
            path.lineTo((x1 - dx) * scale, (y1 - dy) * scale)
            path.lineTo((x0 - dx) * scale, (y0 - dy) * scale)
            path.close()
        }
        switch name {
        case "inputContext:hash":
            canvas.fillPath(SettingsImages.rounded(0, 0, side * scale, side * scale, side / 2 * scale), false, palette["accent"].canvas)
            bar(12.8, 9, 11.4, 19, 1.3)
            bar(16.6, 9, 15.2, 19, 1.3)
            bar(9.8, 12.2, 18.4, 12.2, 1.3)
            bar(9.6, 15.8, 18.2, 15.8, 1.3)
            canvas.fillPath(path, false, palette.underSelectedColor.canvas)
        case "inputContext:disablePrediction":
            bar(7.5, 7.5, 16.5, 16.5, 1.6)
            bar(16.5, 7.5, 7.5, 16.5, 1.6)
            canvas.fillPath(path, false, palette["grayIcon"].canvas)
        default: return nil
        }
        let image = LoomCGImage.bgra(canvas.pixels(), width: pixels, height: pixels)
        cache[name] = image
        return image
    }
}

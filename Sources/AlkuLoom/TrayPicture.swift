import Foundation
import LoomLinux

/// The tray icon: the app's icon with the unread count in a red pill at its lower right (the Mac's Dock tile has the same).
public enum TrayPicture {
    /// Not premultiplied ARGB, the order a StatusNotifierItem takes. nil without the app's icons.
    public static func draw(side: Int, unread: Int, folder: String? = AppIcons.searchPath) -> (width: Int, height: Int, argb: [UInt8])? {
        // The nearest icon that is not smaller.
        guard let folder, let source = [16, 24, 32, 48, 64, 128, 256].first(where: { $0 >= side }),
              let data = FileManager.default.contents(atPath: "\(folder)/hicolor/\(source)x\(source)/apps/org.alkugram.AlkuGram.png"),
              let icon = ImageCodec.decode([UInt8](data)),
              let bitmap = Bitmap(bgra: icon.bgra, width: icon.width, height: icon.height, stride: icon.width * 4), let canvas = Canvas(width: side, height: side) else { return nil }
        canvas.drawBitmap(bitmap, Matrix(Double(side) / Double(icon.width), 0, 0, Double(side) / Double(icon.height), 0, 0), alpha: 1, smooth: true)
        if unread > 0 { badge(on: canvas, side: Double(side), text: text(unread)) }
        return (side, side, argb(canvas.pixels()))
    }

    /// Two figures at most fit.
    static func text(_ unread: Int) -> String { unread > 99 ? "99+" : String(unread) }

    private static func badge(on canvas: Canvas, side: Double, text: String) {
        let size = side * (text.count > 2 ? 0.40 : 0.48)
        guard let layout = try? FontSystem.createTextLayout(text) else { return }
        try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float(size), 700, false, 0, 0, 0)
        guard let line = try? layout.createLine(0, layout.length) else { return }
        let height = (side * 0.56).rounded(), width = min(side, max(height, (Double(line.width) + side * 0.18).rounded()))
        let x = side - width, y = side - height
        let pill = PathBuilder()
        let r = height / 2, k = r * 0.4477
        pill.moveTo(x + r, y); pill.lineTo(x + width - r, y); pill.cubicTo(x + width - k, y, x + width, y + k, x + width, y + r)
        pill.cubicTo(x + width, y + height - k, x + width - k, y + height, x + width - r, y + height)
        pill.lineTo(x + r, y + height); pill.cubicTo(x + k, y + height, x, y + height - k, x, y + r)
        pill.cubicTo(x, y + k, x + k, y, x + r, y); pill.close()
        canvas.fillPath(pill, false, Color(r: 0.93, g: 0.19, b: 0.16, a: 1))
        // Figures have no descenders: centred by their own height.
        let base = y + (height + size * 0.727) / 2
        for run in 0..<4 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, x + (width - Double(line.width)) / 2, base), Color(r: 1, g: 1, b: 1, a: 1)) }
    }

    /// Premultiplied BGRA to straight ARGB.
    static func argb(_ pixels: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: pixels.count)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Int(pixels[i + 3])
            guard a > 0 else { continue }
            out[i] = UInt8(a)
            for (to, from) in [(1, 2), (2, 1), (3, 0)] { out[i + to] = UInt8(min(255, (Int(pixels[i + from]) * 255 + a / 2) / a)) }
        }
        return out
    }
}

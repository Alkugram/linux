import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI

/// The editors' images: `editImage:<tool>:<normal|hover>` and `canvas:<name>` of the Mac's documents, from its assets
/// (Icons/photoEditor.*, exported by scripts/export-mac-icons.py) and a few glyphs the Mac draws in code.
public enum PhotoEditorImages {
    /// Set by the theme; the icons' masks come from it.
    nonisolated(unsafe) public static var icons: IconStore?
    nonisolated(unsafe) private static var cache: [String: LoomCGImage] = [:]
    static let accent = Paint.Ink(0x3E88F7)

    static func mask(_ name: String) -> Bitmap? {
        icons?.pixels("photoEditor." + name).flatMap { Bitmap(bgra: $0.pixels, width: $0.width, height: $0.height, stride: $0.width * 4) }
    }

    public static func image(_ name: String) -> LoomCGImage? {
        if let image = cache[name] { return image }
        let image = make(name)
        if let image { if cache.count > 300 { cache.removeAll() }; cache[name] = image }
        return image
    }

    private static func icon(_ name: String, _ ink: Paint.Ink? = nil) -> LoomCGImage? {
        guard var p = icons?.pixels("photoEditor." + name) else { return nil }
        if let ink {
            // A white mask times the colour.
            let k = [ink.blue, ink.green, ink.red, 1].map { $0 * ink.alpha }
            for i in stride(from: 0, to: p.pixels.count, by: 4) { for c in 0..<4 { p.pixels[i + c] = UInt8((Double(p.pixels[i + c]) * k[c]).rounded()) } }
        }
        return .bgra(p.pixels, width: p.width, height: p.height)
    }

    private static func make(_ name: String) -> LoomCGImage? {
        let parts = name.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 1 else { return nil }
        if parts[0] == "editImage" { return icon(parts[1], Paint.Ink(0xFFFFFF, alpha: parts.last == "hover" ? 1 : 0.8)) }
        if parts[0] == "storyCreation" { return story(parts.dropFirst(2).joined(separator: ":")) }
        let ink = parts.last == "on" ? accent : Paint.Ink(0xFFFFFF)
        switch parts[1] {
        case "undo", "redo", "shapeFill", "shapeStroke", "entityFlip", "zoomOut", "fontArrow", "add", "link", "spectrum": return icon(parts[1])
        case "videoRotate", "videoFlip", "videoAspect", "videoTools", "videoTint": return icon("video." + parts[1].dropFirst(5).lowercased(), ink)
        case "toolShadow": return parts.count > 2 ? icon("shadow." + parts[2]) : nil
        case "toolBg": return parts.count > 2 ? icon("tool." + parts[2]) : nil
        case "toolTip": return parts.count > 2 ? icon("tip." + parts[2], parts[2] == "blur" ? nil : parts.last.flatMap { Paint.Ink(hex: $0) }) : nil
        case "textStyle": return parts.count > 2 ? icon("text." + parts[2]) : nil
        case "videoEditor":
            guard parts.count > 2 else { return nil }
            switch parts[2] {
            case "crop", "paint", "tools": return icon("video." + parts[2], ink)
            case "sound": return icon("video.sound")
            case "gif": return icon("video.gif", accent)
            case "quality": return parts.count > 3 ? badge(parts[3], ink) : nil
            default: return nil
            }
        case "close": return glyph(16) { line in line([(2.5, 2.5), (13.5, 13.5)]); line([(13.5, 2.5), (2.5, 13.5)]) }
        case "check": return glyph(18) { line in line([(3, 9.5), (7.2, 13.7), (15, 5)]) }
        case "vector":
            return glyph(24) { line in
                line([(4, 20), (20, 4)])
                if parts.last != "line" { line([(12.5, 4), (20, 4), (20, 11.5)]) }
                if parts.last == "twoSidedArrow" { line([(11.5, 20), (4, 20), (4, 12.5)]) }
            }
        case "textAlign":
            return glyph(24) { line in
                for (i, width) in [16.0, 10, 16, 10].enumerated() {
                    let x = parts.last == "left" ? 4 : parts.last == "right" ? 20 - width : 12 - width / 2, y = 5.5 + Double(i) * 4.4
                    line([(x, y), (x + width, y)])
                }
            }
        case "fontLabel":
            guard let index = parts.last.flatMap({ Int($0) }), PaintText.fonts.indices.contains(index) else { return nil }
            let font = PaintText.fonts[index]
            return words(font.title, size: 15, family: font.families.first(where: FontSystem.hasFamily) ?? PaintText.family, weight: font.weight, italic: font.italic, Paint.Ink(0xFFFFFF))
        default: return nil
        }
    }

    /// `storyCreation:icon:<name>` (StoryCreationImageSource); `duration:<hours>` is a number in a ring.
    private static func story(_ name: String) -> LoomCGImage? {
        if name == "mute:on" { return icons?.image("icon.story.muted") }
        switch name {
        case "audio:on":
            guard let p = icons?.pixels("storyCreation.audio") else { return nil }
            return .bgra(StickerPixels.repaint(p.pixels, RGBA(accent.red, accent.green, accent.blue)), width: p.width, height: p.height)
        case "link": return icons?.image("photoEditor.link")
        case "emoji":
            return glyph(20) { line in
                line(arc(10, 10, 7.6, 0, 360)); line(arc(10, 10.4, 4, 25, 155))
                line([(7.4, 7.6), (7.4, 8.2)]); line([(12.6, 7.6), (12.6, 8.2)])
            }
        case "cover", "cover:on":
            return glyph(20, name == "cover" ? 0xFFFFFF : accent.rgb) { line in
                line([(2.6, 4), (17.4, 4), (17.4, 16), (2.6, 16), (2.6, 4)]); line([(2.8, 13.6), (7.2, 9), (10.6, 12.4), (12.8, 10.4), (17.2, 14)]); line(arc(13, 7.4, 0.8, 0, 360))
            }
        default: break
        }
        guard name.hasPrefix("duration:") else { return icons?.image("storyCreation." + name) }
        let hours = String(name.dropFirst(9)), side = Int(20 * scale), one = hours.count == 1
        guard let ring = icons?.pixels("storyCreation.timeout"), let map = Bitmap(bgra: ring.pixels, width: ring.width, height: ring.height, stride: ring.width * 4),
              let canvas = Canvas(width: side, height: side), let layout = try? FontSystem.createTextLayout(hours),
              (try? layout.addSpan(0, layout.length, PaintText.family, Float((one ? 12 : 10) * scale), 600, false, 0, 0, 0)) != nil,
              let line = (try? layout.createLine(0, layout.length)) ?? nil, let runs = try? line.runs() else { return nil }
        canvas.drawBitmap(map, Matrix(Double(side) / Double(ring.width), 0, 0, Double(side) / Double(ring.height), 0, 0), alpha: 1, smooth: true)
        let x = (Double(side) - Double(line.width)) / 2 + 0.5 * scale, y = (Double(side) + Double(line.ascent - line.descent)) / 2
        for run in 0..<runs.count / 5 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, x, y), Paint.Ink(0xFFFFFF).color()) }
        return .bgra(canvas.pixels(), width: side, height: side)
    }

    private static var scale: Double { max(1, icons?.scale ?? 2) }

    /// Clockwise on screen, in degrees.
    private static func arc(_ x: Double, _ y: Double, _ r: Double, _ from: Double, _ to: Double) -> [(Double, Double)] {
        stride(from: from, through: to, by: 10).map { (x + cos($0 * .pi / 180) * r, y + sin($0 * .pi / 180) * r) }
    }

    private static func glyph(_ side: Double, _ ink: UInt32 = 0xFFFFFF, _ draw: (([(Double, Double)]) -> Void) -> Void) -> LoomCGImage? {
        let px = Int(side * scale)
        guard let canvas = Canvas(width: px, height: px) else { return nil }
        draw { points in
            let path = PathBuilder()
            for (i, p) in points.enumerated() { if i == 0 { path.moveTo(p.0, p.1) } else { path.lineTo(p.0, p.1) } }
            canvas.strokePath(path, Paint.Ink(ink).color(), PaintRenderer.style(side == 20 ? 1.5 : 2.1), Matrix(scale, 0, 0, scale, 0, 0))
        }
        return .bgra(canvas.pixels(), width: px, height: px)
    }

    static func words(_ text: String, size: Double, family: String, weight: Int32, italic: Bool = false, _ ink: Paint.Ink) -> LoomCGImage? {
        guard let layout = try? FontSystem.createTextLayout(text), (try? layout.addSpan(0, layout.length, family, Float(size * scale), weight, italic, 0, 0, 0)) != nil,
              let line = (try? layout.createLine(0, layout.length)) ?? nil, let runs = try? line.runs(),
              let canvas = Canvas(width: max(1, Int(ceil(line.width)) + 2), height: max(1, Int(ceil(line.ascent + line.descent)))) else { return nil }
        for run in 0..<runs.count / 5 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, 1, Double(line.ascent)), ink.color()) }
        return .bgra(canvas.pixels(), width: canvas.width, height: canvas.height)
    }

    /// "HD", "720": the quality button's label in a rounded frame.
    private static func badge(_ text: String, _ ink: Paint.Ink) -> LoomCGImage? {
        let w = 30.0, h = 30.0
        guard let canvas = Canvas(width: Int(w * scale), height: Int(h * scale)), let layout = try? FontSystem.createTextLayout(text),
              (try? layout.addSpan(0, layout.length, PaintText.family, Float(text.count > 3 ? 7.5 : 9), 700, false, 0, 0, 0)) != nil,
              let line = (try? layout.createLine(0, layout.length)) ?? nil, let runs = try? line.runs() else { return nil }
        let m = Matrix(scale, 0, 0, scale, 0, 0), frame = PathBuilder(), q = 4.0, r = CGRect(x: 4, y: 8, width: 22, height: 14)
        frame.moveTo(r.minX + q, r.minY)
        frame.lineTo(r.maxX - q, r.minY); frame.quadTo(r.maxX, r.minY, r.maxX, r.minY + q)
        frame.lineTo(r.maxX, r.maxY - q); frame.quadTo(r.maxX, r.maxY, r.maxX - q, r.maxY)
        frame.lineTo(r.minX + q, r.maxY); frame.quadTo(r.minX, r.maxY, r.minX, r.maxY - q)
        frame.lineTo(r.minX, r.minY + q); frame.quadTo(r.minX, r.minY, r.minX + q, r.minY)
        frame.close()
        canvas.strokePath(frame, ink.color(), PaintRenderer.style(1.6), m)
        for run in 0..<runs.count / 5 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, (w - Double(line.width)) / 2, 18.2).then(m), ink.color()) }
        return .bgra(canvas.pixels(), width: canvas.width, height: canvas.height)
    }
}

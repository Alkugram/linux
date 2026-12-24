import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform

/// The marks of the chat list the Mac draws in code.
public enum ChatListMarks {
    /// The mark's width.
    static let liveWidth = Double(ChatPaneLibrary.width("LIVE", .systemFont(ofSize: 9.5, weight: .bold))) + 10

    /// generateLiveStreamBadge: "LIVE" on a pill, in a ring of the row's own colour.
    public static func live(_ palette: Palette, scale: Double, selected: Bool) -> LoomCGImage? {
        guard let layout = try? FontSystem.createTextLayout("LIVE") else { return nil }
        try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float(9.5 * scale), 700, false, 0, 0, 0)
        guard let line = try? layout.createLine(0, layout.length) else { return nil }
        let gray = palette.isMonochrome
        let w = liveWidth, h = ChatListLibrary.liveHeight
        guard let canvas = Canvas(width: Int(w * scale), height: Int(h * scale)) else { return nil }
        func pill(_ inset: Double, _ color: RGBA) {
            let i = inset * scale, height = h * scale - 2 * i
            canvas.fillPath(SettingsImages.rounded(i, i, w * scale - 2 * i, height, height / 2), false, color.canvas)
        }
        pill(0, palette[selected ? "accentSelect" : "background"])
        pill(2, gray ? palette["accent"] : RGBA(hex: 0xff2d55))
        let ink = gray ? palette.underSelectedColor : RGBA(1, 1, 1)
        for run in 0..<4 {
            canvas.drawRun(line, run, Matrix(1, 0, 0, 1, (w * scale - Double(line.width)) / 2, (h * scale + Double(line.ascent) - Double(line.descent)) / 2), ink.canvas)
        }
        return LoomCGImage.bgra(canvas.pixels(), width: Int(w * scale), height: Int(h * scale))
    }
}

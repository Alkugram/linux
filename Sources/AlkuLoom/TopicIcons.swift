import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUI
import LoomUICore

/// Forum topics' icons: a custom emoji, the first letter in a coloured bubble (ForumUI.makeIconFile, generateTopicIcon),
/// or General's #. A spec names one: "emoji:<id>", "general", "letter:<colour>:<title>".
public final class TopicIcons {
    let emoji: CustomEmoji
    /// One of the Mac's icons by name.
    public var icon: (String) -> LoomCGImage? = { _ in nil }
    let scale: Double
    private var made: [String: LoomCGImage] = [:]

    public init(emoji: CustomEmoji, scale: Double) {
        self.emoji = emoji
        self.scale = scale
    }

    public static func spec(_ topic: TopicSummary) -> String {
        if topic.isGeneral { return "general" }
        return topic.emoji != 0 ? "emoji:\(topic.emoji)" : "letter:\(topic.color):\(topic.name.prefix(1))"
    }

    /// The layer of a `Media` slot: "chatlist-topic:<0|1><spec>" (1: on the selected row) and "forumTopic:icon:<spec>".
    public func hostedLayer(_ element: Element) -> LoomHostedLayer? {
        let name = element.style.image
        if name.hasPrefix("chatlist-topic:") {
            let rest = name.dropFirst("chatlist-topic:".count)
            return layer(String(rest.dropFirst()), active: rest.first == "1")
        }
        guard name.hasPrefix("forumTopic:icon:") else { return nil }
        return layer(String(name.dropFirst("forumTopic:icon:".count)), active: false)
    }

    /// The Stars and TON marks of the suggested post's terms, still.
    public func currencyLayer(_ element: Element) -> LoomHostedLayer? {
        switch element.style.image {
        case "lottie:star_currency_new:once": return Picture(emoji.glyph("⭐", width: 40, height: 40))
        case "lottie:ton_logo:once": return Picture(emoji.glyph("💎", width: 40, height: 40))
        default: return nil
        }
    }

    func layer(_ spec: String, active: Bool) -> LoomHostedLayer {
        if spec.hasPrefix("emoji:") { return emoji.pictureLayer(String(spec.dropFirst(6))) }
        return Picture(spec == "general" ? icon(active ? "icon.topicGeneralActive" : "icon.topicGeneral") : letter(spec))
    }

    /// A still icon by its spec, for a line of text.
    public func image(_ spec: String) -> LoomCGImage? { spec == "general" ? icon("icon.topicGeneral") : spec.hasPrefix("letter:") ? letter(spec) : nil }

    final class Picture: LoomHostedLayer {
        let layer = LoomCALayer()
        init(_ image: LoomCGImage?) {
            layer.contentsGravity = .resizeAspect
            layer.contents = image
        }
        func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {}
    }

    /// ForumUI.topicColors: each colour's bubble and outline, top and bottom.
    public static let colors: [(bubble: (Int, Int), outline: (Int, Int))] = [
        ((0x6FB9F0, 0x0261E4), (0x026CB5, 0x064BB7)), ((0xFFD67E, 0xFC8601), (0xDA9400, 0xFA5F00)), ((0xCB86DB, 0x9338AF), (0x812E98, 0x6F2B87)),
        ((0x8EEE98, 0x02B504), (0x02A01B, 0x009716)), ((0xFF93B2, 0xE23264), (0xFC447A, 0xC80C46)), ((0xFB6F5F, 0xD72615), (0xDC1908, 0xB61506)),
    ]

    static let bubble = Wallpaper.parsePath("M24.1835,4.71703 C21.7304,2.42169 18.2984,0.995605 14.5,0.995605 C7.04416,0.995605 1.0,6.49029 1.0,13.2683 C1.0,17.1341 2.80572,20.3028 5.87839,22.5523 C6.27132,22.84 6.63324,24.4385 5.75738,25.7811 C5.39922,26.3301 5.00492,26.7573 4.70138,27.0861 C4.26262,27.5614 4.01347,27.8313 4.33716,27.967 C4.67478,28.1086 6.66968,28.1787 8.10952,27.3712 C9.23649,26.7392 9.91903,26.1087 10.3787,25.6842 C10.7588,25.3331 10.9864,25.1228 11.187,25.1688 C11.9059,25.3337 12.6478,25.4461 13.4075,25.5015 C13.4178,25.5022 13.4282,25.503 13.4386,25.5037 C13.7888,25.5284 14.1428,25.5411 14.5,25.5411 C21.9558,25.5411 28.0,20.0464 28.0,13.2683 C28.0,9.94336 26.5455,6.92722 24.1835,4.71703 Z")

    private func letter(_ spec: String) -> LoomCGImage? {
        if let image = made[spec] { return image }
        let parts = spec.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        let color = parts.count > 1 ? Int(parts[1]) ?? 0 : 0, title = parts.count > 2 ? parts[2] : ""
        let palette = Self.colors.first { $0.bubble.0 == color || $0.bubble.1 == color } ?? Self.colors[0]
        let side = Int((30 * scale).rounded()), k = Double(side) / 32
        guard let canvas = Canvas(width: side, height: side) else { return nil }
        // 28 points of bubble in a 32-point box.
        func at(_ x: Double, _ y: Double) -> (Double, Double) { ((x + 1) * k, (y + 1) * k) }
        let path = PathBuilder()
        for op in Self.bubble {
            switch op {
            case let .move(x, y): let p = at(x, y); path.moveTo(p.0, p.1)
            case let .line(x, y): let p = at(x, y); path.lineTo(p.0, p.1)
            case let .cubic(a, b, c, d, x, y): let p = at(a, b), q = at(c, d), r = at(x, y); path.cubicTo(p.0, p.1, q.0, q.1, r.0, r.1)
            case .close: path.close()
            }
        }
        func fill(_ colors: (Int, Int)) {
            for (offset, rgb) in [(0.0, colors.0), (1.0, colors.1)] {
                canvas.addStop(offset, LoomLinux.Color(r: Double(rgb >> 16 & 255) / 255, g: Double(rgb >> 8 & 255) / 255, b: Double(rgb & 255) / 255, a: 1))
            }
            canvas.fillLinearGradient(0, 0, 0, Double(side))
        }
        canvas.pushClip(path, false)
        fill(palette.bubble)
        canvas.popClip()
        canvas.pushStrokeClip(path, Canvas.StrokeStyle(width: k, cap: .round, join: .round, miter: 0, dashes: [], phase: 0), Matrix(1, 0, 0, 1, 0, 0))
        fill(palette.outline)
        canvas.popClip()
        let text = title.isEmpty ? "A" : title.prefix(1).uppercased()
        if let layout = try? FontSystem.createTextLayout(text) {
            try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float((15 * k).rounded()), 600, false, 0, 0, 0)
            if let line = try? layout.createLine(0, layout.length) {
                let x = (Double(side) - Double(line.width)) / 2
                let middle = at(0, 13.3).1
                for run in 0..<4 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, x, middle + Double(line.ascent) * 0.37), LoomLinux.Color(r: 1, g: 1, b: 1, a: 1)) }
            }
        }
        let image = LoomCGImage.bgra(canvas.pixels(), width: side, height: side)
        made[spec] = image
        return image
    }
}

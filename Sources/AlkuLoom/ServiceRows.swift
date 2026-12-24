import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUICore

/// What happened in the chat, in words (ChatLoomHistoryServiceItem): centred lines, each on a plate of its own width that
/// joins its neighbours'. The dates stand on plain pills (`pill`).
extension ChatHistoryLibrary {
    func serviceRow(_ message: HistoryMessage, key: Int) -> (CGFloat, Value) {
        let bubbled = message.listed != true
        let pieces = serviceWords(message).map {
            TextPiece($0.text, $0.bold || $0.link != nil ? serviceFont : bodyFont, serviceText, link: $0.link == "call" ? "videochat:\(message.chatId)" : $0.link)
        }
        // textInset: 13 + 84 around it, and without bubbles 13 + 44 + 46 + 20.
        let column = bubbled ? width : min(800, width)
        let room = (bubbled ? min(450, width - 97) : column - 123) - topicRoom
        let text = texts.shape("s\(message.chatId):\(message.id)", pieces, maxWidth: max(1, room), centered: true)
        let side: CGFloat = bubbled ? 10 : 0
        let x = ((column - text.size.width) / 2 - side).rounded() + topicRoom / 2, top: CGFloat = 6
        let at = CGPoint(x: x + side, y: top + (bubbled ? 2 : 0))
        var layers: [Value] = [], height = text.size.height + 12
        if bubbled {
            let line = text.geometry?.lineHeight ?? text.size.height
            let widths = Self.plateWidths(text.geometry?.lines.map { ceil($0.line.trimmedWidth) } ?? [text.size.width])
            let plate = CGRect(x: x, y: top, width: text.size.width + side * 2, height: line * CGFloat(widths.count) + 5)
            height = plate.maxY + 3
            if widths.count == 1 {
                layers.append(.record(["t": .string("fill"), "k": .string("fill"), "x": .num(plate.minX), "y": .num(top), "w": .num(plate.width), "h": .num(plate.height),
                                       "c": .string(serviceFill.hex), "r": .num(plate.height / 2)]))
            } else {
                let shape = ([line] + widths.map { $0 + side * 2 }).map { "\(Double($0))" }.joined(separator: ",")
                layers.append(.record(["t": .string("img"), "k": .string("fill"), "s": .string("media:look:plates:\(shape):\(serviceFill.hex)"),
                                       "x": .num(plate.minX), "y": .num(top), "w": .num(plate.width), "h": .num(plate.height)]))
            }
        }
        layers.append(.record(["t": .string("text"), "k": .string("text"), "s": text.spans, "x": .num(at.x), "y": .num(at.y)]))
        for link in text.links { pendingHits.append(HistoryHit(rect: link.rect.offsetBy(dx: at.x, dy: at.y), target: link.target)) }
        return (height, .record(["svc": .bool(true), "kind": .string("service"), "layers": .list(layers)]))
    }

    /// The lines' plates: those that differ by less than 40 from a wider neighbour are as wide as it.
    static func plateWidths(_ lines: [CGFloat]) -> [CGFloat] {
        var widths = lines
        for index in widths.indices.sorted(by: { widths[$0] > widths[$1] }) {
            for next in [index - 1, index + 1] where widths.indices.contains(next) && abs(widths[next] - widths[index]) < 40 {
                widths[next] = max(widths[next], widths[index])
            }
        }
        return widths
    }

    /// Joined centred plates (generateTextBlockImage): `shape` is the lines' height and each plate's width. The last is 5 taller;
    /// corners outside are of 10 points, those between two plates of 5.
    static func platesImage(_ shape: [Double], color: RGBA, scale: Int) -> LoomCGImage? {
        guard shape.count > 1, let line = shape.first, let widest = shape.dropFirst().max() else { return nil }
        let widths = Array(shape.dropFirst()), n = widths.count
        let w = Int((widest * Double(scale)).rounded(.up)), h = Int(((line * Double(n) + 5) * Double(scale)).rounded(.up))
        // Where a plate starts: a wider plate reaches 5 over the narrower one under it, whose first line starts later.
        func from(_ i: Int) -> Double { i == 0 ? 0 : Double(i) * line + (widths[i] < widths[i - 1] ? 5 : 0) }
        func to(_ i: Int) -> Double { i == n - 1 ? Double(n) * line + 5 : from(i + 1) }
        func covers(_ px: Double, _ y: Double) -> Bool {
            let x = abs(px - widest / 2) // from the middle: both sides are alike
            guard let i = widths.indices.first(where: { y < to($0) }) else { return false }
            let half = widths[i] / 2, top = y - from(i), bottom = to(i) - y
            let above = i > 0 ? widths[i - 1] : 0, below = i < n - 1 ? widths[i + 1] : 0
            if x <= half {
                func cut(_ d: Double, _ joined: Bool) -> Bool { !joined && x > half - 10 && d < 10 && hypot(x - (half - 10), 10 - d) > 10 }
                return !cut(top, above >= widths[i]) && !cut(bottom, below >= widths[i])
            }
            func fills(_ d: Double, _ wider: Bool) -> Bool { wider && x < half + 5 && d < 5 && hypot(half + 5 - x, 5 - d) > 5 }
            return fills(top, above > widths[i]) || fills(bottom, below > widths[i])
        }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                var hits = 0.0
                for sy in 0..<4 { for sx in 0..<4 where covers((Double(x) + (Double(sx) + 0.5) / 4) / Double(scale), (Double(y) + (Double(sy) + 0.5) / 4) / Double(scale)) { hits += 1 } }
                guard hits > 0 else { continue }
                let a = color.a * hits / 16, i = (y * w + x) * 4
                for (k, c) in [color.b, color.g, color.r, 1].enumerated() { pixels[i + k] = UInt8((c * a * 255).rounded()) }
            }
        }
        return LoomCGImage.bgra(pixels, width: w, height: h)
    }
}

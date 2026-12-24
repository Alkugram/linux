import Foundation

/// Drawings on a picture, in the original picture's pixels whatever way it is turned (the Mac's EditImageDrawTouch and
/// EditImageCanvasEntity).
public struct Paint: Equatable, Codable {
    public var strokes: [Stroke] = []
    public var entities: [Entity] = []
    public init() {}
    public var isEmpty: Bool { strokes.isEmpty && entities.isEmpty }

    public enum Tool: String, CaseIterable, Codable { case pen, arrow, marker, neon, blur, eraser }

    public struct Ink: Equatable, Codable {
        public var rgb: UInt32
        public var alpha: Double = 1
        public init(_ rgb: UInt32, alpha: Double = 1) { self.rgb = rgb; self.alpha = alpha }
        /// "#RRGGBB" or "#RRGGBBAA".
        public init?(hex: String) {
            let digits = hex.hasPrefix("#") ? hex.dropFirst() : hex[...]
            guard digits.count == 6 || digits.count == 8, let value = UInt64(digits, radix: 16) else { return nil }
            self = digits.count == 6 ? Ink(UInt32(value)) : Ink(UInt32(value >> 8), alpha: Double(value & 255) / 255)
        }
        public var hex: String { "#" + String(format: "%06X", rgb) }
        var red: Double { Double(rgb >> 16 & 255) / 255 }
        var green: Double { Double(rgb >> 8 & 255) / 255 }
        var blue: Double { Double(rgb & 255) / 255 }
        /// HSL lightness.
        var lightness: Double { (max(red, green, blue) + min(red, green, blue)) / 2 }
        func times(_ k: Double) -> Ink {
            func part(_ v: Double) -> UInt32 { UInt32((v * k * 255).rounded()) }
            return Ink(part(red) << 16 | part(green) << 8 | part(blue), alpha: alpha)
        }
    }

    public struct Stroke: Equatable, Codable {
        public var tool: Tool
        public var points: [CGPoint]
        public var width: Double
        public var ink: Ink
        /// The longer side of what was on screen: the scale of an arrow's head and of the neon glow.
        public var unit: Double
        /// The pointer was held still: the tool covers the whole picture.
        public var fills = false
    }

    public struct Entity: Equatable, Identifiable, Codable {
        public enum Align: String, CaseIterable, Codable { case left, center, right }
        public enum TextStyle: String, CaseIterable, Codable { case regular, filled, semi }
        public struct Text: Equatable, Codable {
            public var string = ""
            public var style = TextStyle.filled
            public var align = Align.center
            public var font = 0
            /// 0 to 1, of 2.5% to 25% of `unit`.
            public var size = 0.08
        }
        public enum ShapeKind: String, CaseIterable, Codable { case rectangle, ellipse, bubble, star, arrow }
        public struct Shape: Equatable, Codable {
            public var kind: ShapeKind
            public var size: CGSize
            public var filled = false
            /// A bubble's tip: x 0 to 1 along the lower edge, y below it.
            public var tail = CGPoint.zero
        }
        public enum LineKind: String, CaseIterable, Codable { case oneSidedArrow, twoSidedArrow, line }
        public struct Line: Equatable, Codable {
            public var start: CGPoint, mid: CGPoint, end: CGPoint
            public var kind = LineKind.oneSidedArrow
        }
        public enum Content: Equatable, Codable { case text(Text), shape(Shape), line(Line) }

        public var id: Int
        public var content: Content
        /// Where its middle is; a line has places of its own.
        public var center = CGPoint.zero
        public var scale = 1.0
        public var rotation = 0.0
        public var mirrored = false
        public var ink: Ink
        /// 0 to 1, of 1% to 5% of `unit`.
        public var line = 0.15
        public var unit: Double

        var lineWidth: Double { let least = max(10, unit * 0.01); return least + (max(least, unit * 0.05) - least) * line }
        var text: Text? { if case let .text(text) = content { return text } else { return nil } }

        /// From its own space (middle at 0) to the picture.
        var transform: Matrix4 { Matrix4(center: center, scale: scale, rotation: rotation, mirrored: mirrored) }

        mutating func move(_ dx: Double, _ dy: Double) {
            if case var .line(line) = content {
                for key in [\Line.start, \Line.mid, \Line.end] { line[keyPath: key].x += dx; line[keyPath: key].y += dy }
                content = .line(line)
            } else {
                center.x += dx
                center.y += dy
            }
        }

        /// What the size slider changes: a text's size, everything else's line.
        var sizeValue: Double {
            get { text?.size ?? line }
            set {
                if case var .text(text) = content { text.size = newValue; content = .text(text) } else { line = newValue }
            }
        }
    }

    static func fontSize(_ value: Double, unit: Double) -> Double { unit * (0.025 + 0.225 * value) }

    /// A stroke's width for a slider's value, in the picture's pixels.
    static func width(_ tool: Tool, _ value: Double, unit: Double) -> Double {
        let least = tool == .marker ? max(10, unit * 0.01) : max(1, unit * 0.002)
        let most = tool == .marker ? max(20, unit * 0.09) : max(10, unit * 0.07)
        return least + (most - least) * value
    }

    /// The lines of an arrow's head at the end of a drawn stroke; nil when it is too short for one.
    static func arrowHead(_ points: [CGPoint], width: Double, unit: Double) -> [CGPoint]? {
        guard points.count > 1, let tip = points.last else { return nil }
        let length = max(max(10, unit * 0.02), width * 3)
        // The direction the stroke comes from, half a head back.
        guard let from = dense(points).suffix(200).last(where: { hypot($0.x - tip.x, $0.y - tip.y) >= length / 2 }) else { return nil }
        let angle = atan2(tip.y - from.y, tip.x - from.x)
        return [0.45, -0.45].map { CGPoint(x: tip.x - cos(angle + $0) * length, y: tip.y - sin(angle + $0) * length) }
    }

    private static func dense(_ points: [CGPoint]) -> [CGPoint] {
        var out = Array(points.prefix(1))
        for (a, b) in zip(points, points.dropFirst()) {
            let steps = max(1, min(64, Int(hypot(b.x - a.x, b.y - a.y) / 4)))
            for i in 1...steps { let t = Double(i) / Double(steps); out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) }
        }
        return out
    }
}

import Foundation
import LoomUICore

/// Telegram for macOS's bubble masks (`TelegramTheme/ChatMessageBubbleImages.swift`): a 32-point rounded square with
/// a 6-point tail, drawn black on clear and nine-sliced over the bubble. The Mac draws them with Core Graphics; here
/// the same form is rasterised with 4×4 supersampling.
public enum BubbleNeighbors: String, CaseIterable {
    case none, both, bottom, top, side

    /// `ChatHistoryMetrics.bubbleNeighbors` (with `side` false: AlkuGram shows bubbles, not a list).
    public static func make(mergedAbove: Bool, mergedBelow: Bool) -> BubbleNeighbors {
        if mergedAbove && mergedBelow { return .both }
        if mergedBelow { return .top }
        if mergedAbove { return .bottom }
        return .none
    }

    public var mergedAbove: Bool { self == .both || self == .bottom }
}

public enum BubbleMask {
    static let mainRadius: Double = 16
    static let auxiliaryRadius: Double = 8
    static let tailWidth: Double = 6
    static let diameter: Double = 32

    /// The radii and tail for an outgoing bubble (`messageBubbleArguments`), before mirroring for incoming ones.
    static func corners(_ neighbors: BubbleNeighbors) -> (tl: Double, tr: Double, bl: Double, br: Double, tail: Bool) {
        let a = mainRadius, b = auxiliaryRadius
        switch neighbors {
        case .none: return (a, a, a, a, true)
        case .both: return (a, b, a, b, false)
        case .bottom: return (a, b, a, a, true)
        case .side: return (a, a, b, b, false)
        case .top: return (a, a, a, b, false)
        }
    }

    /// The slice insets in points, `slice top left bottom right` as Loom's `mask(image:slice:)` takes them.
    public static func slice(incoming: Bool) -> String {
        let width = diameter + tailWidth
        let stretch = Int(diameter / 2)
        let left = incoming ? Int(width) - stretch - 1 : stretch
        let right = Int(width) - left - 1
        let top = stretch
        let bottom = Int(diameter) - top - 1
        return "slice \(top) \(left) \(bottom) \(right)"
    }

    /// The mask image's name: `bubble:mask:<i|o>:<neighbors>`.
    public static func name(incoming: Bool, neighbors: BubbleNeighbors) -> String { "bubble:mask:\(incoming ? "i" : "o"):\(neighbors.rawValue)" }

    /// Premultiplied BGRA pixels of the mask at `scale`, with its size in pixels.
    public static func pixels(incoming: Bool, neighbors: BubbleNeighbors, scale: Int) -> ([UInt8], Int, Int) {
        let width = Int(diameter + tailWidth) * scale
        let height = Int(diameter) * scale
        let c = corners(neighbors)
        let tail = c.tail ? tailPolygon() : []
        let samples = 4
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for py in 0..<height {
            for px in 0..<width {
                var hits = 0
                for sy in 0..<samples {
                    for sx in 0..<samples {
                        var x = (Double(px) + (Double(sx) + 0.5) / Double(samples)) / Double(scale)
                        let y = (Double(py) + (Double(sy) + 0.5) / Double(samples)) / Double(scale)
                        if incoming { x = diameter + tailWidth - x }
                        if inside(x, y, c, tail) { hits += 1 }
                    }
                }
                let alpha = UInt8((Double(hits) / Double(samples * samples) * 255).rounded())
                pixels[(py * width + px) * 4 + 3] = alpha // black: colour channels stay 0 premultiplied
            }
        }
        return (pixels, width, height)
    }

    private static func inside(_ x: Double, _ y: Double, _ c: (tl: Double, tr: Double, bl: Double, br: Double, tail: Bool), _ tail: [(Double, Double)]) -> Bool {
        let d = diameter
        var body = false
        if x >= 0, x <= d, y >= 0, y <= d {
            body = true
            func outside(_ cx: Double, _ cy: Double, _ r: Double) -> Bool { (x - cx) * (x - cx) + (y - cy) * (y - cy) > r * r }
            if x < c.tl, y < c.tl, outside(c.tl, c.tl, c.tl) { body = false }
            if x > d - c.tr, y < c.tr, outside(d - c.tr, c.tr, c.tr) { body = false }
            if x < c.bl, y > d - c.bl, outside(c.bl, d - c.bl, c.bl) { body = false }
            if x > d - c.br, y > d - c.br, outside(d - c.br, d - c.br, c.br) { body = false }
        }
        guard c.tail else { return body }
        // The tail: the quad-curved blob under the bottom-right corner and the square filling the corner, less the
        // ellipse that carves its top edge.
        let bottomEllipse = (x: d - 9, y: d - 17, w: 27.0, h: 17.0)
        let topEllipse = (x: d, y: d - 19, w: 23.0, h: 21.0)
        var tailHit = pointInPolygon(x, y, tail)
        let square = (x: d / 2, y: floor(d / 2), w: d / 2, h: ceil(bottomEllipse.y + bottomEllipse.h / 2) - floor(d / 2))
        if x >= square.x, x <= square.x + square.w, y >= square.y, y <= square.y + square.h { tailHit = true }
        let ex = (x - (topEllipse.x + topEllipse.w / 2)) / (topEllipse.w / 2)
        let ey = (y - (topEllipse.y + topEllipse.h / 2)) / (topEllipse.h / 2)
        let carved = ex * ex + ey * ey <= 1
        if carved { return false }
        return body || tailHit
    }

    /// The tail blob: from the bottom ellipse's left middle, a quad curve to its bottom middle and another to its right
    /// middle, closed back with a straight line.
    private static func tailPolygon() -> [(Double, Double)] {
        let d = diameter
        let e = (x: d - 9, y: d - 17, w: 27.0, h: 17.0)
        let start = (e.x, e.y + e.h / 2), mid = (e.x + e.w / 2, e.y + e.h), end = (e.x + e.w, e.y + e.h / 2)
        let c1 = (e.x, e.y + e.h), c2 = (e.x + e.w, e.y + e.h)
        func quad(_ p0: (Double, Double), _ c: (Double, Double), _ p1: (Double, Double)) -> [(Double, Double)] {
            (1...24).map { i in
                let t = Double(i) / 24, u = 1 - t
                return (u * u * p0.0 + 2 * u * t * c.0 + t * t * p1.0, u * u * p0.1 + 2 * u * t * c.1 + t * t * p1.1)
            }
        }
        return [start] + quad(start, c1, mid) + quad(mid, c2, end)
    }

    private static func pointInPolygon(_ x: Double, _ y: Double, _ polygon: [(Double, Double)]) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in 0..<polygon.count {
            let (xi, yi) = polygon[i], (xj, yj) = polygon[j]
            if (yi > y) != (yj > y), x < (xj - xi) * (y - yi) / (yj - yi) + xi { inside.toggle() }
            j = i
        }
        return inside
    }
}

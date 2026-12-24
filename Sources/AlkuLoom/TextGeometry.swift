import Foundation
import LoomUICore

/// Where the characters of a host text are: what selecting text needs of HostTexts.shape's lines. Offsets are UTF-16
/// units of `text`, points are in the text's own coordinates (its top left corner is 0, 0).
public final class TextGeometry {
    struct Line {
        var line: LoomTextLine
        /// The baseline's start.
        var origin: CGPoint
        /// The text the line draws.
        var range: Range<Int>
        /// What a line's own offsets are counted from.
        var base: Int
    }

    /// A piece drawn in place of another text (a date in the reader's format): both ranges.
    struct Replaced {
        var shown: Range<Int>
        var source: Range<Int>
    }

    public let text: String
    let units: [UInt16]
    let lines: [Line]
    let lineHeight: CGFloat
    let spacing: CGFloat
    /// Quote and code blocks.
    let blocks: [Range<Int>]
    let links: [(range: Range<Int>, target: String)]
    let replaced: [Replaced]

    init(pieces: [TextPiece], lines: [Line], lineHeight: CGFloat, spacing: CGFloat) {
        self.lines = lines
        self.lineHeight = lineHeight
        self.spacing = spacing
        text = pieces.map(\.text).joined()
        units = Array(text.utf16)
        var blocks: [(id: Int, range: Range<Int>)] = [], links: [(range: Range<Int>, target: String)] = [], replaced: [Replaced] = []
        var at = 0, source = 0
        for piece in pieces {
            let count = piece.text.utf16.count, original = piece.source?.utf16.count ?? count, range = at..<at + count
            if let block = piece.block {
                if let last = blocks.last, last.id == block.id, last.range.upperBound == at { blocks[blocks.count - 1].range = last.range.lowerBound..<range.upperBound }
                else { blocks.append((block.id, range)) }
            }
            if let link = piece.link, count > 0 {
                if let last = links.last, last.target == link, last.range.upperBound == at { links[links.count - 1].range = last.range.lowerBound..<range.upperBound }
                else { links.append((range, link)) }
            }
            if piece.source != nil { replaced.append(Replaced(shown: range, source: source..<source + original)) }
            at += count
            source += original
        }
        self.blocks = blocks.map(\.range)
        self.links = links
        self.replaced = replaced
    }

    public var length: Int { units.count }

    private func top(_ line: Line) -> CGFloat { line.origin.y - lineHeight + spacing * 2 }

    /// The place between two characters nearest to a point; above the text its start, below it its end.
    public func index(at point: CGPoint) -> Int {
        guard let first = lines.first, point.y >= top(first) else { return 0 }
        for (at, line) in lines.enumerated() {
            let next = at + 1 < lines.count ? top(lines[at + 1]) : top(line) + lineHeight + spacing
            guard point.y < next else { continue }
            guard !line.range.isEmpty else { return line.range.lowerBound }
            let found = line.line.index(at: CGPoint(x: point.x - line.origin.x, y: 0)) + line.base
            return whole(min(max(found, line.range.lowerBound), line.range.upperBound))
        }
        return length
    }

    /// The character under a point, nil beside the text.
    public func character(at point: CGPoint) -> Int? {
        guard let line = lines.first(where: { point.y >= top($0) && point.y < top($0) + lineHeight + spacing }), !line.range.isEmpty else { return nil }
        let x = point.x - line.origin.x
        guard x >= 0, x < line.line.trimmedWidth else { return nil }
        // The nearest gap is before or after the character.
        let gap = line.line.index(at: CGPoint(x: x, y: 0)) + line.base
        for start in [gap, before(gap)] where line.range.contains(start) {
            let a = line.line.offset(at: start - line.base), b = line.line.offset(at: after(start) - line.base)
            if x >= min(a, b), x <= max(a, b) { return start }
        }
        return min(max(gap, line.range.lowerBound), line.range.upperBound - 1)
    }

    /// Where a line ends: its right end, its baseline and its bottom.
    func end(ofLine index: Int) -> (x: CGFloat, baseline: CGFloat, bottom: CGFloat)? {
        guard lines.indices.contains(index) else { return nil }
        let line = lines[index]
        return (line.origin.x + line.line.trimmedWidth, line.origin.y, top(line) + lineHeight)
    }

    /// The highlight of a range, one rectangle a line; lines after each other touch.
    public func rects(_ range: Range<Int>) -> [CGRect] {
        lines.compactMap { line in
            let from = max(range.lowerBound, line.range.lowerBound), to = min(range.upperBound, line.range.upperBound)
            guard from < to else { return nil }
            let a = line.line.offset(at: from - line.base)
            let b = to == line.range.upperBound ? min(line.line.offset(at: to - line.base), line.line.trimmedWidth) : line.line.offset(at: to - line.base)
            guard abs(b - a) > 0 else { return nil }
            return CGRect(x: line.origin.x + min(a, b), y: top(line), width: abs(b - a), height: lineHeight + spacing)
        }
    }

    // MARK: Characters, words, paragraphs

    /// A place moved out of the middle of a character.
    func whole(_ index: Int) -> Int {
        guard index > 0, index < length else { return min(max(index, 0), length) }
        return (text as NSString).rangeOfComposedCharacterSequence(at: index).location
    }
    func after(_ index: Int) -> Int {
        index >= length ? length : NSMaxRange((text as NSString).rangeOfComposedCharacterSequence(at: max(0, index)))
    }
    func before(_ index: Int) -> Int {
        index <= 0 ? 0 : (text as NSString).rangeOfComposedCharacterSequence(at: min(index, length) - 1).location
    }

    /// The word at a place, a link whole, or the one character there.
    public func word(at index: Int) -> Range<Int> {
        guard length > 0 else { return 0..<0 }
        let index = whole(min(max(0, index), length - 1))
        if let link = links.first(where: { $0.range.contains(index) && $0.target != "spoiler" }) { return link.range }
        func isWord(_ at: Int) -> Bool {
            guard let scalar = Unicode.Scalar(units[at]) else { return false }
            return scalar == "_" || CharacterSet.alphanumerics.contains(scalar)
        }
        guard isWord(index) else { return index..<after(index) }
        var from = index, to = index + 1
        while from > 0, isWord(from - 1) { from -= 1 }
        while to < length, isWord(to) { to += 1 }
        return from..<to
    }

    /// The paragraph at a place; a quote or a code block is taken whole.
    public func paragraph(at index: Int) -> Range<Int> {
        guard length > 0 else { return 0..<0 }
        let index = min(max(0, index), length - 1)
        if let block = blocks.first(where: { $0.contains(index) }) { return trimmed(block) }
        var from = index, to = index
        while from > 0, units[from - 1] != 10 { from -= 1 }
        while to < length, units[to] != 10 { to += 1 }
        return from..<max(from, to)
    }

    private func trimmed(_ range: Range<Int>) -> Range<Int> {
        var from = range.lowerBound, to = range.upperBound
        while from < to, units[from] == 10 { from += 1 }
        while to > from, units[to - 1] == 10 { to -= 1 }
        return from..<to
    }

    // MARK: The message's own text

    /// The range of the text the pieces were made from: a replaced piece (a date) counts whole.
    public func source(_ range: Range<Int>) -> Range<Int> {
        func moved(_ index: Int, end: Bool) -> Int {
            var shift = 0
            for item in replaced {
                if index > item.shown.lowerBound, index < item.shown.upperBound { return end ? item.source.upperBound : item.source.lowerBound }
                if index >= item.shown.upperBound { shift = item.source.upperBound - item.shown.upperBound }
            }
            return index + shift
        }
        let from = moved(range.lowerBound, end: false)
        return from..<max(from, moved(range.upperBound, end: !range.isEmpty))
    }

    /// Where a range of the message's own text is shown.
    public func shown(_ range: Range<Int>) -> Range<Int> {
        func moved(_ index: Int, end: Bool) -> Int {
            var shift = 0
            for item in replaced {
                if index > item.source.lowerBound, index < item.source.upperBound { return end ? item.shown.upperBound : item.shown.lowerBound }
                if index >= item.source.upperBound { shift = item.shown.upperBound - item.source.upperBound }
            }
            return min(max(0, index + shift), length)
        }
        let from = moved(range.lowerBound, end: false)
        return from..<max(from, moved(range.upperBound, end: true))
    }
}

/// The highlight as an SVG path, as LoomSelectionShape draws it (that file's own `svg` is for Core Graphics only):
/// the lines' rectangles joined into one shape with rounded corners.
enum SelectionOutline {
    static func svg(_ rects: [CGRect], radius: CGFloat) -> String {
        LoomSelectionShape.groups(rects).map { path(corners($0), radius) }.joined(separator: " ")
    }

    private static func corners(_ group: [CGRect]) -> [CGPoint] {
        var points = group.flatMap { [CGPoint(x: $0.maxX, y: $0.minY), CGPoint(x: $0.maxX, y: $0.maxY)] }
        points += group.reversed().flatMap { [CGPoint(x: $0.minX, y: $0.maxY), CGPoint(x: $0.minX, y: $0.minY)] }
        // Corners two lines share or that lie on a straight side are none.
        var at = 0, kept = 0
        while points.count > 3, kept < points.count {
            let n = points.count, a = points[(at + n - 1) % n], b = points[at % n], c = points[(at + 1) % n]
            if abs((b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)) < 0.001 {
                points.remove(at: at % n)
                at = at % n == 0 ? 0 : (at % n) - 1
                kept = 0
            } else {
                at = (at + 1) % n
                kept += 1
            }
        }
        return points
    }

    private static func path(_ points: [CGPoint], _ radius: CGFloat) -> String {
        func f(_ v: CGFloat) -> String {
            let r = (v * 100).rounded() / 100
            return r == r.rounded() ? String(Int(r)) : String(Double(r))
        }
        func p(_ point: CGPoint) -> String { f(point.x) + " " + f(point.y) }
        func toward(_ a: CGPoint, _ b: CGPoint, _ d: CGFloat) -> CGPoint {
            let length = hypot(b.x - a.x, b.y - a.y)
            return length < 0.001 ? a : CGPoint(x: a.x + (b.x - a.x) * d / length, y: a.y + (b.y - a.y) * d / length)
        }
        let n = points.count
        guard n >= 3 else { return "" }
        var out = ""
        for i in 0..<n {
            let a = points[(i + n - 1) % n], b = points[i], c = points[(i + 1) % n]
            let r = min(radius, hypot(a.x - b.x, a.y - b.y) / 2, hypot(c.x - b.x, c.y - b.y) / 2)
            out += (i == 0 ? "M" : "L") + p(toward(b, a, r)) + " Q" + p(b) + " " + p(toward(b, c, r)) + " "
        }
        return out + "Z"
    }
}

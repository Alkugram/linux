#if LOOM_OWN_LAYERS
import Foundation
import LoomGeometry

package struct LoomFieldLayout {
    package struct Row {
        package let start: Int
        package let end: Int
        package let lastCaret: Int
        package let line: LoomTextLine
        let base: Int
        package fileprivate(set) var y: CGFloat = 0
        package fileprivate(set) var height: CGFloat = 0

        package func x(at offset: Int) -> CGFloat { line.offset(at: offset - base) }
    }

    /// A stretch of text that is more than letters.
    package struct Mark {
        package let range: NSRange
        package let style: LoomTextFieldStyle
    }

    package private(set) var rows: [Row]
    package let lineHeight: CGFloat
    package let marks: [Mark]

    package init(_ text: String, style: LoomTextStyle, spans: [LoomTextFieldSpan] = [], lineHeight: CGFloat, wrapping width: CGFloat? = nil) {
        self.lineHeight = lineHeight
        let (runs, marks) = Self.runs(text, style: style, spans: spans)
        self.marks = marks
        guard let width else {
            let units = text.utf16.count
            let flat = runs.map { LoomTextRun(text: String(decoding: $0.text.utf16.map { $0 == 10 || $0 == 13 ? 32 : $0 }, as: UTF16.self), style: $0.style) }
            rows = [Row(start: 0, end: units, lastCaret: units, line: LoomTextLine(runs: flat), base: 0)]
            place()
            return
        }
        var rows: [Row] = []
        for paragraph in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let base = paragraph.startIndex.utf16Offset(in: text)
            let units = Array(paragraph.utf16)
            guard !units.isEmpty else {
                rows.append(Row(start: base, end: base, lastCaret: base, line: LoomTextLine("", style: style), base: base))
                continue
            }
            let shaper = LoomTextShaper(runs: LoomTextLine.slice(runs, base, base + units.count))
            var start = 0
            while start < units.count {
                let end = min(start + max(1, shaper.breakCount(from: start, width: max(1, width))), units.count)
                var last = end
                if end < units.count {
                    while last > start, units[last - 1] == 32 || units[last - 1] == 9 { last -= 1 }
                    if last == end || last == start { last = end - 1 }
                    if last > start, UTF16.isTrailSurrogate(units[last]) { last -= 1 }
                }
                rows.append(Row(start: base + start, end: base + end, lastCaret: base + last, line: shaper.line(from: start, count: end - start), base: base))
                start = end
            }
        }
        self.rows = rows
        place()
    }

    /// Stacks the rows, each as tall as its tallest picture.
    private mutating func place() {
        let pictures = marks.compactMap { mark in mark.style.picture.map { (start: mark.range.location, height: $0.size.height) } }
        var y: CGFloat = 0
        for i in rows.indices {
            rows[i].y = y
            rows[i].height = pictures.reduce(lineHeight) { $1.start >= rows[i].start && $1.start < rows[i].end ? max($0, $1.height) : $0 }
            y += rows[i].height
        }
    }

    private static func runs(_ text: String, style: LoomTextStyle, spans: [LoomTextFieldSpan]) -> ([LoomTextRun], [Mark]) {
        let units = Array(text.utf16)
        let spans = spans.compactMap { $0.clamped(to: units.count) }
        guard !spans.isEmpty else { return ([LoomTextRun(text: text, style: style)], []) }
        let edges = Set(spans.flatMap { [$0.range.location, $0.range.location + $0.range.length] } + [0, units.count]).sorted()
        var runs: [LoomTextRun] = [], marks: [Mark] = []
        for (from, to) in zip(edges, edges.dropFirst()) {
            var look = LoomTextFieldStyle()
            for span in spans where span.range.location <= from && span.range.location + span.range.length >= to { look.add(span.style) }
            let part = String(decoding: units[from..<to], as: UTF16.self)
            var run = style
            if let picture = look.picture {
                run.font = font(as: picture.size.width, for: part, near: style.font)
                run.ink = .color(LoomCGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0))
            } else {
                if look.monospace { run.font = run.font.withDesign("monospaced") ?? run.font }
                if look.bold { run.font = run.font.withWeight(.bold) }
                if look.italic { run.font = run.font.withItalic() }
                if let color = look.color { run.ink = .color(color) }
            }
            runs.append(LoomTextRun(text: part, style: run))
            if look.underline || look.strikethrough || look.background != nil || look.picture != nil {
                marks.append(Mark(range: NSRange(location: from, length: to - from), style: look))
            }
        }
        return (runs, marks)
    }

    /// The font in which the text a picture covers is as wide as the picture: the text itself then makes the room,
    /// and wraps, takes the caret and is hit as what it is.
    private static func font(as width: CGFloat, for text: String, near font: LoomShapedFont) -> LoomShapedFont {
        var font = font
        for _ in 0..<2 {
            let measured = LoomTextLine(text, style: LoomTextStyle(font: font)).width
            guard measured > 0, abs(measured - width) > 0.01 else { break }
            font = font.withSize(min(max(font.pointSize * width / measured, 1), 1000))
        }
        return font
    }

    package var size: CGSize {
        CGSize(width: rows.reduce(0) { max($0, $1.line.width) }, height: height(rows: rows.count))
    }

    package func height(rows count: Int) -> CGFloat {
        guard let last = rows.prefix(count).last else { return 0 }
        return last.y + last.height
    }

    package func row(of offset: Int) -> Int {
        rows.lastIndex { $0.start <= offset } ?? 0
    }

    package func caret(at offset: Int) -> CGRect {
        let row = rows[row(of: offset)]
        return CGRect(x: row.x(at: offset), y: row.y + (row.height - lineHeight) / 2, width: 0, height: lineHeight)
    }

    package func offset(x: CGFloat, row: Int) -> Int {
        let row = rows[min(max(row, 0), rows.count - 1)]
        guard row.end > row.start else { return row.start }
        let found = row.line.index(at: CGPoint(x: x, y: 0)) + row.base
        return min(max(found, row.start), row.lastCaret)
    }

    package func offset(at point: CGPoint) -> Int {
        offset(x: point.x, row: point.y < 0 ? 0 : rows.lastIndex { $0.y <= point.y } ?? 0)
    }

    package func rects(for range: NSRange) -> [CGRect] {
        parts(of: range, newlines: true).map(\.rect)
    }

    /// The range's rectangle on each row it touches; `newlines` widens a row whose line break is in the range.
    package func parts(of range: NSRange, newlines: Bool = false) -> [(row: Row, rect: CGRect)] {
        guard range.length > 0 else { return [] }
        let end = range.location + range.length
        var parts: [(row: Row, rect: CGRect)] = []
        for (index, row) in rows.enumerated() where row.start < end && row.end >= range.location {
            let from = max(range.location, row.start), to = min(end, row.end)
            let a = row.x(at: from), b = row.x(at: to)
            let newline = newlines && end > row.end && (index + 1 == rows.count || rows[index + 1].start > row.end) ? lineHeight / 4 : 0
            let width = abs(b - a) + newline
            if width > 0 { parts.append((row, CGRect(x: min(a, b), y: row.y, width: width, height: row.height))) }
        }
        return parts
    }
}
#endif

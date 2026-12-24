import Foundation

/// Markdown as it is typed in the composer, read when the message is sent or saved (the Mac's ComposerMarkdownScanner
/// and ChatTextInputState.subInputState): ``` blocks with a language on the first line, `code`, **bold**, __italic__,
/// ~~strikethrough~~ and ||spoiler||. A sign opens after a space or at a line's start and closes before a space, a
/// punctuation mark or the end, on the same line.
extension FormattedText {
    public static let markdownLimit = 16_384

    private struct Mark {
        /// The signs with what is between them, and the body alone.
        var whole: Range<Int>
        var body: Range<Int>
        var style: TextStyle
    }

    public var readingMarkdown: FormattedText {
        let units = Array(text.utf16)
        guard units.count <= Self.markdownLimit, units.contains(where: { [0x60, 0x2A, 0x5F, 0x7E, 0x7C].contains($0) }) else { return self }
        let marks = Self.marks(units).filter { mark in
            // Text with formatting of its own is taken as it is, except a quote around a block.
            runs.allSatisfy { run in
                guard run.range.overlaps(mark.whole) else { return true }
                if run.style.family == .quote { return run.range.lowerBound <= mark.whole.lowerBound && run.range.upperBound >= mark.whole.upperBound }
                return false
            }
        }
        guard !marks.isEmpty else { return self }
        var result = FormattedText(), at = 0
        for mark in marks {
            var body = slice(mark.body.lowerBound, mark.body.upperBound)
            body = FormattedText(body.text, runs: body.runs + [TextRun(mark.style, 0..<body.length)])
            result = result + slice(at, mark.whole.lowerBound) + body
            at = mark.whole.upperBound
        }
        return (result + slice(at, units.count)).formatted
    }

    /// The text for editing: code blocks become ``` blocks again, where their language can be seen and changed.
    public var writingBlocks: FormattedText {
        var result = FormattedText(), at = 0
        let runs = self.runs
        for run in runs {
            guard case let .pre(language) = run.style, run.range.lowerBound >= at else { continue }
            let body = slice(run.range.lowerBound, run.range.upperBound)
            let inner = FormattedText(body.text, runs: body.runs.filter { $0.style.family == .quote })
            // A body with ``` in it needs a longer fence.
            var fence = "```"
            while body.text.contains(fence) { fence += "`" }
            let ends = body.text.hasSuffix("\n")
            result = result + slice(at, run.range.lowerBound) + FormattedText(fence + language + "\n") + inner + FormattedText((ends ? "" : "\n") + fence)
            at = run.range.upperBound
        }
        guard at > 0 else { return self }
        result = result + slice(at, length)
        return FormattedText(result.text, runs: result.runs.filter { $0.style.family != .pre })
    }

    private static func isBreak(_ unit: UInt16) -> Bool { (0x0A...0x0D).contains(unit) || [0x85, 0x2028, 0x2029].contains(unit) }
    private static func isSpace(_ unit: UInt16) -> Bool {
        (0x09...0x0D).contains(unit) || [0x20, 0x85, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000].contains(unit) || (0x2000...0x200A).contains(unit)
    }

    private static func marks(_ units: [UInt16]) -> [Mark] {
        let count = units.count
        /// A sign may close before this place.
        func ends(_ index: Int) -> Bool { index >= count || isSpace(units[index]) || [0x2E, 0x2C, 0x3A, 0x3F, 0x21, 0x3B].contains(units[index]) }
        func sign(_ index: Int) -> (style: TextStyle, width: Int)? {
            guard index < count else { return nil }
            if units[index] == 0x60 { return (.code, 1) }
            guard index + 1 < count, units[index + 1] == units[index] else { return nil }
            switch units[index] {
            case 0x2A: return (.bold, 2)
            case 0x5F: return (.italic, 2)
            case 0x7E: return (.strikethrough, 2)
            case 0x7C: return (.spoiler, 2)
            default: return nil
            }
        }
        func ticks(_ index: Int) -> Int {
            var end = index
            while end < count, units[end] == 0x60 { end += 1 }
            return end - index
        }

        // Where a sign has no closing one on its line is remembered, so a line of signs is not read again and again.
        var unclosed: [TextStyle: Int] = [:]
        var marks: [Mark] = [], position = 0
        /// Blocks close with as many ticks as opened them; a missing one is looked for once.
        var openFences: Set<Int> = []
        scan: while position < count {
            let free = position == 0 || isSpace(units[position - 1]) || marks.last?.whole.upperBound == position
            guard let (style, width) = sign(position) else { position += 1; continue }
            let run = style == .code ? ticks(position) : 0
            if run >= 3 {
                for fence in (run >= 5 ? [run] : []) + [4, 3].filter({ run >= $0 }) where !openFences.contains(fence) {
                    var close = position + fence + 1
                    while close < count {
                        let here = ticks(close)
                        if here == fence || (here > fence && close + here == count) { break }
                        close += max(1, here)
                    }
                    guard close < count else { openFences.insert(fence); continue }
                    marks.append(block(units, position..<close + fence, body: position + fence..<close))
                    position = close + fence
                    continue scan
                }
                position += run
                continue
            }
            let body = position + width
            guard free, body < count, !isBreak(units[body]), (unclosed[style] ?? -1) < position else { position += width; continue }
            var close = body + 1
            while close < count, !isBreak(units[close]) {
                if let found = sign(close), found.style == style, ends(close + width) { break }
                close += 1
            }
            guard close < count, !isBreak(units[close]) else { unclosed[style] = close; position += width; continue }
            marks.append(Mark(whole: position..<close + width, body: body..<close, style: style))
            position = close + width
        }
        return marks
    }

    /// The language is the first line's one word; the line break after it is not part of the code.
    private static func block(_ units: [UInt16], _ whole: Range<Int>, body: Range<Int>) -> Mark {
        var body = body, language = ""
        if let line = units[body].firstIndex(of: 10) {
            let word = String(decoding: units[body.lowerBound..<line], as: UTF16.self)
            let named = !word.isEmpty && word.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "+-#._".unicodeScalars.contains($0) }
            let hasCode = units[line..<body.upperBound].contains { !isSpace($0) }
            if named, hasCode { language = word }
            if (named && hasCode) || word.isEmpty, line + 1 < body.upperBound { body = line + 1..<body.upperBound }
        }
        if body.count > 1, units[body.upperBound - 1] == 10 { body = body.lowerBound..<body.upperBound - 1 }
        return Mark(whole: whole, body: body, style: .pre(language))
    }
}

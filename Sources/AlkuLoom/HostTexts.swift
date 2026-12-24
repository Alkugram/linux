import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore

/// A block a run of paragraphs sits in: the Mac's quote block (TextViewBlockQuoteData) for a blockquote or a code
/// block (`pre`), a rounded box tinted with `color`, a 3-point bar on its left and, for code, a header with the language.
public struct TextBlock: Equatable {
    public var id: Int
    public var color: RGBA
    /// The box's fill tint: `color` for quotes; the Mac's tertiary colour (black on dark themes) for code.
    public var fill: RGBA
    public var code: Bool
    public var header: String?
    public var headerFont: LoomShapedFont?
    /// The bar's colours when it has more than one (dashes).
    var tones: BarTones?
    /// A quote that folds to its first three lines when it is longer (textEntityTypeExpandableBlockQuote): a click
    /// anywhere on it opens and closes it.
    public var folds = false
    public var open = false

    public init(id: Int, color: RGBA, fill: RGBA? = nil, code: Bool = false, header: String? = nil, headerFont: LoomShapedFont? = nil) {
        self.id = id
        self.color = color
        self.fill = fill ?? color
        self.code = code
        self.header = header
        self.headerFont = headerFont
    }

    public static func == (a: TextBlock, b: TextBlock) -> Bool {
        a.id == b.id && a.color == b.color && a.fill == b.fill && a.code == b.code && a.header == b.header && a.tones == b.tones && a.folds == b.folds && a.open == b.open
    }

    var signature: String { "\(id):\(color.hex):\(fill.hex):\(code):\(header ?? ""):\(tones?.signature ?? ""):\(folds):\(open)" }
}

/// A piece of styled text: what the Mac builds as an attributed string for a message.
public struct TextPiece {
    public var text: String
    public var font: LoomShapedFont
    public var color: RGBA
    /// Struck through (strikethrough entities, and AlkuGram's earlier versions of an edited message).
    public var strike: Bool
    public var underline: Bool
    /// Hidden under the Mac's spoiler dust until revealed.
    public var spoiler: Bool
    public var block: TextBlock?
    /// What a click on the piece does (a link, a mention, a hashtag: MessageText's targets); its rects are kept in
    /// `Shaped.links`.
    public var link: String?
    /// A custom emoji drawn over the piece, which holds its place: `CustomEmoji.name(id, alt:)`.
    public var emoji: String?
    /// The text this one is drawn for, when it is another (a date in the reader's format): what a copy or a quote takes.
    public var source: String?
    /// A formula drawn in the place of the piece, whose text is then one letter (Formulas/MathFormula.swift).
    public var formula: MathFormula?

    public init(_ text: String, _ font: LoomShapedFont, _ color: RGBA, strike: Bool = false, underline: Bool = false,
                spoiler: Bool = false, block: TextBlock? = nil, link: String? = nil, emoji: String? = nil) {
        self.text = text
        self.font = font
        self.color = color
        self.strike = strike
        self.underline = underline
        self.spoiler = spoiler
        self.block = block
        self.link = link
        self.emoji = emoji
    }

    func with(text: String) -> TextPiece {
        var copy = self
        copy.text = text
        return copy
    }

    var signature: String {
        "\(font.familyName)/\(font.pointSize)/\(font.weight.rawValue)/\(font.isItalic)/\(color.hex)/\(strike)/\(underline)/\(spoiler)/\(block?.signature ?? "")/\(link ?? "")/\(emoji ?? "")/\(source ?? "")/\(formula?.signature ?? "")/\(text)"
    }
}

/// Text the host lays out itself, as Telegram for macOS does with `LoomHostText`: the history needs each text's
/// size, last line and line count to size bubbles, and Loom then draws exactly these lines (a span
/// `{host, gen, text}` refers to them), so measured and drawn text can never disagree.
public final class HostTexts {
    public struct Shaped {
        /// The spans to put in a presentation record.
        public let spans: Value
        public let size: CGSize
        /// Width of the last line, for placing the time beside it.
        public let lastLine: CGFloat
        public let lines: Int
        public var single: Bool { lines <= 1 }
        /// Where the linked pieces, the hidden spoilers (a target "spoiler") and the folding quotes ("quote:<block id>")
        /// and the strips over blocks of code are, in the text's coordinates; the quotes come last, so what is in them goes first.
        public var links: [(rect: CGRect, target: String)] = []
        /// Where the characters are, for selecting (TextGeometry.swift).
        public var geometry: TextGeometry?
    }

    public let registry = LoomHostText(limit: 8000, costLimit: 64 * 1024 * 1024)
    private var cache: [String: (signature: String, shaped: Shaped)] = [:]

    /// `movesDust`: hidden words lie under moving dust, which the view's inline media draws (CustomEmoji.images); without it, under still specks.
    public init(movesDust: Bool = false) { self.movesDust = movesDust }
    private let movesDust: Bool

    // TextViewBlockQuoteData: space 4 around the lines, a 20-point header for code, the lines 2 × space in and
    // 2 × space + 20 narrower (room for the quote mark).
    static let blockSpace: CGFloat = 4
    static let blockHeader: CGFloat = 20

    private enum Mark {
        case strike(RGBA, CGFloat)
        case underline(RGBA)
        case spoiler(RGBA)
    }

    private struct Box {
        var block: TextBlock
        var rect: CGRect
        /// Longer than three lines and able to fold.
        var folding = false
        /// The bottom of its second line: a folded quote's third fades at its right.
        var fadeTop: CGFloat = 0
    }

    /// FoldingTextLayout.ViewLayout: quotes of more lines than this fold to them.
    static let foldedLines = 3

    /// Lays `pieces` out in lines no wider than `maxWidth` and registers them under `id`. Lines that start within
    /// `cutout` (a top-right corner, as TextViewCutout(topRight:)) are that much narrower. `clickable` gives Loom the
    /// pieces' links, for a document's `onLink` (the history follows its links itself). Text beyond `maxLines` is cut with "…".
    public func shape(_ id: String, _ pieces: [TextPiece], maxWidth: CGFloat, centered: Bool = false, cutout: CGSize? = nil, clickable: Bool = false, maxLines: Int = .max) -> Shaped {
        let text = pieces.map(\.text).joined()
        let signature = "\(Int(maxWidth))|\(maxLines)|\(clickable)|\(centered)|\(cutout.map { "\($0.width)x\($0.height)" } ?? "")|" + pieces.map(\.signature).joined(separator: "\u{1}")
        if let cached = cache[id], cached.signature == signature { return cached.shaped }

        let base = pieces.first?.font ?? .systemFont(ofSize: 13)
        let lineHeight = floor(base.ascent + base.descent)
        let spacing = floor(lineHeight * 0.12)
        var lines: [LoomTextLine] = []
        var origins: [CGPoint] = []
        var parts: [(range: Range<Int>, base: Int)] = [] // each line's text, for TextGeometry
        // Decorations by line: Loom's host text replay draws glyphs only, so strikes, underlines, spoiler dust and
        // block boxes are drawn around them by a decoration.
        var marks: [(line: Int, x0: CGFloat, x1: CGFloat, mark: Mark, range: NSRange)] = []
        var linked: [(line: Int, x0: CGFloat, x1: CGFloat, target: String)] = []
        var emojis: [(line: Int, x0: CGFloat, x1: CGFloat, range: NSRange, piece: TextPiece)] = []
        var formulas: [(line: Int, x0: CGFloat, x1: CGFloat, formula: MathFormula, color: RGBA)] = []
        var alone: [Int] = [] // lines of one formula: in the middle
        var paragraphStart = 0
        var boxes: [Box] = []
        var width: CGFloat = 0
        var y: CGFloat = 0
        var lastLine: CGFloat = 0

        var open: (block: TextBlock, top: CGFloat, width: CGFloat, first: Int)?
        func closeBlock() {
            guard let current = open else { return }
            let folding = current.block.folds && lines.count - current.first > Self.foldedLines
            if folding, !current.block.open {
                // The lines under the third go, with what is on them.
                let cut = current.first + Self.foldedLines
                y = origins[cut - 1].y + spacing * 3 - 1
                lines.removeSubrange(cut...)
                origins.removeSubrange(cut...)
                parts.removeSubrange(cut...)
                marks.removeAll { $0.line >= cut }
                linked.removeAll { $0.line >= cut }
                emojis.removeAll { $0.line >= cut }
                formulas.removeAll { $0.line >= cut }
                alone.removeAll { $0 >= cut }
            }
            let bottom = y - spacing + Self.blockSpace
            let w = current.width + Self.blockSpace * 2 + 20
            boxes.append(Box(block: current.block, rect: CGRect(x: 0, y: current.top, width: w, height: bottom - current.top), folding: folding,
                             fadeTop: folding ? origins[current.first + 1].y + spacing * 2 + 2 : 0))
            width = max(width, w)
            lastLine = w
            y = bottom
            open = nil
        }

        let paragraphs = Self.paragraphs(pieces)
        text: for (number, paragraph) in paragraphs.enumerated() {
            let block = paragraph.template.block
            if open?.block.id != block?.id { closeBlock() }
            if let block, open == nil {
                // TextViewLayout: the box starts 3 under what is above it and touches what is below.
                y += Self.blockSpace - spacing
                let top = y
                y += Self.blockSpace
                var headerWidth: CGFloat = 0
                if block.code, let header = block.header, let font = block.headerFont {
                    var style = LoomTextStyle(font: font, ink: .color(block.color.loom))
                    style.kern = 0
                    let line = LoomTextLine(header, style: style)
                    headerWidth = ceil(line.trimmedWidth)
                    lines.append(line)
                    parts.append((paragraphStart..<paragraphStart, -1))
                    origins.append(CGPoint(x: Self.blockSpace * 2, y: top + floor((Self.blockHeader + 2 + font.ascent - font.descent) / 2)))
                    y += Self.blockHeader
                }
                open = (block, top, headerWidth, lines.count)
            }
            let indent: CGFloat = block != nil ? Self.blockSpace * 2 : 0
            let available = max(20, maxWidth - (block != nil ? Self.blockSpace * 2 + 20 : 0))
            let fitted = paragraph.pieces.map { $0.formula?.fitted(available) }
            let runs = zip(paragraph.pieces, fitted).flatMap { piece, formula -> [LoomTextRun] in
                // Spoilers hide their glyphs (a clear ink is skipped) under the dust the decoration draws.
                var style = LoomTextStyle(font: piece.font, ink: .color((piece.spoiler || piece.emoji != nil || piece.formula != nil ? RGBA.clear : piece.color).loom))
                style.strike = piece.strike
                style.underline = piece.underline
                if let formula { style.kern = formula.width - LoomTextLine(piece.text, style: LoomTextStyle(font: piece.font)).width }
                return piece.formula == nil && piece.emoji == nil ? ColorEmoji.runs(piece.text, style) : [LoomTextRun(text: piece.text, style: style)]
            }
            let length = paragraph.pieces.reduce(0) { $0 + $1.text.utf16.count }
            if length == 0 {
                let style = LoomTextStyle(font: paragraph.template.font, ink: .color(RGBA.clear.loom))
                lines.append(LoomTextLine(" ", style: style))
                parts.append((paragraphStart..<paragraphStart, paragraphStart))
                origins.append(CGPoint(x: indent, y: y + lineHeight - spacing * 2))
                y += lineHeight + spacing
                lastLine = 0
                paragraphStart += 1
                continue
            }
            // Each piece's range in the paragraph, for the marks.
            var ranges: [(Int, Int, TextPiece)] = []
            var offset = 0
            for piece in paragraph.pieces {
                let count = piece.text.utf16.count
                ranges.append((offset, offset + count, piece))
                offset += count
            }
            // Loom finds the link under a click by each line's range in the whole text: every paragraph's lines must count from
            // the text's beginning, not from their own, or a click on the second line opens the first one's link.
            let lead = clickable && paragraphs.count > 1 ? paragraphStart : 0
            let shaper = LoomTextShaper(runs: (lead > 0 ? [LoomTextRun(text: String(repeating: " ", count: lead), style: runs[0].style)] : []) + runs)
            var start = 0
            while start < length {
                var grown: CGFloat = 0
                let fits = cutout.map { y < $0.height ? max(20, available - $0.width) : available } ?? available
                var count = shaper.breakCount(from: lead + start, width: fits)
                if count <= 0 { count = max(1, shaper.clusterCount(from: lead + start, width: fits)) }
                count = min(count, length - start)
                var line = shaper.line(from: lead + start, count: count)
                let isCut = lines.count == maxLines - 1 && (start + count < length || number + 1 < paragraphs.count)
                if isCut { (line, count) = Self.truncated(runs, from: start, length: length, width: fits) }
                // A line grows for the formulas in it.
                var below: CGFloat = 0
                for ((from, to, _), formula) in zip(ranges, fitted) where formula != nil && from < start + count && to > start {
                    y += max(0, formula!.ascent + 1 - (lineHeight - spacing * 2) - grown)
                    grown = max(grown, formula!.ascent + 1 - (lineHeight - spacing * 2))
                    below = max(below, formula!.descent + 1 - spacing * 2)
                }
                if fitted.count == 1, fitted[0]?.display == true { alone.append(lines.count) }
                let lineWidth = ceil(line.trimmedWidth)
                let index = lines.count
                lines.append(line)
                parts.append((paragraphStart + start..<paragraphStart + start + count, paragraphStart - lead))
                origins.append(CGPoint(x: indent, y: y + lineHeight - spacing * 2))
                for ((from, to, piece), formula) in zip(ranges, fitted) where piece.strike || piece.underline || piece.spoiler || piece.link != nil || piece.emoji != nil || formula != nil {
                    let a = max(from, start), b = min(to, start + count)
                    guard a < b else { continue }
                    let x0 = line.offset(at: lead + a), x1 = b == start + count ? min(line.offset(at: lead + b), line.trimmedWidth) : line.offset(at: lead + b)
                    let lo = min(x0, x1), hi = max(x0, x1)
                    guard hi > lo else { continue }
                    if piece.spoiler { marks.append((index, lo, hi, .spoiler(piece.color), NSRange(location: paragraphStart + a, length: b - a))) }
                    else if let formula { formulas.append((index, lo, hi, formula, piece.color)) }
                    else if piece.emoji != nil { emojis.append((index, lo, hi, NSRange(location: paragraphStart + a, length: b - a), piece)) }
                    if let target = piece.spoiler ? "spoiler" : piece.link { linked.append((index, lo, hi, target)) }
                    if piece.strike { marks.append((index, lo, hi, .strike(piece.color, piece.font.pointSize), NSRange())) }
                    if piece.underline { marks.append((index, lo, hi, .underline(piece.color), NSRange())) }
                }
                if open != nil { open!.width = max(open!.width, lineWidth) } else { width = max(width, lineWidth) }
                lastLine = lineWidth
                y += lineHeight + spacing + below
                start += count
                if isCut { break text }
            }
            paragraphStart += length + 1
        }
        closeBlock()
        if centered {
            for i in origins.indices where i < lines.count {
                origins[i].x += ((width - ceil(lines[i].trimmedWidth)) / 2).rounded()
            }
        }
        for i in alone where i < lines.count && !centered { origins[i].x += max(0, ((width - ceil(lines[i].trimmedWidth)) / 2).rounded()) }
        let size = CGSize(width: width, height: y)
        let spans: Value
        var decoration: LoomHostTextDecoration?
        if !marks.isEmpty || !boxes.isEmpty || !formulas.isEmpty {
            let placed = marks.map { item -> (CGRect, Mark) in
                let o = origins[item.line]
                switch item.mark {
                case let .strike(_, size):
                    return (CGRect(x: o.x + item.x0, y: o.y - floor(size * 0.3), width: item.x1 - item.x0, height: 1), item.mark)
                case .underline:
                    return (CGRect(x: o.x + item.x0, y: o.y + 1, width: item.x1 - item.x0, height: 1), item.mark)
                case .spoiler:
                    return (CGRect(x: o.x + item.x0, y: o.y - lineHeight + spacing * 2, width: item.x1 - item.x0, height: lineHeight), item.mark)
                }
            }
            let drawnBoxes = boxes, drawnFormulas = formulas.map { ($0.formula, CGPoint(x: origins[$0.line].x + $0.x0 + ($0.x1 - $0.x0 - $0.formula.width) / 2, y: origins[$0.line].y), $0.color) }
            let still = !movesDust
            decoration = LoomHostTextDecoration(bounds: CGRect(origin: .zero, size: size)) { context, _, draw in
                for box in drawnBoxes { Self.drawBlock(box.block, box.rect, folding: box.folding, in: context) }
                let folded = drawnBoxes.filter { $0.folding && !$0.block.open }
                if !folded.isEmpty { context.beginTransparencyLayer(auxiliaryInfo: nil) }
                defer {
                    if !folded.isEmpty {
                        for box in folded { Self.fade(box.rect, from: box.fadeTop, in: context) }
                        context.endTransparencyLayer()
                    }
                }
                draw()
                for (formula, at, color) in drawnFormulas { formula.draw(at: at, color: color, in: context) }
                for (rect, mark) in placed {
                    switch mark {
                    case let .strike(color, _), let .underline(color):
                        context.setFillColor(color.loom)
                        context.fill(rect)
                    case let .spoiler(color):
                        if !still { continue }
                        Self.drawSpoiler(rect, color: color, in: context)
                    }
                }
            }
        }
        // LoomTextGeometry.embeddedRects: a slot as wide as the glyph (an even number of points) and 2 points more all around.
        var placedEmojis = emojis.map { item -> (range: NSRange, id: String, rect: CGRect) in
            let o = origins[item.line], font = item.piece.font, w = floor(item.x1 - item.x0)
            let even = w.truncatingRemainder(dividingBy: 2) == 0 ? w : w + 1
            let rect = CGRect(x: floor(item.x0) + 1, y: floor(-font.ascent), width: even, height: ceil(font.ascent + font.descent))
            return (item.range, item.piece.emoji ?? "", rect.insetBy(dx: -2, dy: -2).offsetBy(dx: floor(o.x), dy: o.y))
        }
        if movesDust {
            // The dust is a moving picture at the hidden words' place.
            for item in marks {
                guard case let .spoiler(color) = item.mark else { continue }
                let o = origins[item.line]
                placedEmojis.append((item.range, SpoilerDustLayer.text(color), CGRect(x: o.x + item.x0, y: o.y - lineHeight + spacing * 2, width: item.x1 - item.x0, height: lineHeight)))
            }
        }
        if let layout = LoomHostTextLayout(lines: lines, origins: origins, size: size, lineHeight: lineHeight,
                                           string: NSAttributedString(string: text), paletteIdentity: 0, supported: true,
                                           links: clickable ? Self.linkRanges(pieces) : [], emojis: placedEmojis, decoration: decoration,
                                           inlineMediaTint: emojis.first?.piece.color.loom) {
            // The lines carry their own colours, so the layout serves any palette identity.
            let generation = registry.register(id, layout.withFixedColors())
            spans = LoomHostText.spans(id: id, generation: generation, text: text)
        } else {
            spans = .list(pieces.map { Self.span($0) })
        }
        let count = lines.count - boxes.filter { $0.block.code && $0.block.header != nil }.count
        var shaped = Shaped(spans: spans, size: size, lastLine: lastLine, lines: boxes.isEmpty ? count : max(2, count))
        shaped.links = linked.map { item in
            let o = origins[item.line]
            return (CGRect(x: o.x + item.x0, y: o.y - lineHeight + spacing * 2, width: item.x1 - item.x0, height: lineHeight + spacing), item.target)
        }
        shaped.geometry = TextGeometry(pieces: pieces, lines: zip(zip(lines, origins), parts).compactMap { item, part in
            part.base < 0 ? nil : TextGeometry.Line(line: item.0, origin: item.1, range: part.range, base: part.base)
        }, lineHeight: lineHeight, spacing: spacing)
        // The strip over a block of code copies it (ChatLoomDrawnTextRun.codeCopy).
        for box in boxes where box.block.code && box.block.header != nil {
            let code = pieces.filter { $0.block?.id == box.block.id }.map { $0.source ?? $0.text }.joined().trimmingCharacters(in: .newlines)
            shaped.links.append((CGRect(x: box.rect.minX, y: box.rect.minY, width: box.rect.width, height: min(box.rect.height, Self.blockHeader + 2)), "code:" + code))
        }
        shaped.links += boxes.filter(\.folding).map { ($0.rect, "quote:\($0.block.id)") }
        cache[id] = (signature, shaped)
        return shaped
    }

    /// A line of the runs from `start` cut to `width` with "…" after it, and how many units of the text it holds.
    private static func truncated(_ runs: [LoomTextRun], from start: Int, length: Int, width: CGFloat) -> (line: LoomTextLine, count: Int) {
        var rest: [LoomTextRun] = [], offset = 0
        for run in runs {
            let units = Array(run.text.utf16)
            if offset + units.count > start { rest.append(LoomTextRun(text: String(decoding: units[max(0, start - offset)...], as: UTF16.self), style: run.style)) }
            offset += units.count
        }
        let style = rest.last?.style ?? runs[runs.count - 1].style
        let room = max(1, width - LoomTextLine("…", style: style).width)
        var count = min(length - start, max(1, LoomTextShaper(runs: rest).clusterCount(from: 0, width: room)))
        var kept: [LoomTextRun] = [], left = count
        for run in rest where left > 0 {
            let units = Array(run.text.utf16.prefix(left))
            kept.append(LoomTextRun(text: String(decoding: units, as: UTF16.self), style: run.style))
            left -= units.count
        }
        // No space before the "…".
        while let last = kept.last, last.text.last == " ", count > 1 { kept[kept.count - 1].text.removeLast(); count -= 1 }
        let line = LoomTextShaper(runs: kept + [LoomTextRun(text: "…", style: kept.last?.style ?? style)])
        return (line.line(from: 0, count: count + 1), count)
    }

    /// renderFoldingQuoteMask: a folded quote's third line fades out over the quote's last quarter.
    static func fade(_ rect: CGRect, from top: CGFloat, in context: LoomCGContext) {
        let area = CGRect(x: rect.maxX - rect.width / 4, y: top, width: rect.width / 4, height: rect.maxY - top)
        guard area.width > 0, area.height > 0,
              let fade = LoomCGGradient(colorsSpace: LoomCGColorSpaceCreateDeviceRGB(),
                                        colors: [RGBA(1, 1, 1).loom, RGBA(1, 1, 1, 0).loom, RGBA(1, 1, 1, 0).loom], locations: [0, 0.7, 1]) else { return }
        context.saveGState()
        context.clip(to: area)
        context.setBlendMode(.destinationIn)
        context.drawLinearGradient(fade, start: CGPoint(x: area.minX, y: 0), end: CGPoint(x: area.maxX, y: 0), options: [])
        context.restoreGState()
    }

    /// TextView's block quote: the box at 10% of the colour (25% of the fill tint for code), corner radius 3, and a
    /// 3-point bar along its left edge; code has a header strip at 20% of the colour.
    static func drawBlock(_ block: TextBlock, _ rect: CGRect, folding: Bool = false, in context: LoomCGContext) {
        let radius: CGFloat = 3
        context.saveGState()
        context.addPath(LoomCGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.clip()
        context.setFillColor((block.code ? block.fill.withAlpha(0.25 * block.fill.a) : block.color.withAlpha(0.1 * block.color.a)).loom)
        context.fill(rect)
        if block.code, block.header != nil {
            context.setFillColor(block.color.withAlpha(0.2 * block.color.a).loom)
            context.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: blockHeader + 2))
        }
        (block.tones ?? BarTones(main: block.color)).draw(rect, in: context)
        context.setFillColor(block.color.loom)
        if folding {
            // The chevron in the bottom right corner, 10 × 7: down while it is folded.
            let mark = CGRect(x: rect.maxX - 10 - 5, y: rect.maxY - 7 - 6, width: 10, height: 7).insetBy(dx: 1, dy: 1)
            let (ends, tip) = block.open ? (mark.maxY, mark.minY) : (mark.minY, mark.maxY)
            context.setStrokeColor(block.color.loom)
            context.setLineWidth(1.5)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.move(to: CGPoint(x: mark.minX, y: ends))
            context.addLine(to: CGPoint(x: mark.midX, y: tip))
            context.addLine(to: CGPoint(x: mark.maxX, y: ends))
            context.strokePath()
        }
        if !block.code {
            // The quote mark in the top right corner (quoteIcon), as two small commas.
            let x = rect.maxX - 4 - 9, y = rect.minY + 4
            for dx in [CGFloat(0), 5] {
                context.fillEllipse(in: CGRect(x: x + dx, y: y, width: 4, height: 4))
                context.fill(CGRect(x: x + dx + 2.2, y: y + 2, width: 1.6, height: 3.5))
            }
        }
        context.restoreGState()
    }

    /// The Mac's spoiler dust over hidden text: fine specks of the text colour, scattered evenly.
    static func drawSpoiler(_ rect: CGRect, color: RGBA, in context: LoomCGContext) {
        var seed = UInt32(truncatingIfNeeded: Int(rect.minX * 7 + rect.minY * 131 + rect.width * 17)) | 1
        func next() -> CGFloat {
            seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
            return CGFloat(seed % 10_000) / 10_000
        }
        let count = Int(rect.width * rect.height / 5)
        for _ in 0..<count {
            let alpha = 0.35 + next() * 0.65
            context.setFillColor(color.withAlpha(alpha * color.a).loom)
            let s: CGFloat = next() < 0.3 ? 1.5 : 1
            context.fill(CGRect(x: rect.minX + next() * (rect.width - s), y: rect.minY + 1 + next() * (rect.height - 2 - s), width: s, height: s))
        }
    }

    /// Plain span records, for text Loom lays out itself (a pill's label, a name).
    public static func span(_ piece: TextPiece) -> Value {
        var record: [String: Value] = ["text": .string(piece.text), "size": .num(Double(piece.font.pointSize)), "color": .string(piece.color.hex)]
        if piece.font.weight.rawValue >= LoomShapedFont.Weight.semibold.rawValue { record["weight"] = .string("semibold") }
        else if piece.font.weight.rawValue >= LoomShapedFont.Weight.medium.rawValue { record["weight"] = .string("medium") }
        return .record(record)
    }

    private static func linkRanges(_ pieces: [TextPiece]) -> [(range: NSRange, target: String)] {
        var result: [(range: NSRange, target: String)] = [], offset = 0
        for piece in pieces {
            let count = piece.text.utf16.count
            if let link = piece.link, count > 0 { result.append((NSRange(location: offset, length: count), link)) }
            offset += count
        }
        return result
    }

    struct Paragraph {
        var pieces: [TextPiece]
        /// The piece the paragraph started in: its font and block serve an empty paragraph.
        var template: TextPiece
    }

    /// Splits pieces at line breaks, dropping the breaks.
    static func paragraphs(_ pieces: [TextPiece]) -> [Paragraph] {
        guard let first = pieces.first else { return [] }
        var result = [Paragraph(pieces: [], template: first)]
        for piece in pieces {
            let parts = piece.text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            for (index, part) in parts.enumerated() {
                if index > 0 { result.append(Paragraph(pieces: [], template: piece)) }
                if !part.isEmpty {
                    if result[result.count - 1].pieces.isEmpty { result[result.count - 1].template = piece }
                    result[result.count - 1].pieces.append(piece.with(text: String(part)))
                }
            }
        }
        return result
    }
}

extension Value {
    public static func num<T: BinaryFloatingPoint>(_ x: T) -> Value { .double(Double(x)) }
    public static func num(_ x: Int) -> Value { .int(x) }
}

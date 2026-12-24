import Foundation
import LoomGeometry

/// Files or a picture pasted into a text field. A copied file comes as its path, a copied picture as PNG data.
public struct LoomTextFieldPaste: Equatable {
    public var files: [String]
    public var image: Data?

    public init(files: [String] = [], image: Data? = nil) {
        self.files = files
        self.image = image
    }

    /// Reads the clipboard's files or picture, given by the platform's host. False when it has neither, and then
    /// nothing is called.
    package static var read: ((@escaping (LoomTextFieldPaste) -> Void) -> Bool)?
    package static var isOffered: () -> Bool = { false }
    /// Brings `LoomClipboard.text` up to date with what other programs copied, then calls back.
    package static var refreshText: (@escaping () -> Void) -> Void = { $0() }
}

/// How part of a text field's text is drawn. Where several cover the same text they add up; of two colours the
/// later one shows.
public struct LoomTextFieldStyle: Equatable {
    /// A picture drawn in place of the text it covers, which should be a single character (an emoji). Without an
    /// image it only keeps the room.
    public struct Picture: Equatable {
        public var image: LoomCGImage?
        public var size: CGSize

        public init(image: LoomCGImage?, size: CGSize) {
            self.image = image
            self.size = size
        }
    }

    public var bold = false
    public var italic = false
    public var underline = false
    public var strikethrough = false
    public var monospace = false
    public var color: LoomCGColor?
    public var background: LoomCGColor?
    public var picture: Picture?

    public init(bold: Bool = false, italic: Bool = false, underline: Bool = false, strikethrough: Bool = false, monospace: Bool = false, color: LoomCGColor? = nil, background: LoomCGColor? = nil, picture: Picture? = nil) {
        self.bold = bold
        self.italic = italic
        self.underline = underline
        self.strikethrough = strikethrough
        self.monospace = monospace
        self.color = color
        self.background = background
        self.picture = picture
    }

    mutating func add(_ other: LoomTextFieldStyle) {
        bold = bold || other.bold
        italic = italic || other.italic
        underline = underline || other.underline
        strikethrough = strikethrough || other.strikethrough
        monospace = monospace || other.monospace
        color = other.color ?? color
        background = other.background ?? background
        picture = other.picture ?? picture
    }
}

/// A style over a range of UTF-16 units. It moves with its text through edits, undo and redo. `tag` is the host's
/// own: whatever the span stands for, given back with it.
public struct LoomTextFieldSpan: Equatable {
    public var range: NSRange
    public var style: LoomTextFieldStyle
    public var tag: AnyHashable?
    /// Whether text typed right after the span joins it, as it does for bold and does not for a link.
    public var growsAtEnd: Bool

    public init(range: NSRange, style: LoomTextFieldStyle, tag: AnyHashable? = nil, growsAtEnd: Bool = true) {
        self.range = range
        self.style = style
        self.tag = tag
        self.growsAtEnd = growsAtEnd
    }

    func clamped(to length: Int) -> LoomTextFieldSpan? {
        let start = min(max(range.location, 0), length), end = min(range.location + range.length, length)
        guard end > start else { return nil }
        var span = self
        span.range = NSRange(location: start, length: end - start)
        return span
    }

    /// The span after `edit` became `length` units; `typed` text joins a span that grows. A picture whose text is
    /// touched is gone.
    func moved(by edit: NSRange, _ length: Int, typed: Bool) -> LoomTextFieldSpan? {
        let start = range.location, end = start + range.length
        let from = edit.location, to = from + edit.length, shift = length - edit.length
        func cut(_ lower: Int, _ upper: Int) -> LoomTextFieldSpan {
            var span = self
            span.range = NSRange(location: lower, length: upper - lower)
            return span
        }
        if to <= start { return cut(start + shift, end + shift) }
        let before = start < min(end, from), after = max(start, to) < end
        if style.picture != nil { return from >= end ? self : nil }
        if before, after { return cut(start, end + shift) }
        if typed, growsAtEnd, length > 0, before ? from <= end : from < end && start <= from {
            return cut(min(start, from), after ? end + shift : from + length)
        }
        if before { return cut(start, min(end, from)) }
        return after ? cut(max(start, to) + shift, end + shift) : nil
    }

    /// What is left of the span outside a range: nothing, one piece or two.
    package func pieces(outside hole: NSRange) -> [LoomTextFieldSpan] {
        let end = range.location + range.length, holeEnd = hole.location + hole.length
        guard hole.length > 0, hole.location < end, holeEnd > range.location else { return [self] }
        return [(range.location, min(end, hole.location)), (max(range.location, holeEnd), end)].compactMap { lower, upper in
            guard upper > lower, style.picture == nil else { return nil }
            var span = self
            span.range = NSRange(location: lower, length: upper - lower)
            return span
        }
    }
}

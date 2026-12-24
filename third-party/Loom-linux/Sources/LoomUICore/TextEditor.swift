import Foundation

/// What an edit replaced: `range` is in UTF-16 units of the text before it, `text` is what stands there now. An edit
/// that leaves the text alone has an empty range and no text.
public struct LoomTextFieldChange: Equatable {
    public var range: NSRange
    public var text: String

    public init(range: NSRange, text: String) {
        self.range = range
        self.text = text
    }
}

package struct LoomTextEditor {
    package enum Step {
        case character
        case word
    }

    private struct State {
        var text: String
        var spans: [LoomTextFieldSpan]
        var anchor: Int
        var head: Int
        var reach = Reach()
    }

    /// The part of the text that differs between two states: `start..<before` in this one, `start..<after` in the
    /// one it leads to.
    private struct Reach {
        var start = 0
        var before = 0
        var after = 0
        var isEmpty = true

        var reversed: Reach { Reach(start: start, before: after, after: before, isEmpty: isEmpty) }

        mutating func add(_ range: NSRange, _ length: Int) {
            let end = range.location + range.length
            guard !isEmpty else {
                self = Reach(start: range.location, before: end, after: range.location + length, isEmpty: false)
                return
            }
            let covered = max(after, end)
            start = min(start, range.location)
            before += covered - after
            after = covered + length - range.length
        }
    }

    private enum Edit {
        case typing
        case deleting
        case composing
    }

    private enum Kind {
        case newline
        case space
        case word
        case symbol
    }

    private static let undoLimit = 100

    package private(set) var text = ""
    package private(set) var spans: [LoomTextFieldSpan] = []
    package private(set) var anchor = 0
    package private(set) var head = 0
    package var multiline = false
    private var done: [State] = []
    private var undone: [State] = []
    private var current: Edit?
    private var composing = false
    private var changes: [LoomTextFieldChange] = []

    package init() {}

    /// Whether the changes not yet taken touch the text, not only its styles.
    package var changesText: Bool { changes.contains { $0.range.length > 0 || !$0.text.isEmpty } }

    package mutating func takeChanges() -> [LoomTextFieldChange] {
        defer { changes = [] }
        return changes
    }

    package var length: Int { text.utf16.count }

    package var selection: NSRange { NSRange(location: min(anchor, head), length: abs(anchor - head)) }

    package var hasSelection: Bool { anchor != head }

    package var selectedText: String { String(text[span(selection)]) }

    package var canUndo: Bool { !done.isEmpty }

    package var canRedo: Bool { !undone.isEmpty }

    private func index(_ offset: Int) -> String.Index { String.Index(utf16Offset: offset, in: text) }

    private func span(_ range: NSRange) -> Range<String.Index> {
        index(range.location)..<index(range.location + range.length)
    }

    private func aligned(_ offset: Int) -> Int {
        guard offset > 0, offset < length else { return min(max(offset, 0), length) }
        return text.index(before: text.index(after: index(offset))).utf16Offset(in: text)
    }

    private func after(_ offset: Int) -> Int {
        offset < length ? text.index(after: index(offset)).utf16Offset(in: text) : length
    }

    private func before(_ offset: Int) -> Int {
        offset > 0 ? text.index(before: index(offset)).utf16Offset(in: text) : 0
    }

    private func kind(at offset: Int) -> Kind {
        let character = text[index(offset)]
        if character.isNewline { return .newline }
        if character.isWhitespace { return .space }
        return character.isLetter || character.isNumber || "_'\u{2019}".contains(character) ? .word : .symbol
    }

    package func next(_ offset: Int, _ step: Step) -> Int {
        guard offset < length else { return length }
        let kind = kind(at: offset)
        guard step == .word, kind != .newline else { return after(offset) }
        var at = offset
        if kind != .space {
            while at < length, self.kind(at: at) == kind { at = after(at) }
        }
        while at < length, self.kind(at: at) == .space { at = after(at) }
        return at
    }

    package func previous(_ offset: Int, _ step: Step) -> Int {
        guard offset > 0 else { return 0 }
        guard step == .word, kind(at: before(offset)) != .newline else { return before(offset) }
        var at = offset
        while at > 0, kind(at: before(at)) == .space { at = before(at) }
        guard at > 0 else { return 0 }
        let kind = kind(at: before(at))
        guard kind != .newline else { return at }
        while at > 0, self.kind(at: before(at)) == kind { at = before(at) }
        return at
    }

    package func character(at offset: Int) -> NSRange {
        let start = aligned(offset)
        return NSRange(location: start, length: after(start) - start)
    }

    package func word(at offset: Int) -> NSRange {
        let offset = aligned(offset)
        var start = offset
        if start == length || kind(at: start) == .newline {
            guard start > 0, kind(at: before(start)) != .newline else { return NSRange(location: offset, length: 0) }
            start = before(start)
        }
        let kind = kind(at: start)
        var end = after(start)
        while start > 0, self.kind(at: before(start)) == kind { start = before(start) }
        while end < length, self.kind(at: end) == kind { end = after(end) }
        return NSRange(location: start, length: end - start)
    }

    package func paragraph(at offset: Int) -> NSRange {
        var start = aligned(offset), end = start
        while start > 0, kind(at: before(start)) != .newline { start = before(start) }
        while end < length, kind(at: end) != .newline { end = after(end) }
        return NSRange(location: start, length: end - start)
    }

    package mutating func select(from anchor: Int, to head: Int) {
        self.anchor = aligned(anchor)
        self.head = aligned(head)
        current = nil
    }

    package mutating func selectAll() {
        select(from: 0, to: length)
    }

    package mutating func move(to offset: Int, extending: Bool) {
        select(from: extending ? anchor : offset, to: offset)
    }

    package mutating func move(forward: Bool, _ step: Step, extending: Bool) {
        if hasSelection, !extending, step == .character {
            move(to: forward ? max(anchor, head) : min(anchor, head), extending: false)
        } else {
            move(to: forward ? next(head, step) : previous(head, step), extending: extending)
        }
    }

    package mutating func setText(_ text: String) {
        guard text != self.text else { return }
        let offset = head == length ? Int.max : head
        let old = Array(self.text.unicodeScalars), new = Array(text.unicodeScalars)
        var start = 0, end = 0
        while start < min(old.count, new.count), old[start] == new[start] { start += 1 }
        while end < min(old.count, new.count) - start, old[old.count - 1 - end] == new[new.count - 1 - end] { end += 1 }
        func units(_ scalars: ArraySlice<Unicode.Scalar>) -> Int { scalars.reduce(0) { $0 + UTF16.width($1) } }
        var inserted = String.UnicodeScalarView()
        inserted.append(contentsOf: new[start..<new.count - end])
        let change = LoomTextFieldChange(range: NSRange(location: units(old[..<start]), length: units(old[start..<old.count - end])), text: String(inserted))
        changes.append(change)
        spans = spans.compactMap { $0.moved(by: change.range, change.text.utf16.count, typed: false) }
        self.text = text
        done = []
        undone = []
        select(from: offset, to: offset)
    }

    @discardableResult
    package mutating func insert(_ string: String) -> Bool {
        let string = sanitized(string)
        guard let first = string.first else { return false }
        let typed = string.count == 1 && !hasSelection
        let startsWord = head > 0 && !first.isWhitespace && text[index(before(head))].isWhitespace
        record(typed ? .typing : nil, apart: startsWord)
        replace(selection, with: string)
        return true
    }

    @discardableResult
    package mutating func delete(forward: Bool, _ step: Step) -> Bool {
        if hasSelection {
            record(nil)
            replace(selection, with: "")
            return true
        }
        let other = forward ? next(head, step) : previous(head, step)
        guard other != head else { return false }
        record(step == .character ? .deleting : nil)
        replace(NSRange(location: min(head, other), length: abs(head - other)), with: "")
        return true
    }

    package mutating func beginComposition() {
        composing = true
        current = nil
    }

    package mutating func endComposition() {
        composing = false
        if current == .composing, done.last?.text == text { done.removeLast() }
        current = nil
    }

    package mutating func replace(_ range: NSRange, with string: String, selecting selection: NSRange) {
        let start = min(max(range.location, 0), length)
        let end = min(max(start, range.location + range.length), length)
        record(composing ? .composing : nil)
        replace(NSRange(location: start, length: end - start), with: sanitized(string))
        place(selection)
    }

    /// Replaces a range as one step of its own, with the caret after the new text. `spans` are the new text's own,
    /// counted from its start; without them it is styled as typed text is.
    package mutating func edit(_ range: NSRange, with string: String, spans new: [LoomTextFieldSpan]? = nil) {
        let start = min(max(range.location, 0), length)
        let end = min(max(start, range.location + range.length), length)
        record(nil)
        let string = sanitized(string)
        replace(NSRange(location: start, length: end - start), with: string, typed: new == nil)
        for var span in (new ?? []).compactMap({ $0.clamped(to: string.utf16.count) }) {
            span.range.location += start
            spans.append(span)
        }
    }

    /// Restyles the text as one step.
    @discardableResult
    package mutating func style(_ new: [LoomTextFieldSpan]) -> Bool {
        let new = new.compactMap { $0.clamped(to: length) }
        guard new != spans else { return false }
        record(nil)
        spans = new
        changes.append(LoomTextFieldChange(range: NSRange(location: 0, length: 0), text: ""))
        return true
    }

    package mutating func place(_ selection: NSRange) {
        anchor = aligned(selection.location)
        head = aligned(selection.location + selection.length)
        if !composing { current = nil }
    }

    @discardableResult
    package mutating func undo() -> Bool {
        guard let state = done.popLast() else { return false }
        undone.append(State(text: text, spans: spans, anchor: anchor, head: head, reach: state.reach.reversed))
        restore(state)
        return true
    }

    @discardableResult
    package mutating func redo() -> Bool {
        guard let state = undone.popLast() else { return false }
        done.append(State(text: text, spans: spans, anchor: anchor, head: head, reach: state.reach.reversed))
        restore(state)
        return true
    }

    private mutating func restore(_ state: State) {
        let reach = state.reach
        let units = Array(state.text.utf16)[reach.start..<reach.before]
        changes.append(LoomTextFieldChange(range: NSRange(location: reach.start, length: reach.after - reach.start), text: String(decoding: units, as: UTF16.self)))
        text = state.text
        spans = state.spans
        anchor = state.anchor
        head = state.head
        current = nil
    }

    private mutating func record(_ edit: Edit?, apart: Bool = false) {
        if edit == nil || edit != current || apart {
            done.append(State(text: text, spans: spans, anchor: anchor, head: head))
            if done.count > Self.undoLimit { done.removeFirst() }
        }
        undone = []
        current = edit
    }

    private mutating func replace(_ range: NSRange, with string: String, typed: Bool = true) {
        let length = string.utf16.count
        spans = spans.compactMap { $0.moved(by: range, length, typed: typed) }
        text.replaceSubrange(span(range), with: string)
        changes.append(LoomTextFieldChange(range: range, text: string))
        if !done.isEmpty { done[done.count - 1].reach.add(range, length) }
        let end = range.location + string.utf16.count
        let start = aligned(end)
        head = start == end ? end : after(start)
        anchor = head
    }

    private func sanitized(_ string: String) -> String {
        var string = string[...]
        if !multiline {
            while string.last?.isNewline == true { string.removeLast() }
        }
        var out = ""
        for character in string {
            if character.isNewline {
                out.append(multiline ? "\n" : " ")
            } else if character == "\t" {
                out.append(multiline ? "\t" : " ")
            } else if character.unicodeScalars.contains(where: { $0.properties.generalCategory != .control }) {
                out.append(character)
            }
        }
        return out
    }
}

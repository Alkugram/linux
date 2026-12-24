import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// What the composer's field stands on: a text with its formatting, a selection and undo. `LoomComposerText` is the
/// field on screen; `PlainComposerText` holds the same in memory, for a field that has no view, and for tests. All
/// places are UTF-16 units.
public protocol ComposerText: AnyObject {
    var content: FormattedText { get }
    /// The selected text; empty at the caret.
    var selection: Range<Int> { get set }
    /// The caret in the view's coordinates; nil where there is none to show.
    var caretRect: CGRect? { get }
    func focus()
    /// Another text altogether (a draft, a message to edit, nothing): there is no undo back from it, and the caret is at its end.
    func load(_ content: FormattedText)
    /// The same text formatted or changed all over, as one undo step.
    func apply(_ content: FormattedText, selection: Range<Int>)
    /// One undo step; the caret goes after the new text, which has only the formatting it brings.
    func replace(_ range: Range<Int>, with new: FormattedText)
    /// As if typed: the selection goes, and the text takes the formatting it is typed in.
    func type(_ text: String)
    /// The styles the next typed letters get instead of their neighbour's; nil again once they are typed or the caret moves.
    var typing: Set<TextStyle>? { get set }
    /// The text or its formatting changed, whoever did it; then the selection, if it moved.
    var onChange: (() -> Void)? { get set }
    var onSelection: (() -> Void)? { get set }
}

public final class PlainComposerText: ComposerText {
    private struct State { var content: FormattedText; var selection: Range<Int> }
    private var state = State(content: FormattedText(), selection: 0..<0)
    private var undone: [State] = [], done: [State] = []
    public var typing: Set<TextStyle>?
    public var onChange: (() -> Void)?
    public var onSelection: (() -> Void)?

    public init() {}

    public var content: FormattedText { state.content }
    public var caretRect: CGRect? { nil }
    public func focus() {}
    public var selection: Range<Int> {
        get { state.selection }
        set {
            let new = newValue.clamped(to: 0..<state.content.length)
            guard new != state.selection else { return }
            state.selection = new
            typing = nil
            onSelection?()
        }
    }

    public func load(_ content: FormattedText) {
        typing = nil
        done = []
        undone = []
        guard content != state.content else { return }
        state = State(content: content, selection: content.length..<content.length)
        onChange?()
    }

    public func apply(_ content: FormattedText, selection: Range<Int>) { change(State(content: content, selection: selection.clamped(to: 0..<content.length))) }

    public func replace(_ range: Range<Int>, with new: FormattedText) {
        let now = state.content, end = range.lowerBound + new.length
        change(State(content: now.slice(0, range.lowerBound) + new + now.slice(range.upperBound, now.length), selection: end..<end))
    }

    public func type(_ text: String) {
        let range = selection, now = state.content
        if let styles = typing, range.isEmpty, !text.isEmpty {
            let new = now.slice(0, range.lowerBound) + FormattedText(text) + now.slice(range.lowerBound, now.length), end = range.lowerBound + text.utf16.count
            change(State(content: new.restyled(range.lowerBound..<end, styles), selection: end..<end))
            return
        }
        let inside = now.runs.filter { $0.style.grows && $0.range.lowerBound < range.lowerBound && $0.range.upperBound >= range.lowerBound || !range.isEmpty && $0.style.grows && $0.range.contains(range.lowerBound) }
        replace(range, with: FormattedText(text, runs: inside.map { TextRun($0.style, 0..<text.utf16.count) }))
        state.content = state.content.formatted
    }

    private func change(_ new: State) {
        guard new.content != state.content else { selection = new.selection; return }
        typing = nil
        done.append(state)
        undone = []
        state = new
        onChange?()
    }

    public func undo() { if let last = done.popLast() { undone.append(state); state = last; onChange?() } }
    public func redo() { if let last = undone.popLast() { done.append(state); state = last; onChange?() } }
}

/// A text field of a Loom document. The document has the plain text in a state (its binding); the formatting lives in
/// the field as styled ranges (`LoomTextEditing.spans`), each tagged with its `TextStyle`, so typing, undo and redo
/// carry it along. While the document shows no field (a channel one cannot write to, before the first layout) the
/// text and formatting are kept here and put in when the field appears.
public final class LoomComposerText: ComposerText {
    public struct Look {
        public var text: LoomCGColor
        public var accent: LoomCGColor
        public init(text: LoomCGColor, accent: LoomCGColor) { self.text = text; self.accent = accent }
    }

    unowned let view: LoomView
    public let editing: LoomTextEditing
    private let id: String, state: String
    public var look: Look { didSet { if !content.runs.isEmpty { restyle(content) } } }
    public var onChange: (() -> Void)?
    public var onSelection: (() -> Void)?

    /// The text as last seen or set, and as observers last heard of it.
    private var known = FormattedText(), told = FormattedText()
    /// `known`'s formatting is not in the field yet.
    private var waits = false
    /// Several steps make one change.
    private var steps = 0
    private weak var field: LoomResponder?

    public init(_ view: LoomView, id: String, state: String = "draft", look: Look) {
        self.view = view
        self.id = id
        self.state = state
        self.look = look
        editing = view.textEditing(id)
        editing.selectsAllOnFocus = false
        editing.onChange = { [weak self] change in self?.fieldChanged(change) }
        editing.onSelectionChange = { [weak self] in
            guard let self, self.steps == 0 else { return }
            // Typing moves the caret too, and is told apart by the text.
            if self.editing.text == self.known.text { self.typing = nil }
            self.onSelection?()
        }
    }

    private var draft: String { view.runtime.value(of: state)?.asString ?? "" }
    private func write(_ text: String) { view.runtime.set(state, .string(text)) }

    public var content: FormattedText {
        let text = draft
        if !waits, editing.isAvailable, field === view.textInputResponder(id: id), editing.text == text {
            return FormattedText(text, runs: editing.spans.compactMap { span in
                (span.tag?.base as? TextStyle).map { TextRun($0, span.range.location..<NSMaxRange(span.range)) }
            })
        }
        return text == known.text ? known : known.edited(to: text)
    }

    public var selection: Range<Int> {
        get {
            guard editing.isAvailable, editing.text == draft else { let end = draft.utf16.count; return end..<end }
            let range = editing.selection
            return range.location..<NSMaxRange(range)
        }
        set { if editing.isAvailable { editing.selection = NSRange(newValue.clamped(to: 0..<editing.text.utf16.count)) } }
    }

    public var caretRect: CGRect? { editing.isAvailable ? editing.caretRect : nil }
    public func focus() {
        if !editing.isAvailable { view.updateNow() }
        editing.focus()
    }

    private func spans(_ content: FormattedText) -> [LoomTextFieldSpan] {
        content.runs.map { LoomTextFieldSpan(range: NSRange($0.range), style: style($0.style), tag: AnyHashable($0.style), growsAtEnd: $0.style.grows) }
    }

    /// The side of a custom emoji, and the room it takes in a line.
    public static let emojiSize = CGSize(width: 18, height: 16)

    private func style(_ style: TextStyle) -> LoomTextFieldStyle {
        switch style {
        case .bold: return LoomTextFieldStyle(bold: true)
        case .italic: return LoomTextFieldStyle(italic: true)
        case .underline: return LoomTextFieldStyle(underline: true)
        case .strikethrough: return LoomTextFieldStyle(strikethrough: true)
        case .code: return LoomTextFieldStyle(monospace: true)
        case .pre: return LoomTextFieldStyle(monospace: true, background: look.text.copy(alpha: 0.08))
        case .spoiler: return LoomTextFieldStyle(background: look.text.copy(alpha: 0.25))
        case .quote: return LoomTextFieldStyle(background: look.accent.copy(alpha: 0.15))
        case .link, .mention, .date: return LoomTextFieldStyle(color: look.accent)
        case .customEmoji: return LoomTextFieldStyle(picture: .init(image: nil, size: Self.emojiSize))
        }
    }

    private func together(_ body: () -> Void) {
        steps += 1
        body()
        steps -= 1
        changed()
    }

    /// A key for the field, as if it had been pressed there.
    public func press(_ event: LoomInputEvent) { view.textInputResponder(id: id)?.keyDown(with: event) }

    /// A text copied with its formatting, about to be pasted: the clipboard carries plain text only.
    public var returning = FormattedText()
    public var typing: Set<TextStyle>?

    private func fieldChanged(_ change: LoomTextFieldChange) {
        let back = returning, styles = typing
        typing = nil
        if steps == 0, let styles, change.range.length == 0, !change.text.isEmpty {
            let start = change.range.location, now = content, styled = now.restyled(start..<start + change.text.utf16.count, styles)
            if styled != now { restyle(styled); return }
        }
        if steps == 0, !back.runs.isEmpty, change.text == back.text {
            returning = FormattedText()
            let now = content, start = change.range.location
            let styled = FormattedText(now.text, runs: now.runs + back.runs.map { TextRun($0.style, $0.range.lowerBound + start..<$0.range.upperBound + start) })
            if styled != now { restyle(styled); return }
        }
        changed()
    }

    /// The place in the text nearest to a point of the view.
    public func offset(at point: CGPoint) -> Int {
        let text = content.text, length = text.utf16.count
        var best = (distance: CGFloat.infinity, offset: length)
        func consider(_ x: CGFloat, _ rect: CGRect, _ offset: Int) {
            let dy = point.y < rect.minY ? rect.minY - point.y : point.y > rect.maxY ? point.y - rect.maxY : 0
            let distance = dy * 1000 + abs(point.x - x)
            if distance < best.distance { best = (distance, offset) }
        }
        var index = text.startIndex, at = 0
        while index < text.endIndex {
            let next = text.index(after: index), size = text[index..<next].utf16.count
            for rect in editing.rects(for: NSRange(location: at, length: size)) {
                consider(rect.minX, rect, at)
                consider(rect.maxX, rect, at + size)
            }
            index = next
            at += size
        }
        return best.offset
    }

    private func changed() {
        guard steps == 0 else { return }
        let now = content
        known = now
        guard now != told else { return }
        told = now
        onChange?()
    }

    public func load(_ content: FormattedText) {
        typing = nil
        let content = content.formatted
        guard content != self.content else { return }
        together {
            known = content
            waits = !content.runs.isEmpty
            // The document's own write forgets undo and keeps the formatting of what it leaves: the text goes in with
            // one character more, is formatted, and loses it again.
            guard waits else { write(content.text); return }
            write(content.text + "\u{200B}")
            view.updateNow()
            if editing.isAvailable, editing.text == content.text + "\u{200B}" {
                field = view.textInputResponder(id: id)
                editing.spans = spans(content)
                waits = false
            }
            write(content.text)
            view.updateNow()
        }
    }

    /// Formats without changing the text.
    private func restyle(_ content: FormattedText) {
        together {
            known = content
            waits = true
            if editing.isAvailable, editing.text == content.text {
                field = view.textInputResponder(id: id)
                waits = false
                editing.spans = spans(content)
            }
        }
    }

    public func apply(_ content: FormattedText, selection: Range<Int>) {
        let content = content.formatted
        if content.text == draft {
            restyle(content)
        } else {
            guard editing.isAvailable, editing.text == draft else { load(content); return }
            together {
                known = content
                editing.set(content.text, spans: spans(content))
            }
        }
        self.selection = selection
    }

    public func replace(_ range: Range<Int>, with new: FormattedText) {
        guard editing.isAvailable, editing.text == draft, !waits else {
            let now = content
            load(now.slice(0, range.lowerBound) + new + now.slice(range.upperBound, now.length))
            return
        }
        together { editing.replace(NSRange(range), with: new.text, spans: spans(new)) }
    }

    public func type(_ text: String) {
        focus()
        guard editing.isAvailable, editing.text == draft else { load(content + FormattedText(text)); return }
        editing.insert(text)
    }

    /// After each update of the document: a field that has just appeared gets the formatting, and a text the document
    /// changed without a field is told.
    public func viewUpdated() {
        guard steps == 0 else { return }
        if editing.isAvailable {
            let now = view.textInputResponder(id: id)
            if now !== field {
                field = now
                waits = !known.runs.isEmpty
            }
            if waits, editing.text == known.text { restyle(known) }
        }
        changed()
    }
}

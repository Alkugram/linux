#if LOOM_OWN_LAYERS
import Foundation
import LoomPlatform
import LoomCore
import LoomGeometry

/// A text field of a page as its host edits it: selection, caret and what changed. It stands for the field's id, so
/// it can be asked for before the field exists and stays when the page makes the field anew. Offsets are UTF-16
/// units; rectangles are in the `LoomView`'s coordinates. A masked or secret field is never reached this way.
public final class LoomTextEditing {
    public let id: String
    /// Called after every change of the text, whoever made it: typing, undo, the host or the page. The page's
    /// binding already has the new text.
    public var onChange: ((LoomTextFieldChange) -> Void)?
    /// Called when the selection, the caret's rectangle or the scroll offset changes, after `onChange`.
    public var onSelectionChange: (() -> Void)?
    /// Called when files or a picture are pasted, a moment after the key: they are read from another program. Return
    /// false to let the clipboard's text, if any, be pasted instead.
    public var onPaste: ((LoomTextFieldPaste) -> Bool)?
    /// Whether focusing the field selects its text, as a form's field does. A message field keeps its caret instead.
    public var selectsAllOnFocus = true
    private weak var view: LoomView?
    private var told: (selection: NSRange, caret: CGRect, scroll: CGPoint)?

    init(id: String, view: LoomView) {
        self.id = id
        self.view = view
    }

    var field: LoomFieldView? {
        guard let view, let e = view.textInputElement(id: id), e.style.secretField.isEmpty, let field = view.editor(for: e), !field.isSecure else { return nil }
        return field
    }

    /// Whether the page has the field now.
    public var isAvailable: Bool { field != nil }

    public var isFocused: Bool { field?.isEditing ?? false }

    @discardableResult
    public func focus() -> Bool { view?.focusField(id: id) ?? false }

    public var text: String { field?.stringValue ?? "" }

    /// The selected range; empty at the caret. Setting it puts the caret at its end and scrolls to it.
    public var selection: NSRange {
        get { field?.editor.selection ?? NSRange(location: 0, length: 0) }
        set {
            guard let field else { return }
            field.endComposition()
            field.selectInput(newValue)
        }
    }

    /// The end of the selection that moves, where typed text would go.
    public var caret: Int { field?.editor.head ?? 0 }

    public var caretRect: CGRect? {
        guard let view, let field else { return nil }
        return field.convert(field.caretFrame, to: view)
    }

    /// One rectangle per line of the range, not clipped to the field.
    public func rects(for range: NSRange) -> [CGRect] {
        guard let view, let field else { return [] }
        return field.textRects(range).map { field.convert($0, to: view) }
    }

    public var scrollOffset: CGPoint { field?.scrollOffset ?? .zero }

    /// The styles of the text, moved along with every edit, undo and redo. Setting them is one undo step; a masked
    /// field has none. The page's own writes keep the styles of the text they leave as it is.
    public var spans: [LoomTextFieldSpan] {
        get { field?.editor.spans ?? [] }
        set { field?.style(newValue) }
    }

    /// Takes styles off a range, as one undo step, splitting those that reach past it.
    public func removeSpans(in range: NSRange, where matches: (LoomTextFieldSpan) -> Bool = { _ in true }) {
        spans = spans.flatMap { matches($0) ? $0.pieces(outside: range) : [$0] }
    }

    /// Replaces a range as one undo step and puts the caret after the new text. `spans` are the new text's styles,
    /// counted from its start, and it takes no others from the text it replaces; without them it is styled as typed
    /// text is.
    public func replace(_ range: NSRange, with text: String, spans: [LoomTextFieldSpan]? = nil) {
        field?.replace(range, with: text, spans: spans)
    }

    /// Replaces everything, as one change: a draft, a message to edit.
    public func set(_ text: String, spans: [LoomTextFieldSpan] = []) {
        guard let field, field.stringValue != text || self.spans != spans else { return }
        field.replace(NSRange(location: 0, length: field.editor.length), with: text, spans: spans)
    }

    /// Replaces the selection, as if typed.
    public func insert(_ text: String, spans: [LoomTextFieldSpan]? = nil) { replace(selection, with: text, spans: spans) }

    func fieldMoved() {
        guard let field, let caret = caretRect else { return }
        let now = (selection: field.editor.selection, caret: caret, scroll: field.scrollOffset)
        if let told, told == now { return }
        told = now
        onSelectionChange?()
    }
}

extension LoomView {
    /// The host's side of the text field with this id.
    public func textEditing(_ id: String) -> LoomTextEditing {
        if let editing = textEditings[id] { return editing }
        let editing = LoomTextEditing(id: id, view: self)
        textEditings[id] = editing
        return editing
    }

    /// Bold text is wider and pictures are taller: a field that grows with its text is measured again.
    func fieldRestyled(_ field: LoomFieldView) {
        guard field.wraps, let e = element(of: field) else { return }
        pendingHostTextLayout[ObjectIdentifier(e)] = e
        loomRuntimeNeedsFlush(runtime)
    }

    func textEditing(of field: LoomFieldView) -> LoomTextEditing? {
        textEditings.values.first { $0.field === field }
    }
}
#endif

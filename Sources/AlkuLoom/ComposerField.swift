import AlkuCore
import Foundation
import TDClient

/// The composer's text field as the rest of the client uses it: its text with TDLib entities, the selection, replacing
/// and inserting. Drafts, emoji, mentions and formatting go through this, never through the document's `draft` state.
/// What it stands on is a `ComposerText`: the field on screen, or a text in memory until the host gives one.
public final class ComposerField {
    public var source: ComposerText {
        didSet {
            let content = oldValue.content
            oldValue.onChange = nil
            oldValue.onSelection = nil
            listen()
            if !content.isEmpty { source.load(content) }
        }
    }
    private var observers: [(FormattedText) -> Void] = []
    private var selectionObservers: [() -> Void] = []

    public init(_ source: ComposerText = PlainComposerText()) {
        self.source = source
        listen()
    }

    private func listen() {
        source.onChange = { [weak self] in
            guard let self else { return }
            let now = self.content
            for body in self.observers { body(now) }
        }
        source.onSelection = { [weak self] in for body in self?.selectionObservers ?? [] { body() } }
    }

    /// What the field holds now.
    public var content: FormattedText {
        get { source.content }
        set { set(newValue) }
    }

    public var text: String { source.content.text }
    public var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    public var selection: Range<Int> {
        get { source.selection }
        set { source.selection = newValue }
    }
    /// The styles the next typed letters get (ComposerText.typing).
    public var typing: Set<TextStyle>? {
        get { source.typing }
        set { source.typing = newValue }
    }
    /// Where typed text goes.
    public var caret: Int { source.selection.upperBound }
    public func focus() { source.focus() }

    /// Replaces everything (a draft, an edited message's text, a hashtag from a link).
    public func set(_ content: FormattedText) { source.load(content) }
    public func set(_ text: String) { set(FormattedText(text)) }
    public func clear() { set(FormattedText()) }

    /// Puts text at the caret, as if typed.
    public func insert(_ text: String) { source.type(text) }

    /// Puts text with entities at the caret (a custom emoji).
    public func insert(_ new: FormattedText) {
        source.focus()
        source.replace(selection, with: new)
    }

    /// A custom emoji; `alt` is the emoji it stands for.
    public func insert(customEmoji id: Int64, alt: String) {
        let alt = alt.isEmpty ? "⭐" : alt
        insert(FormattedText(alt, runs: [TextRun(.customEmoji(id), 0..<alt.utf16.count)]))
    }

    /// Replaces UTF-16 units `range` (a "@na" being completed); the caret goes after the new text.
    public func replace(_ range: Range<Int>, with new: FormattedText) {
        source.replace(range, with: new)
        source.focus()
    }

    /// Changes the text or its formatting as one undo step.
    public func apply(_ content: FormattedText, selection: Range<Int>) { source.apply(content, selection: selection) }

    /// Called after every change, whoever made it.
    public func onChange(_ body: @escaping (FormattedText) -> Void) { observers.append(body) }
    /// Called when the caret or the selection moved.
    public func onSelection(_ body: @escaping () -> Void) { selectionObservers.append(body) }
}

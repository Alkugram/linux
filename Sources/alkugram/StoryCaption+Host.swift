import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// The caption of a story: the chat's kind of field (LoomComposerText, with its formatting and custom emoji) on
/// alkugram.preview.caption.loom, and the emoji popover for it. The composer, the repost page and the window for a posted
/// story's caption have one each.
final class StoryCaption {
    let view: LoomView
    private(set) var field = ComposerField()
    /// Where it is shown: the formatting keys and menu ask for it (Formatting+Host.swift).
    weak var modal: Modal?
    private let app: AppContext
    private static weak var last: StoryCaption?

    static func shown(in modal: Modal?) -> StoryCaption? { last.flatMap { $0.modal != nil && $0.modal === modal ? $0 : nil } }

    init?(_ app: AppContext, theme: LoomTheme? = nil) {
        guard let view = try? app.makeView("alkugram.preview.caption", libraries: Screens.declarations([])) else { return nil }
        self.app = app
        self.view = view
        if let theme { view.theme = theme }
        view.runtime.set("ph", .string(app.strings("PreviewSender.CaptionPlaceholder", fallback: "Add a caption...")))
        Self.last = self
    }

    /// Makes `field` the text of the view.
    func attach(_ field: ComposerField) {
        self.field = field
        var look = composerLook(app.palette)
        if let ink = view.theme.colors["text"] { look.text = ink }
        let text = LoomComposerText(view, id: "preview.caption", look: look), emoji = ComposerEmoji(text, view: view, id: "preview.caption")
        field.source = text
        field.onChange { _ in emoji.update() }
        field.onSelection { emoji.update() }
        let updated = view.onUpdate
        view.onUpdate = { metrics in
            updated?(metrics)
            text.viewUpdated()
            emoji.update()
        }
        view.hostedLayers = { customEmoji.hostedLayer($0) }
        MainActor.assumeIsolated { emojiSwap?.attach(field, text, view: view, id: "preview.caption") }
    }

    /// The emoji over a button of `view`.
    func openEmoji(over view: LoomView, _ id: String) {
        guard let popover = emojiPopover, let element = view.element(id: id) else { return }
        let box = app.shell.convert(view.convert(view.absoluteFrame(element), to: nil), from: nil)
        popover.open(over: box) { [field] text, custom in
            if let custom { field.insert(customEmoji: custom, alt: text) } else { field.insert(text) }
            LoomTransaction.flush()
        }
    }

    /// A window with the caption of a posted story.
    func edit(_ caption: FormattedText, title: String, limit: Int, save: @escaping (FormattedText) async -> Void, closed: @escaping () -> Void) {
        attach(ComposerField())
        let modals = app.modals, control = EmbeddedView(view)
        let window = modals.open("alkugram.story.caption", title: title, button: app.strings("Modal.Save", fallback: "Save")) { [self] _ in
            emojiPopover?.close()
            MainActor.assumeIsolated { emojiSwap?.close() }
            view.onEmit = nil
            closed()
        }
        modal = window
        window?.view.media = { element, _ in element.style.image == "storyCaption:field" ? control : nil }
        window?.onEmit = { [weak self, weak window] name, _ in if name == "emoji", let view = window?.view { self?.openEmoji(over: view, "emojiButton") } }
        let send = { [weak window, field, strings = app.strings] in
            let text = field.content.trimmed
            guard text.length <= limit else { modals.info(text: strings.plural("Story.PrivacyModalController.CaptionLimit", limit)); return }
            window?.finish(nil)
            Task { @MainActor in await save(text) }
        }
        window?.onPrimary = { send(); return true }
        view.onEmit = { name, _ in if name == "submit" { send() } }
        let updated = view.onUpdate
        view.onUpdate = { [weak view, weak window] metrics in
            updated?(metrics)
            if case let .record(size)? = view?.runtime.value(of: "geo"), let height = size["height"]?.asDouble { window?.view.runtime.set("h", .num(max(37, min(115, height + 10)))) }
        }
        field.set(caption)
        window?.view.updateNow()
        field.focus()
    }
}

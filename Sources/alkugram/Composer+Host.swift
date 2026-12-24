import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The composer's host side (parity P2): the growing field, and later in this file's neighbours the preview before
/// sending (Preview+Host.swift), polls and other attachments, scheduled messages. Command line:
///   --type <text>      types into the field (\n: a new line)
///   --submit           presses the send button with real pointer events, demo mode only
func installComposer(_ app: AppContext, input: LoomView) {
    let pane = app.pane, field = app.pane.field
    let text = LoomComposerText(input, id: "chat.input.text", look: composerLook(app.palette))
    field.source = text
    app.onTheme { text.look = composerLook($0) }
    let flight = SendFlight(app.historyMotion, history: app.history, in: app.shell, composer: input)
    pane.onLeaving = { [weak text] in
        guard let text else { return }
        flight.launch(field: "chat.input.text", first: text.editing.rects(for: NSRange(location: 0, length: 1)).first)
    }
    app.launchMedia = { flight.launchMedia(at: $0) }
    app.launchVoice = { flight.launchVoice(from: $0, centre: $1) }
    let emoji = ComposerEmoji(text, view: input)
    field.onChange { _ in emoji.update() }
    field.onSelection { emoji.update() }
    let updated = input.onUpdate
    input.onUpdate = { [unowned input] metrics in
        updated?(metrics)
        if case let .record(size)? = input.runtime.value(of: "geo"), let height = size["height"]?.asDouble { pane.setFieldHeight(CGFloat(height) - 2) }
        text.viewUpdated()
        emoji.update()
    }
    // ChatInputView.textViewSize: at most half the window and 50 points; a line is 16.
    func layoutField() { input.runtime.set("lines", .int(max(2, Int((app.shell.bounds.height / 2 + 50 - 10) / 16)))) }
    let sized = app.shell.onChatSize
    app.shell.onChatSize = { size in sized?(size); layoutField() }
    layoutField()

    // Typing with no field focused goes into the open chat's message, unless something lies over the composer.
    app.window.onFreeKey = { [unowned app, unowned input] event in
        guard TypingKeys.startsTyping(event), !app.modals.isOpen, !app.menu.isOpen, !app.shell.chatIsCovered, input.window === app.window, !input.isHidden,
              !LiveRestyle.loomViews(in: app.shell).contains(where: { $0.focusedFieldId != nil }),
              let element = input.element(id: "chat.input.text") else { return }
        let frame = input.absoluteFrame(element)
        // As the pointer's hit tests: past the catcher of dropped files, which lies over the chat.
        ShellView.pointerEvents += 1
        defer { ShellView.pointerEvents -= 1 }
        guard frame.width > 0, app.shell.hitTest(app.shell.convert(CGPoint(x: frame.midX, y: frame.midY), from: input))?.isDescendant(of: input) == true else { return }
        focusAtEnd(input, "chat.input.text")
    }

    if let text = app.option("--type") { app.after(1.2) { field.insert(text.replacingOccurrences(of: "\\n", with: "\n")) } }
    PointerScript.views["panel"] = { Array(entertainmentPages.values) }
    PointerScript.views["input"] = { [unowned input] in [input] }
    if app.flag("--submit"), app.demo != nil { app.after(2) { clickElement(input, "send") } }
}

/// The colours of formatted text in a field.
func composerLook(_ palette: Palette) -> LoomComposerText.Look { .init(text: palette["text"].loom, accent: palette["accent"].loom) }

/// Focuses a field with the caret after its text: focusing alone selects everything, and typing would replace it.
@discardableResult
func focusAtEnd(_ view: LoomView, _ id: String) -> LoomResponder? {
    let had = view.focusedFieldId != nil
    _ = view.focusField(id: id)
    guard let responder = view.textInputResponder(id: id) else { return nil }
    if !had { responder.keyDown(with: LoomInputEvent(type: .keyDown, locationInWindow: .zero, timestamp: 0, window: nil, modifierFlags: .command, keyCode: 119, characters: "\u{F72B}", charactersIgnoringModifiers: "\u{F72B}")) }
    return responder
}

/// Presses the middle of an element with real pointer events, once it is there (command line only).
func clickElement(_ view: LoomView, _ id: String, tries: Int = 30, then: @escaping () -> Void = {}) {
    LoomTransaction.flush()
    if let element = view.element(id: id), view.absoluteFrame(element).width > 0 {
        let frame = view.absoluteFrame(element)
        pointerClick(view, at: CGPoint(x: frame.midX, y: frame.midY))
        then()
        return
    }
    guard tries > 0 else { print("alkugram: no element \(id) to click"); return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { clickElement(view, id, tries: tries - 1, then: then) }
}

import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// Formatting in the composer and in the preview's caption: the Mac's shortcuts (Ctrl for ⌘), the menu of a right
/// click on the field, the link window (input.urlformatter.loom) and the date picker. Command line:
///   --pointer "input/chat.input.text; type Hello; key shift+left*5; key ctrl+b; input/chat.input.text right"
@MainActor
final class FormattingHost {
    let app: AppContext
    let input: LoomView
    let preview: PreviewHost
    private var strings: Strings { app.strings }
    /// The last text copied from a field, with its formatting: a paste of the same text gets it back.
    private var copied: FormattedText { get { TextClipboard.copied } set { TextClipboard.copied = newValue } }

    struct Target { let view: LoomView; let id: String; let text: LoomComposerText; let formatting: ComposerFormatting }

    init(_ app: AppContext, input: LoomView, preview: PreviewHost) {
        self.app = app
        self.input = input
        self.preview = preview
    }

    /// The caption of the modal on top: the preview's or a story's.
    private var caption: (view: LoomView, field: ComposerField)? {
        if app.modals.top === preview.modal, let sender = preview.sender, let view = sender.captionView { return (view, sender.caption) }
        return StoryCaption.shown(in: app.modals.top).map { ($0.view, $0.field) }
    }

    /// The field that has the keyboard.
    private var target: Target? {
        if app.modals.isOpen {
            guard let caption, let text = caption.field.source as? LoomComposerText, caption.view.focusedFieldId != nil else { return nil }
            return make(caption.view, "preview.caption", caption.field, text)
        }
        guard input.focusedFieldId == "chat.input.text", let text = app.pane.field.source as? LoomComposerText else { return nil }
        return make(input, "chat.input.text", app.pane.field, text)
    }

    private func make(_ view: LoomView, _ id: String, _ field: ComposerField, _ text: LoomComposerText) -> Target {
        let formatting = ComposerFormatting(field)
        formatting.askLink = { [weak self] in self?.askLink($0, $1, $2) }
        formatting.askDate = { [app] start, done in
            app.modals.onPickDate?(start, app.strings("TextView.Transform.Date", fallback: "Date"), app.strings("Modal.OK", fallback: "OK"), done)
        }
        formatting.onCollapse = { [app] collapsed in
            app.modals.toast(collapsed ? app.strings("Input.Quote.Collapsed", fallback: "Quote text will be collapsed") : app.strings("Input.Quote.Expanded", fallback: "Quote text will be fully visible"))
        }
        return Target(view: view, id: id, text: text, formatting: formatting)
    }

    func install() {
        // Before the modals: the preview's caption is in one.
        let key = app.window.onKey
        app.window.onKey = { [weak self] event in MainActor.assumeIsolated { self?.key(event) } == true || key?(event) == true }
        let pointer = app.window.onDivider
        app.window.onDivider = { [weak self] event in
            if event.type == .rightMouseDown, MainActor.assumeIsolated({ self?.menu(event) }) == true { return true }
            return pointer?(event) ?? false
        }
    }

    // MARK: Keys

    private func key(_ event: LoomInputEvent) -> Bool {
        guard event.type == .keyDown, !app.menu.isOpen, let target else { return false }
        // A copy waits for its paste only until something else is typed.
        target.text.returning = FormattedText()
        let flags = event.modifierFlags
        guard !flags.isDisjoint(with: [.command, .control]), !flags.contains(.option) else { return false }
        let letter = event.charactersIgnoringModifiers ?? "", shift = flags.contains(.shift)
        if !shift, ["c", "x"].contains(letter.lowercased()) { remember(target); return false }
        if letter.lowercased() == "v" { return pasteOwn(target) }
        guard let command = ComposerFormatting.Command(shortcut: letter == "|" ? "\\" : letter, shift: shift && letter != "|") else { return false }
        let done = target.formatting.run(command)
        LoomTransaction.flush()
        // Without a selection the key goes on: Ctrl+I, Ctrl+K and others may mean something else then.
        return done
    }

    private func remember(_ target: Target) {
        let range = target.text.selection
        if !range.isEmpty { copied = target.text.content.slice(range.lowerBound, range.upperBound).formatted }
    }

    /// A text copied elsewhere in the app goes in with its formatting; anything else the field pastes itself (false).
    private func pasteOwn(_ target: Target) -> Bool {
        guard let own = TextClipboard.own else { target.text.returning = copied; return false }
        target.text.replace(target.text.selection, with: own)
        LoomTransaction.flush()
        return true
    }

    private func press(_ target: Target, _ letter: String, _ code: UInt16) {
        if letter == "v" { if pasteOwn(target) { return } } else { remember(target) }
        target.text.press(LoomInputEvent(type: .keyDown, locationInWindow: .zero, timestamp: 0, window: nil, modifierFlags: .command, keyCode: code, characters: letter, charactersIgnoringModifiers: letter))
    }

    /// The middle button: the selected text of any program goes in where the pointer is, as Linux users expect.
    func pastePrimary(at place: CGPoint) -> Bool {
        let caption = app.modals.isOpen
        let view = caption ? self.caption?.view : input, id = caption ? "preview.caption" : "chat.input.text"
        guard !app.menu.isOpen, let view, view.window === app.window,
              let responder = view.textInputResponder(id: id) as? LoomPlatformView, !responder.isHidden,
              responder.bounds.insetBy(dx: 0, dy: -4).contains(responder.convert(place, from: nil)) else { return false }
        TextClipboard.readPrimary { [weak self] text in
            MainActor.assumeIsolated {
                guard let self, let text, !text.isEmpty else { return }
                _ = view.focusField(id: id)
                guard let target = self.target else { return }
                let offset = target.text.offset(at: view.convert(place, from: nil))
                target.text.selection = offset..<offset
                let own = TextClipboard.primary
                target.text.replace(offset..<offset, with: own.text == text ? own : FormattedText(text))
                LoomTransaction.flush()
            }
        }
        return true
    }

    // MARK: The field's menu

    private func menu(_ event: LoomInputEvent) -> Bool {
        guard !app.menu.isOpen else { return false }
        let caption = app.modals.isOpen
        let view = caption ? self.caption?.view : input, id = caption ? "preview.caption" : "chat.input.text"
        guard let view, view.window === app.window, let responder = view.textInputResponder(id: id) as? LoomPlatformView, !responder.isHidden else { return false }
        let point = responder.convert(event.locationInWindow, from: nil)
        guard responder.bounds.insetBy(dx: 0, dy: -4).contains(point) else { return false }
        let covered = app.shell.overlays.contains { $0 !== view && !($0 is ModalHostView) && $0.hitTest(app.shell.convert(event.locationInWindow, from: nil)) != nil }
        guard caption || !covered else { return false }
        _ = view.focusField(id: id)
        guard let target else { return false }
        // As the field itself does: a click outside the selection moves the caret there.
        let local = view.convert(event.locationInWindow, from: nil), range = target.text.selection
        if range.isEmpty || !target.text.editing.rects(for: NSRange(range)).contains(where: { $0.contains(local) }) {
            let offset = target.text.offset(at: local)
            target.text.selection = offset..<offset
        }
        open(target, at: app.shell.convert(event.locationInWindow, from: nil))
        return true
    }

    private func open(_ target: Target, at point: CGPoint) {
        let selection = target.text.selection, length = target.text.content.length
        // A misspelled word under the pointer first.
        let offset = selection.lowerBound
        var items = selection.isEmpty && target.id == "chat.input.text" ? composerSpelling?.items(at: offset) ?? [] : []
        if !selection.isEmpty {
            items += [MenuItem("cut", "AlkuGram.Edit.Cut", "Cut", shortcut: "X"), MenuItem("copy", "AlkuGram.Edit.Copy", "Copy", icon: "menu_copy", shortcut: "C")]
        }
        items.append(MenuItem("paste", "AlkuGram.Edit.Paste", "Paste", shortcut: "V"))
        if selection.count < length { items.append(MenuItem("all", "AlkuGram.Edit.SelectAll", "Select All", shortcut: "A")) }
        let commands = target.formatting.commands, formats = commands.filter { $0 != .collapse }
        if !commands.isEmpty { items.append(.separator) }
        if !formats.isEmpty { items.append(MenuItem("format", "Text.View.Transformations", "Formatting", icon: "menu_edit", submenu: true)) }
        if commands.contains(.collapse) {
            let on = target.formatting.isOn(.collapse)
            items.append(MenuItem("collapse", on ? "AlkuGram.Quote.Expand" : "AlkuGram.Quote.Collapse", on ? "Expand Quote" : "Collapse Quote", icon: on ? "menu_sort_down" : "menu_sort_up"))
        }
        let title = { [strings] (item: MenuItem) in strings(item.key, fallback: item.fallback) }
        let formatMenu = MenuSubmenu(items: formats.flatMap { command -> [MenuItem] in
            let item = MenuItem(command.rawValue, command.title.key, command.title.fallback, icon: target.formatting.isOn(command) ? "menu_check_selected" : "", shortcut: command.shortcut)
            return command == .clear ? [item, .separator] : [item]
        }, title: title) { [weak self] id in self?.pick(id, target) }
        let bounds = app.shell.bounds.size
        app.menu.open(items, at: point, in: bounds, title: title, shortcut: Self.hint, submenu: { $0.id == "format" ? formatMenu : nil }) { [weak self] id in
            guard let self else { return }
            // Drawn in the window, the menu has no submenus beside it: the second one opens in its place.
            if id.hasPrefix("spell:") {
                composerSpelling?.pick(id, at: offset)
            } else if id == "format" {
                self.app.menu.open(formatMenu.items, at: point, in: bounds, title: title, shortcut: Self.hint) { [weak self] in self?.pick($0, target) }
            } else {
                self.pick(id, target)
            }
            LoomTransaction.flush()
        }
        print("alkugram: field menu: \((items.map(\.id) + ["|"] + formats.map(\.rawValue)).joined(separator: " "))")
        LoomTransaction.flush()
    }

    /// "X" with Shift, "x" without: the menu's own items are all without.
    private static func hint(_ item: MenuItem) -> String {
        guard let command = ComposerFormatting.Command(rawValue: item.id), !command.shortcut.isEmpty else { return MessageMenu.shortcutText(item.shortcut) }
        let shift = command.shortcut != command.shortcut.lowercased()
        return "Ctrl+" + (shift ? "Shift+" : "") + command.shortcut.uppercased()
    }

    private func pick(_ id: String, _ target: Target) {
        _ = target.view.focusField(id: target.id)
        switch id {
        case "cut": press(target, "x", 7)
        case "copy": press(target, "c", 8)
        case "paste": press(target, "v", 9)
        case "all": target.text.selection = 0..<target.text.content.length
        default: if let command = ComposerFormatting.Command(rawValue: id) { target.formatting.run(command) }
        }
        LoomTransaction.flush()
    }

    // MARK: Links

    private func askLink(_ text: String, _ url: String?, _ done: @escaping (String, String) -> Void) {
        app.modals.open("input.urlformatter", state: ["text": .string(text), "defaultURL": url.map { .string($0) } ?? .null], libraries: ["inputURL", "ui"], implement: InputURL.install) { value in
            guard case let .record(result)? = value else { return }
            done(result["text"]?.asString ?? text, result["url"]?.asString ?? "")
            LoomTransaction.flush()
        }
        LoomTransaction.flush()
    }
}
private var formattingHost: FormattingHost?

@MainActor
func installFormatting(_ app: AppContext, input: LoomView, preview: PreviewHost) {
    let host = FormattingHost(app, input: input, preview: preview)
    TextClipboard.onMiddleClick = { [weak host] place in MainActor.assumeIsolated { host?.pastePrimary(at: place) ?? false } }
    host.install()
    formattingHost = host
}

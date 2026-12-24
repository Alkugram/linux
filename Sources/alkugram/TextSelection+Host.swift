import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// Selecting text in the history (TextSelection.swift): the keys, the message's menu, copying with the formatting and
/// the primary selection. Command line, demo mode:
///   --pointer "text:800001:4 to text:800003:9; key ctrl+c"      `text:<message>:<character>`
///   --pointer "text:800001:4 double; text:800001:4 right"
@MainActor
final class TextSelectionHost {
    let app: AppContext
    let view: LoomView
    private var selection: HistorySelection { textSelection }

    init(_ app: AppContext, view: LoomView) {
        self.app = app
        self.view = view
    }

    func install() {
        rowStates.onChange = { [view] in view.runtime.set("ix", $0) }
        textSelector.active = { [app] in app.actions.selected == nil }
        textSelector.onTarget = { target, row in historyClicks.onClick?(target, row) }
        textSelector.onSelected = { [weak self] in MainActor.assumeIsolated { self?.selected() } }
        textSelector.visible = { [app] view in
            CGRect(x: 0, y: app.history.topInset, width: view.bounds.width, height: max(1, view.bounds.height - app.history.topInset - app.history.bottomInset))
        }
        selectionClicks.visible = textSelector.visible
        // Without the keys the highlight is grey. A headless shot has no window: `--window-inactive` shows it.
        for (name, inactive) in [(LoomWindow.didBecomeKeyNotification, false), (LoomWindow.didResignKeyNotification, true)] {
            NotificationCenter.default.addObserver(forName: name, object: app.window, queue: nil) { [selection] _ in
                selection.isInactive = inactive
                LoomTransaction.flush()
            }
        }
        if app.flag("--window-inactive") { selection.isInactive = true }
        selection.onChange = { [selection] in rowStates.set("text", selection.interactions()) }
        let published = app.history.onPublished
        app.history.onPublished = { [selection] in published?(); selection.check() }
        let messages = app.actions.onSelection
        app.actions.onSelection = { [app, selection] in
            messages?()
            if app.actions.selected != nil { selection.clear() }
        }
        // One selection at a time: a press outside the history and a selection in the composer end this one.
        let pointer = app.window.onDivider
        app.window.onDivider = { [weak self] event in
            if event.type == .leftMouseDown { MainActor.assumeIsolated { self?.pressed(event) } }
            if let root = self?.app.window.contentView { MainActor.assumeIsolated { DocumentSelection.pointer(event, in: root) } }
            return pointer?(event) ?? false
        }
        app.pane.field.onSelection { [app, selection] in
            let field = app.pane.field, range = field.selection
            guard !range.isEmpty else { return }
            selection.clear()
            TextClipboard.setPrimary(field.content.slice(range.lowerBound, range.upperBound))
        }
        app.onKey { [weak self] event in MainActor.assumeIsolated { self?.key(event) ?? false } }
        app.actions.addMenu({ [weak self] message, items in MainActor.assumeIsolated { self?.menu(items, message) ?? items } },
                            pick: { [weak self] item, message in MainActor.assumeIsolated { self?.pick(item, message) ?? false } })
        app.actions.canQuote = { [weak self] message in MainActor.assumeIsolated { self?.canQuote(message) ?? false } }
        TextClipboard.watchMiddleButton { [window = app.window] in
            let done = TextClipboard.onMiddleClick?(window.mouseLocationOutsideOfEventStream) ?? false
            LoomTransaction.flush()
            return done
        }
    }

    private func pressed(_ event: LoomInputEvent) {
        guard !selection.isEmpty, !app.menu.isOpen else { return }
        let place = view.convert(event.locationInWindow, from: nil)
        let covered = app.shell.overlays.contains { !$0.isHidden && $0.hitTest(app.shell.convert(event.locationInWindow, from: nil)) != nil }
        if covered || !view.bounds.contains(place) || place.y > view.bounds.height - app.history.bottomInset { selection.clear() }
    }

    // MARK: Keys

    private func key(_ event: LoomInputEvent) -> Bool {
        guard event.type == .keyDown, !app.menu.isOpen, !selection.isEmpty else { return false }
        let flags = event.modifierFlags.intersection([.control, .command, .option, .shift])
        if event.keyCode == 53 { selection.clear(); LoomTransaction.flush(); return true }
        if flags == .shift, event.keyCode == 123 || event.keyCode == 124, app.pane.field.isBlank {
            selection.step(event.keyCode == 124 ? 1 : -1)
            LoomTransaction.flush()
            return true
        }
        guard flags == .control || flags == .command, event.charactersIgnoringModifiers?.lowercased() == "c" else { return false }
        copy()
        return true
    }

    // MARK: Copying

    /// The name over a part of a copy: a forwarded message's author, else its sender.
    private func name(_ message: HistoryMessage) -> String { app.history.copiedName(message) }

    /// Whether the chat keeps its messages from being copied.
    private func isProtected() async -> Bool {
        guard let chat = app.history.chatId.flatMap({ app.account.store.chats[$0] }) else { return true }
        if app.account.keepsContent(chat.id) { return true }
        if AlkuGramSwitch.ignoreCopyProtection.isOn { return false }
        guard app.demo == nil else { return false }
        var asked: Set<Int64> = []
        for message in selection.parts.map(\.text.message) where asked.insert(message.id).inserted {
            guard asked.count <= 20, let properties = try? await app.account.client.request(TDObject("getMessageProperties", ["chat_id": message.chatId, "message_id": message.id])) else { continue }
            if properties.bool("has_protected_content_by_current_user") || properties.bool("has_protected_content_by_other_user") { return true }
        }
        return false
    }

    /// The Mac's showProtectedCopyAlert.
    private func refuse() {
        let chat = app.history.chatId.flatMap { app.account.store.chats[$0] }, type = chat?.raw.object("type")
        let key = type?.type == "chatTypeSupergroup" && type?.bool("is_channel") == true ? "CopyRestricted.Channel"
            : type?.type == "chatTypeSupergroup" || type?.type == "chatTypeBasicGroup" ? "CopyRestricted.Group" : "CopyRestricted.Chat"
        app.modals.toast(app.strings(key, fallback: "Sorry, copying from this chat is disabled."))
    }

    func copy() {
        let content = selection.content(name: name)
        guard !content.isEmpty else { return }
        Task { @MainActor in
            guard await !isProtected() else { refuse(); LoomTransaction.flush(); return }
            TextClipboard.copy(content)
            print("alkugram: copied \(content.length) characters, \(content.entities.count) entities")
        }
    }

    /// The pointer let go of a selection: it is what the middle button pastes.
    private func selected() {
        let content = selection.content(name: name)
        guard !content.isEmpty else { return }
        print("alkugram: selected \(content.length) characters in \(selection.parts.count) texts")
        if app.demo != nil { print("alkugram: selected text: \(content.text.replacingOccurrences(of: "\n", with: "⏎"))") }
        Task { @MainActor in if await !isProtected() { TextClipboard.setPrimary(content) } }
    }

    // MARK: The message's menu

    /// A right click takes the word under it, or a link whole.
    func menuOpens(at place: CGPoint) { textSelector.selectForMenu(in: view, at: place) }

    /// With a selection the menu copies that (ChatMessageMenuItems: "Copy Selected Text", or what the link is).
    private func menu(_ items: [MenuItem], _ message: HistoryMessage) -> [MenuItem] {
        guard !selection.isEmpty, let index = items.firstIndex(where: { $0.id == "copy" }) else { return items }
        var items = items
        let link = selection.link.flatMap { Self.copyTitle($0) }
        items[index] = MenuItem("copySelected", link?.key ?? "Chat.CopySelectedText", link?.fallback ?? "Copy Selected Text", icon: "menu_copy", shortcut: "C")
        return items
    }

    /// ChatMessageMenuItems: a part of this message is selected, and what is shown is the chat itself, untranslated.
    private func canQuote(_ message: HistoryMessage) -> Bool {
        guard let (selected, _) = selection.quote, selected.id == message.id, app.history.thread?.isApart != true, message.chatId != app.account.store.myId else { return false }
        return selected.text == message.formattedText?.string("text")
    }

    private static func copyTitle(_ target: String) -> (key: String, fallback: String)? {
        switch target.prefix(while: { $0 != ":" }) {
        case "url": return target.hasPrefix("url:mailto:") ? ("Text.Context.Copy.Email", "Copy Email") : ("Text.Context.Copy.Link", "Copy Link")
        case "mention": return ("Text.Context.Copy.Username", "Copy Username")
        case "hashtag": return ("Text.Context.Copy.Hashtag", "Copy Hashtag")
        case "command": return ("Text.Context.Copy.Command", "Copy Command")
        default: return nil
        }
    }

    private func pick(_ item: String, _ message: HistoryMessage) -> Bool {
        guard item == "copySelected" else { return false }
        // A link under other words is copied as its address.
        if let link = selection.link, link.hasPrefix("url:"), !link.hasPrefix("url:mailto:") { app.actions.copy(String(link.dropFirst(4))) } else { copy() }
        return true
    }
}
private var textSelectionHost: TextSelectionHost?

/// A right click on the history, before the message's menu opens (main.swift).
func textMenu(at place: CGPoint) { MainActor.assumeIsolated { textSelectionHost?.menuOpens(at: place) } }

@MainActor
func installTextSelection(_ app: AppContext, view: LoomView) {
    let host = TextSelectionHost(app, view: view)
    host.install()
    textSelectionHost = host
}

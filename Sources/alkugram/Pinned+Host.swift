import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomUI

/// The pinned messages: the header's panel that steps through them, their list with "Unpin all", Hide.
func installPinned(_ app: AppContext, header: LoomView) {
    let pinned = PinnedMessages(account: app.account, history: app.history, pane: app.pane, strings: app.strings)
    let panels = app.pane.panels
    pinned.visible = { historyViewport()?.seen().visible ?? [] }
    pinned.reveal = { id in DispatchQueue.main.asyncAfter(deadline: .now() + (pinned.isListOpen ? 0.1 : 0)) { app.revealMessage(id) } }
    pinned.onClose = { _ in
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if let key = app.history.bottomRowKey { scrollHistory(toRow: key, offset: app.shell.chatFrame.height - app.history.bottomInset) }
        }
    }
    pinned.ask = { title, text, ok, then in
        Task { @MainActor in if await app.modals.confirm(title: title, text: text, ok: ok, destructive: false) { then() } }
    }
    let published = app.history.onPublished
    app.history.onPublished = { published?(); pinned.published() }
    panels.loadPinned = { pinned.load(app.pane.chatId) }
    panels.onPinned = { what in
        switch what {
        case "open": pinned.open()
        case "icon": pinned.icon()
        default:
            let place = header.element(id: "pinned.open").map { header.convert(header.rect(of: $0), to: app.shell) } ?? .zero
            app.showMenu([MenuItem("hide", "Chat.Context.Pinned.Hide", "Hide Pinned Message", icon: "menu_unpin")], at: CGPoint(x: place.midX, y: place.maxY)) { _ in pinned.hide() }
        }
    }
    panels.onPinnedList = { pinned.unpinAll() }
    let back = panels.onBack
    panels.onBack = { pinned.isListOpen ? pinned.closeList() : back?() }
    // The same chat opened again (from the list, by a link): out of the list.
    let shown = app.history.onShow
    app.history.onShow = { chat in
        shown?(chat)
        if pinned.isListOpen { panels.pinnedList = nil; app.pane.setThread(nil) }
    }
    app.onAccountChange { type in if type == "updateMessageIsPinned" { pinned.reload() } }
    let scrolled = historyView.onScroll
    historyView.onScroll = { element in scrolled?(element); pinned.scrolled() }
    // Reading the list of pinned messages reads nothing in the chat.
    let viewport = reading.viewport
    reading.viewport = { pinned.isListOpen ? nil : viewport() }
    app.demo?.installPinned()
    if app.pane.chatId != nil { pinned.load(app.pane.chatId) }
    withExtendedLifetime(pinned) {}
}

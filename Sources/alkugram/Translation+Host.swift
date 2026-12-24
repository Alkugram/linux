import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomUI

/// Translating messages and chats: Translate in the message menu, the bar under the chat's header, Translate in the
/// chat's ⋯ menu, and the language settings' switches.
func installTranslation(_ app: AppContext, chatMenu: ChatMenuController, header: LoomView, viewport: @escaping () -> [Int64]) {
    let translation = ChatTranslation(account: app.account, history: app.history, strings: app.strings)
    translation.visible = viewport
    translation.onToast = { app.modals.toast($0) }
    translation.onPremium = { openPremiumPage() }
    if app.demo != nil { translation.isPremium = { !app.flag("--no-premium") } }
    app.pane.panels.translate = { app.history.chatId.flatMap(translation.title) }
    translation.onChange = { app.pane.update(); app.pane.onLayout?(); LoomTransaction.flush() }
    app.pane.panels.onTranslate = { options in
        guard let chat = app.history.chatId else { return }
        guard options else { translation.toggle(chat); return }
        let menu = translation.menu(chat)
        let place = header.element(id: "translate.options").map { header.convert(header.rect(of: $0), to: app.shell) } ?? .zero
        app.menu.open(menu.items, at: CGPoint(x: place.maxX, y: place.maxY + 6), alignRight: true, in: app.shell.bounds.size,
                      title: { $0.key.isEmpty ? $0.fallback : app.strings($0.key, fallback: $0.fallback) }, submenu: menu.submenu) { translation.pick($0, chat) }
        LoomTransaction.flush()
    }
    let items = chatMenu.moreItems, pick = chatMenu.pickMore
    chatMenu.moreItems = { chat, menu in
        var menu = items?(chat, menu) ?? menu
        guard !menu.contains(where: { $0.id.hasPrefix("topic.") }) else { return menu } // a topic's own menu
        menu.insert(contentsOf: translation.chatMenuItems(chat), at: menu.firstIndex { ["export", "rules"].contains($0.id) } ?? menu.count)
        return menu
    }
    chatMenu.moreSubmenu = translation.chatMenuSubmenu
    chatMenu.pickMore = { item, chat in
        guard item.hasPrefix("translate.") else { return pick?(item, chat) ?? false }
        translation.pick(item, chat)
        return true
    }

    app.actions.extras?.translates = translation.offers
    app.actions.extras?.onTranslate = { message in
        let isProtected = app.account.keepsContent(message.chatId)
        guard let session = TranslateSession(message, translation: translation, canCopy: !isProtected) else { return }
        session.onCopy = { app.actions.copy($0) }
        app.modals.open("translate.modal", libraries: ["translate", "navigate"], implement: session.install) { _ in withExtendedLifetime(session) {} }
    }

    // The history: what comes on screen is translated, and a chat's language is found once enough of it is there.
    let changed = app.history.onRows
    app.history.onRows = { rows in changed?(rows); translation.setNeedsUpdate() }
    let scrolled = historyView.onScroll
    historyView.onScroll = { element in scrolled?(element); translation.setNeedsUpdate() }

    app.settings.translation = translation
    app.demo?.installTranslation()
}

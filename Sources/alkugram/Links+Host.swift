import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Telegram's links (branch mac6-search): LinkOpener with this window's places to go. `--link <url>` opens one at
/// start, `--link-confirm` presses its dialog's button (demo mode only).
/// The sticker set window is connected in Stickers+Host.swift.
func installLinks(_ app: AppContext, theme: AppTheme) {
    let opener = LinkOpener(account: app.account, avatars: app.avatars, strings: app.strings, modals: app.modals, pickers: app.pickers)
    opener.log = { print("alkugram: \($0)") }
    // Over what the link stands in: Back returns there (AppActionsInstall: additional).
    opener.openChat = { chat in navigator.over { app.openChat(chat) } }
    opener.openProfile = { app.openProfile($0) }
    opener.openMessage = { chat, message, topic in openInTopic(app, chat, message: message, topic: topic, over: true) }
    opener.setDraft = { text in
        let chat = app.pane.chatId
        // After the chat's own draft is back in the composer: the link's text goes under it.
        app.after(0.15) {
            guard app.pane.chatId == chat else { return }
            let draft = app.pane.field.text
            app.pane.field.set(draft.isEmpty || draft == text ? text : draft + "\n" + text)
        }
    }
    opener.openTab = { app.openTab($0) }
    opener.openSettings = { app.openSettings($0) }
    opener.openLanguage = { [weak app] in app?.settings.previewLanguage($0) }
    opener.openBackground = { [weak app] in app?.settings.previewBackground($0) }
    let many = InactiveChats(account: app.account, avatars: app.avatars, strings: app.strings, modals: app.modals)
    many.onPremium = { openPremiumPage() }
    many.onLeft = { peerActions?.onRemoved($0) }
    opener.openTooMany = { many.open() }
    inactiveChats = many
    if app.demo != nil, app.flag("--too-many-chats") { app.after(1) { many.open() } }
    opener.focusSearch = { searchHost?.focusSearch() }
    opener.openOutside = { openExternal($0) }
    linkOpener = opener
    for name in ["joinLinkPreview", "inviteJoin"] { theme.generated[name] = { [weak opener] in opener?.picture($0) } }
    if let link = app.option("--link"), app.demo != nil {
        let confirms = app.flag("--link-confirm")
        app.after(0.6) { opener.open(link) }
        if confirms {
            Task { @MainActor in
                for _ in 0..<40 where app.modals.top == nil { try? await Task.sleep(nanoseconds: 250_000_000) }
                try? await Task.sleep(nanoseconds: 500_000_000)
                app.modals.top?.press()
            }
        }
    }
}
private(set) var linkOpener: LinkOpener?
private(set) var inactiveChats: InactiveChats?

/// A forum's topic or a message's thread in place of its chat, reached by a link, a search result or the quick switcher
/// (TopicNavigator, mac7-topics). Without a topic, or when it is gone: the chat itself.
func openInTopic(_ app: AppContext, _ chat: Int64, message: Int64?, topic: SendOptions.Topic?, over: Bool = false) {
    func inChat() { if let message { searchHost?.openMessage(chat, message, over: over) } else { openChat(chat, over: over) } }
    app.after(0) {
        switch topic {
        case .forum(let id)?: if await !topics.openForumTopic(chat, id, at: message) { inChat() }
        case .thread(let id)?: topics.openThread(chat: chat, message: message ?? id, at: message == id ? nil : message, otherwise: inChat)
        default: inChat()
        }
    }
}

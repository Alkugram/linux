import AlkuCore
import AlkuLoom
import Foundation

/// The search of the Settings tab, Ask a Question and Telegram's FAQ.
func installSettingsSearch(_ app: AppContext) {
    settingsSearch.settings = app.settings
    settingsSearch.onOpen = { openSettings($0, state: $1) }
    settingsSearch.onOpenChat = { id in
        closeSettings()
        app.openTab("chats")
        app.openChat(id)
    }
    settingsSearch.onOpenURL = { [weak settings = app.settings] in settings?.onOpenURL?($0) }
    settingsSearch.onOpenArticle = { url in if let open = linkOpener?.openInstantView { open(url, url) } else { openExternal(url) } }
    settingsSearch.onStickers = { stickersHost?.page.push($0) }

    settingsSearch.hasSocks = { proxyHost?.proxy.servers.contains { $0.kind == .socks5 } ?? false }

    let open = tabPages.onSettingsOpen
    tabPages.onSettingsOpen = { id in
        switch id {
        case "faq": settingsSearch.openFAQ()
        case "ask": Task { @MainActor in await settingsSearch.askQuestion(app.modals) }
        default: return open?(id) ?? false
        }
        return true
    }
    app.settings.onHelp = { [open = tabPages.onSettingsOpen] in _ = open?($0) }
}

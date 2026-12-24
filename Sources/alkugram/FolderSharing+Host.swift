import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Shared folders, colour tags and the marks of Settings ▸ Chat Folders.
func installFolderSharing(_ app: AppContext) {
    let sharing = FolderSharing(account: app.account, strings: app.strings, modals: app.modals, service: folderService)
    sharing.onCopy = { [actions = app.actions] in actions.copy($0) }
    sharing.onShare = { [actions = app.actions] in actions.shareLink($0) }
    sharing.onShowFolder = { id in
        app.openTab("chats")
        sidebar.select(.folder(id))
        folders.select(.folder(id))
        chatList.list = .folder(id)
    }
    app.settings.folderSharing = sharing
    linkOpener?.folderSharing = sharing
    folderEditor.sharing = sharing
    folderEditor.tagColors = { FolderTags.colors(currentPalette).map(\.rgbHex) }
    folderEditor.onTagsPremium = { [weak app] in app?.settings.tagsNeedPremium() }
    folderSharing = sharing

    let images = FolderImages(theme: appTheme)
    appTheme.generated["folders"] = { images.image($0) }
    chatList.folderTags = { chat, list, width, room in
        FolderTags.tags(chat, in: list, listWidth: width, store: app.account.store, service: folderService, palette: currentPalette, single: app.shell.state == .single, room: room)
    }
    app.onAccountChange { type in
        guard type == "updateChatFolders" else { return }
        chatList.setNeedsUpdate()
    }
}
/// For the folder menus.
private(set) var folderSharing: FolderSharing?

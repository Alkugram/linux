import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// The Media, Files, Music and Voice lists inside Storage Usage (StorageMedia): the Mac's `storage.medialist.loom` in the
/// page's own slot, one view for each page and tab.
///   --settings data --settings-event open:storage   (demo) the page
func installStorageMedia(_ app: AppContext) {
    let media = app.settings.storageMedia
    appTheme.generated["storageMedia"] = { media.image($0) }
    media.picture = { app.history.image($0) }
    media.playing = { voice.playing.map { ("\($0.chatId):\($0.messageId)", voice.isPlaying) } }
    media.onPlay = { voice.toggle(chatId: $0.chatId, messageId: $0.id, found: $0) }
    let live = voice.onLive
    voice.onLive = { live?($0); media.playbackChanged() }
    media.onShow = { closeSettings(); searchHost?.openMessage($0.chatId, $0.id) }
    media.onPreview = { message, path in
        if message.contentType == "messageDocument" {
            print("alkugram: storage: show \((path as NSString).lastPathComponent)")
            if shot == nil { DesktopFiles.reveal(path) }
        } else { viewer.open(message) }
    }
    settingsDetail.onPop = { [weak app] name in if name == "storage.usage" { app?.settings.storageClosed() } }
    let prepare = prepareSettingsPage
    prepareSettingsPage = { page in
        prepare?(page)
        guard page.runtime.document.title == "Telegram.StorageUsageController" else { return }
        let slots = page.media
        var lists: [String: EmbeddedView] = [:]
        page.media = { element, theme in
            let prefix = "storageUsage:list:"
            guard element.style.image.hasPrefix(prefix) else { return slots?(element, theme) }
            let tab = String(element.style.image.dropFirst(prefix.count))
            if let list = lists[tab] { return list }
            do {
                let list = EmbeddedView(try storageList(app, tab))
                lists[tab] = list
                return list
            } catch { FileHandle.standardError.write(Data("alkugram: storage.medialist.loom: \(error)\n".utf8)); return nil }
        }
    }
}

private func storageList(_ app: AppContext, _ tab: String) throws -> LoomView {
    let libraries = Screens.declarations(["storageMedia", "media", "ui"])
    app.settings.storageMedia.install(into: libraries, tab: tab)
    settingsUI.install(into: libraries)
    let view = try app.makeView("storage.medialist", libraries: libraries)
    view.layer?.cornerRadius = 20
    view.layer?.masksToBounds = true
    view.runtime.set("tab", .string(tab))
    return view
}

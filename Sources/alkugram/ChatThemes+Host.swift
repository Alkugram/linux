import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore

/// A chat's own theme: the picker over the composer, and the open chat's views in the theme's palette while the rest of the
/// window keeps the app's.
///   --chat-theme-picker     open the picker over the chat shown at the start
func installChatThemes(_ app: AppContext, views: [LoomView]) {
    let themes = ChatThemes(account: app.account, settings: app.settings, modals: app.modals, strings: app.strings, scale: scale)
    chatThemes = themes
    let look = AppTheme(palette: app.palette, scale: scale)
    look.avatars = appTheme.avatars
    appTheme.generated["chatThemeThumb"] = { [weak themes] in themes?.image($0) }

    var shown = ""
    func repaint(force: Bool = false) {
        let next = themes.look(history.chatId)
        guard force || (next?.key ?? "") != shown else { return }
        shown = next?.key ?? ""
        chatLook = next
        let palette = next?.palette ?? app.palette
        history.setPalette(palette)
        wallpaper.setPalette(palette)
        updateWallpaper()
        paintWallpaper()
        showWallpaper()
        look.generated = appTheme.generated
        if next != nil { look.setPalette(palette) }
        let theme = next == nil ? appTheme.loomTheme : look.loomTheme
        let b = palette["background"]
        for view in views {
            LiveRestyle.apply(theme, to: view)
            view.runtime.set("tint", .list([.double(b.r), .double(b.g), .double(b.b), .double(0.4)]))
        }
        backdrops.last?.runtime.set("color", .string(palette["chatBackground"].hex))
        history.setNeedsUpdate()
    }

    var host: FloatingHost?
    func show() {
        let libraries = Screens.declarations(["ui", "motion", "chatThemeSelector"])
        let ui = SettingsUILibrary()
        app.modals.connect(ui)
        ui.onDone = { [weak themes] _ in themes?.close() }
        ui.install(into: libraries)
        themes.install(into: libraries)
        guard let view = try? app.makeView("chat.themeSelector", libraries: libraries) else { return themes.close() }
        view.passesThroughUnpainted = true
        let placed = FloatingHost(view) { _ in
            let chat = shell.chatFrame
            return CGRect(x: chat.minX, y: chat.maxY - 230, width: chat.width, height: 230)
        }
        host = placed
        app.addOverlay(placed)
        placed.frame = shell.bounds
        placed.relayout()
        view.handle("appear")
    }
    themes.onChange = {
        if themes.isOpen, host == nil { show() }
        if !themes.isOpen, let old = host { shell.overlays = shell.overlays.filter { $0 !== old }; host = nil }
        // The history ends above the picker, which stands in the composer's place.
        let height: CGFloat? = themes.isOpen ? 230 : nil
        if chatFooterHeight != height {
            chatFooterHeight = height
            inputView.isHidden = themes.isOpen
            layoutChatActions()
            history.setNeedsUpdate()
        }
        repaint()
    }
    chatMenu.onWallpaper = { themes.open($0) }
    app.onChatLayout { host?.relayout() }
    app.onKey { event in
        guard themes.isOpen, event.keyCode == 53 else { return false }
        themes.close()
        return true
    }
    let before = history.onShow
    history.onShow = { id in
        if themes.isOpen, themes.chat != id { themes.close() }
        before?(id)
        repaint()
    }
    app.onTheme { _ in themes.publish(); if chatLook != nil || !shown.isEmpty { repaint(force: true) } }
    app.settings.onWallpaperFile = { themes.publish() }
    app.onAccountChange { type in
        switch type {
        case "updateChatTheme", "updateEmojiChatThemes": repaint(); themes.publish()
        case "updateChatBackground", "updateDefaultBackground": themes.publish()
        default: break
        }
    }
    repaint()
    if app.flag("--chat-theme-picker") { app.after(1) { if let chat = history.chatId { themes.open(chat) } } }
}

var chatThemes: ChatThemes?

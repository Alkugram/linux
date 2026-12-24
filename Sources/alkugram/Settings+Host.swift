import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The settings pages of branch mac7-settings: the profile, notifications, storage, appearance, general, language, folders.
/// The pages are the Mac's documents over SettingsLibrary; this gives them the window, the files and the chat's previews.
///   --demo-premium          the demo account has Telegram Premium
///   --pick-sound <file>     demo: a sound for the file chooser
///   --pick-picture <file>   demo: what the file chooser answers with
func installSettingsPages(_ app: AppContext) {
    let settings = app.settings
    let layers = SettingsLayers(emoji: customEmoji, palette: app.palette)
    let previews = ChatPreviews(strings: app.strings, scale: scale)
    previews.facts = { ["updateAccentColors", "updateProfileAccentColors"].compactMap { app.account.store.latest[$0] } }
    previews.scene = { [weak settings] in settings?.previewScene($0) }
    // A headless window never shows, but its counting charts must reach their numbers.
    if shot != nil { LoomView.framesIgnoreOcclusion = true }
    settings.pageLayers = { layers.layer($0) }
    let stills = EmojiStills(emoji: customEmoji) { [unowned app] in app.palette["accent"] }
    settings.emojiImage = { stills.name($0) }
    appTheme.generated["customEmoji"] = { stills.image($0) }
    stills.onPicture = { [weak settings] in settings?.setNeedsUpdate() }
    settings.onOpenURL = { openExternal($0) }
    app.onTheme { layers.palette = $0 }
    // Previews stand on the account's wallpaper (not the open chat's).
    let backdrop = Wallpaper(palette: app.palette, scale: scale)
    var drawn = ""
    appTheme.wallpaper = {
        // The theme asks while it changes, before `onTheme` tells.
        let look = currentPalette.name + "\(Palette.greysContent)"
        if look != drawn { drawn = look; backdrop.setPalette(currentPalette) }
        let (background, picture) = settings.defaultWallpaper(dark: currentPalette.isDark)
        backdrop.set(background, path: picture ?? background?.file.flatMap { file in
            file.object("local")?.string("path").flatMap { $0.isEmpty ? nil : $0 } ?? file.int("id").flatMap { wallpaperPaths[$0] }
        })
        let size = CGSize(width: 600, height: 360)
        return backdrop.image(size: size).map { ($0, size) }
    }
    prepareSettingsPage = { view in
        view.layer?.delegate = view
        view.hostedLayers = { layers.layer($0) }
        view.media = { element, _ in previews.control(element) }
        view.mediaMeasure = { previews.measure($0, $1) }
    }
    app.modals.prepare = { prepareSettingsPage?($0) }
    installAppearance(app)
    // Changed strings of the downloaded language come as updates.
    if shot == nil || app.demo != nil { app.after(1) { [weak settings] in settings?.followLanguage() } }
    settings.pickSound = { done in FileChooser.open(title: app.strings("NotificationSound.Tones.Upload"), media: false) { done($0.first) } }
    settings.pickFolder = { done in FileChooser.folder(title: app.strings("DataAndStorage.DownloadFolder"), done) }
    settings.pickSkin = { done in FileChooser.folder(title: app.strings("AlkuGram.Linux.Skin.Add"), done) }
    settings.onRestart = { relaunch(into: currentFolder, testDC: testDC) }
    settings.pickPalette = { done in FileChooser.open(title: app.strings("EditTheme.SelectUpdatedFile"), media: false) { done($0.first) } }
    settings.pickSaveFile = { name, done in FileChooser.save(title: app.strings("Appearance.ExportTheme"), name: name, done) }
    // --demo-palette <file>: the file every theme is exported to and updated from, for demo shots.
    if app.demo != nil, let file = app.option("--demo-palette") {
        settings.pickPalette = { $0(file) }
        settings.pickSaveFile = { $1(file) }
    }
    // Cached media over the user's own limits goes hourly; never from a shot of the real account.
    settings.enforcesStorage = shot == nil || app.demo != nil
    app.after(60) { [weak settings] in settings?.enforceStorage() }
    Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak settings] _ in settings?.enforceStorage() }
    // The Mac's sound of a sent message: once in half a second, not for silent ones.
    var lastSent = 0.0
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { [weak settings] update in
        raw?(update)
        if update.type == "updateMessageSendSucceeded", update.object("message")?.bool("disable_notification") != true {
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastSent > 0.5 { lastSent = now; settings?.playSent() }
        }
        // After the store has taken it.
        DispatchQueue.main.async { settings?.take(update) }
    }
    if let demo = app.demo {
        let answers = DemoSettings(demo.server, account: app.account)
        DemoSettings.shared = answers
        installDemoWallpaper(app)
        if app.flag("--demo-no-birthday") { app.after(0.5) { answers.editFull { $0["birthdate"] = nil } } }
        customEmoji.loadsFromServer = true
        if let sound = app.option("--pick-sound") { settings.pickSound = { $0(sound) } }
        settings.tonesPlayed { print("alkugram: plays \($0)") }
        if let picture = app.option("--pick-picture") { settings.pickPicture = { $0(picture) } }
    }
}

import AlkuCore
import AlkuDesktop
import AlkuLoom
import AlkuTheme
import Foundation

/// The night theme's schedule (Settings ▸ Appearance ▸ Auto-Night Mode): looked at each minute, and at once when the
/// desktop turns dark or light (the settings portal's color-scheme, the one GNOME, KDE and others tell apps).
///   --clock <hour>     the hour the schedule goes by, for shots
///   --clock-format 12h|24h   the desktop's clock setting, for shots
///   --desktop-dark     the desktop asks for dark windows
///   --then-theme <theme>[,<n>]   (demo) changes to that theme, with its n-th accent, at --then-theme-at seconds (4): a shot
///       after it must be the same as one that began with it (`--first-accent <n>` begins with an accent)
func installAppearance(_ app: AppContext) {
    let settings = app.settings
    var dark = app.flag("--desktop-dark")
    settings.systemIsDark = { dark }
    TimeFormat.take(clockFormat: app.option("--clock-format"))
    let hour = app.option("--clock").flatMap(Int.init)
    // A theme asked for on the command line is the one a demo or a shot shows.
    let fixed = (demo || shot != nil) && CommandLine.arguments.contains("--theme")
    let follow = { [weak settings] in
        if fixed, settings?.appearance.schedule == .system { return }
        settings?.followSchedule(at: hour.flatMap { Calendar.current.date(bySettingHour: $0, minute: 0, second: 0, of: Date()) } ?? Date())
    }
    if shot == nil, case let .success(bus) = DBusConnection.session() {
        let portal = "org.freedesktop.portal.Desktop", path = "/org/freedesktop/portal/desktop", interface = "org.freedesktop.portal.Settings"
        let group = "org.freedesktop.appearance", key = "color-scheme"
        // 1 asks for dark, 2 for light, 0 has no wish.
        func scheme(_ value: DBusValue?) -> UInt32? {
            var value = value
            while case let .variant(inner)? = value { value = inner }
            if case let .uint32(n)? = value { return n }
            return nil
        }
        bus.call(portal, path: path, interface: interface, method: "Read", arguments: .tuple([.string(group), .string(key)])) { reply in
            if case let .success(value) = reply, let n = scheme(value[0]) { dark = n == 1; follow() }
        }
        bus.subscribe(sender: portal, path: path, interface: interface, signal: "SettingChanged") { _, value in
            guard value[0]?.asString == group, value[1]?.asString == key, let n = scheme(value[2]) else { return }
            dark = n == 1
            follow()
        }
        // GNOME's 12 or 24 hours; other desktops set LC_TIME.
        let gnome = "org.gnome.desktop.interface", clock = "clock-format"
        func take(_ value: DBusValue?) {
            var value = value
            while case let .variant(inner)? = value { value = inner }
            guard let format = value?.asString else { return }
            let before = TimeFormat.twentyFourHours
            TimeFormat.take(clockFormat: format)
            if before != TimeFormat.twentyFourHours { app.history.setNeedsUpdate(); chatList.setNeedsUpdate(); settings.setNeedsUpdate() }
        }
        bus.call(portal, path: path, interface: interface, method: "Read", arguments: .tuple([.string(gnome), .string(clock)])) { reply in
            if case let .success(value) = reply { take(value[0]) }
        }
        bus.subscribe(sender: portal, path: path, interface: interface, signal: "SettingChanged") { _, value in
            if value[0]?.asString == gnome, value[1]?.asString == clock { take(value[2]) }
        }
        appearanceBus = bus
    }
    settingsImages.themeWallpaper = { [weak settings] in settings?.themeWallpaper($0, scale: scale) }
    settingsImages.bubbled = { [weak settings] in settings?.appearance.bubbled ?? true }
    /// The theme cards show each theme's wallpaper.
    func repaintCards() {
        settingsImages.forgetThemes()
        let theme = appTheme.loomTheme
        for page in settingsDetail.stack { LiveRestyle.apply(theme, to: page.view) }
    }
    settings.onWallpaper = { updateWallpaper(); repaintCards(); settings.setNeedsUpdate() }
    settings.wallpaperArea = { [unowned shell = app.shell] in (shell.chatFrame.size, FullScreen.monitorSize) }
    settings.onShareLink = { [actions = app.actions] in actions.shareLink($0) }
    for name in ["wallpaperThumb", "wpPat", "wpDraw", "wpCheck"] {
        appTheme.generated[name] = { [weak settings] in settings?.wallpaperImage($0, scale: scale) }
    }
    appTheme.generated["wpIcon"] = { name in
        let icons = ["play": "icon.wallpaperPlay", "rotate": "icon.wallpaperRotate", "share": "icon.themePreviewShare"]
        return name.split(separator: ":").dropFirst().first.flatMap { icons[String($0)] }.flatMap { appTheme.icons.image($0) }
    }
    if app.demo != nil {
        func change(_ theme: String, _ accent: Int?) {
            if let accent, let picked = Palette.accents(theme).dropFirst(accent).first { settings.appearance.setAccent(picked, for: theme) }
            applyTheme(theme)
        }
        if let n = app.option("--first-accent").flatMap(Int.init) { change(app.palette.name, n) }
        if let parts = app.option("--then-theme")?.split(separator: ",").map(String.init), let theme = parts.first {
            app.after(app.option("--then-theme-at").flatMap(Double.init) ?? 4) { change(theme, parts.count > 1 ? Int(parts[1]) : nil) }
        }
    }
    app.after(0.1) { follow() }
    Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in follow() }
}

private var appearanceBus: DBusConnection?

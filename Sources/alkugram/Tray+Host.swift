import AlkuCore
import AlkuDesktop
import AlkuLoom
import Foundation
import LoomPlatform
import LoomUI
import LoomUILinux

private(set) var trayIcon: TrayIcon?
/// `--fake-tray`: a tray for demo mode, in this process.
private(set) var fakeTray: FakeTray?

/// Brings the window back from the tray, or to the front with the token of the click that asked for it.
func bringForward(_ token: String? = nil) {
    if let token, !token.isEmpty { FullScreen.activate(token) }
    if WindowRaise.hidesFirst(isWayland: FullScreen.isWayland, isShown: FullScreen.isShown, isFront: window.isKeyWindow, token: token) {
        FullScreen.hide()
        // At once GTK would keep the hidden window's stopped frames, and the new one would stay invisible.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { window.show() }
        return
    }
    window.show()
}

/// The icon in the desktop's tray (Settings ▸ General): the unread count, a menu, and a click that shows or hides the window.
/// With it, closing the window leaves the app running; without a tray, or with the setting off, closing quits.
/// `--hidden` starts without the window (minimized where there is no tray). In demo mode `--fake-tray` makes a tray, and a
/// `--do` script has `close`, `tray` (a click) and `traymenu:<title>`.
func installTray(_ app: AppContext) {
    let settings = LocalSettings.shared, rows = app.settings.system
    guard case let .success(bus) = DBusConnection.session() else {
        rows.hasTray = false
        if startsHidden { window.show(); FullScreen.minimize() }
        return
    }
    if app.flag("--fake-tray"), app.demo != nil {
        let fake = FakeTray(bus: bus)
        print("alkugram: fake tray: \(fake.start() ? "on" : "the desktop has one")")
        fakeTray = fake
    }
    let tray = TrayIcon(bus: bus)
    trayIcon = tray

    /// Whether a closed window can be brought back.
    func keepsRunning() -> Bool { settings.bool("general.tray") && tray.hasHost == true }

    var unread = -1
    func draw() {
        let count = launcherBadge?.count() ?? 0
        guard count != unread else { return }
        unread = count
        tray.set([22, 32, 48, 64].compactMap { side in TrayPicture.draw(side: side, unread: count).map { .init(width: $0.width, height: $0.height, argb: $0.argb) } },
                 tooltip: count > 0 ? app.strings("AlkuGram.Linux.Tray.Unread", fallback: "Unread: %@").replacingOccurrences(of: "%@", with: String(count)) : "")
    }
    func menu() {
        let front = FullScreen.isShown && window.isKeyWindow
        tray.menu.set([
            .init(id: "window", title: front ? app.strings("StatusBar.Hide", fallback: "Hide") : app.strings("AlkuGram.Linux.Tray.Open", fallback: "Open AlkuGram")),
            .init(id: "mute", title: app.strings("AlkuGram.Linux.Tray.Mute", fallback: "Mute Notifications"), isOn: !settings.bool("notifications.enabled")),
            .separator,
            .init(id: "quit", title: app.strings("AlkuGram.Linux.Tray.Quit", fallback: "Quit AlkuGram")),
        ])
    }
    func hide() {
        FullScreen.hide()
        menu()
        print("alkugram: window hidden")
    }

    // A click on a panel may take the window's focus before it is told here.
    var left = -Double.infinity
    func toggle(_ token: String?) {
        let front = window.isKeyWindow || ProcessInfo.processInfo.systemUptime - left < 0.3
        if FullScreen.isShown, front { hide() } else { bringForward(token); menu() }
    }
    for (name, isKey) in [(LoomWindow.didBecomeKeyNotification, true), (LoomWindow.didResignKeyNotification, false)] {
        NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { _ in
            if !isKey { left = ProcessInfo.processInfo.systemUptime }
            app.after(0) { menu() }
        }
    }
    tray.onActivate = toggle
    tray.menu.onPick = { id in
        switch id {
        case "window": toggle(nil)
        case "mute": app.settings.setNotifications(!settings.bool("notifications.enabled"))
        case "quit":
            print("alkugram: quit from the tray")
            LoomLinuxDisplay.shared.quit()
        default: break
        }
    }

    /// The window was put away and nothing is left to bring it back with. A panel that restarts has ten seconds.
    func rescue() {
        app.after(10) {
            guard !keepsRunning(), !FullScreen.isShown else { return }
            window.show()
            FullScreen.minimize()
        }
    }
    tray.onHost = { host in
        rows.hasTray = host
        print("alkugram: \(host ? "the desktop has a tray" : "no tray on this desktop")")
        if !host { rescue() }
    }
    if startsHidden { rescue() }

    let general = app.settings.onGeneral
    app.settings.onGeneral = { name in
        general?(name)
        if name == "statusBar" { tray.show(settings.bool("general.tray")) }
    }
    let changed = settings.onChange
    settings.onChange = { key in
        changed?(key)
        if key.hasPrefix("notifications.") { menu() }
    }
    let sent = launcherBadge?.onSend
    launcherBadge?.onSend = { sent?($0); draw() }
    let themed = app.settings.onLanguage
    app.settings.onLanguage = { themed?($0); unread = -1; draw(); menu() }

    app.window.onClose = {
        guard keepsRunning() else { return false }
        hide()
        return true
    }
    draw()
    menu()
    tray.show(settings.bool("general.tray"))
    tray.start()
}

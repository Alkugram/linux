import AlkuCore
import AlkuLoom
import CAlkuDesktop
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// What Settings ▸ General changes in the window: the send key, the double click on a message, the tabs, Power Saving and the
/// battery; and the chat shortcuts of the page's list.
func installGeneral(_ app: AppContext) {
    let settings = LocalSettings.shared, pane = app.pane

    emptyTips.bubbled = { [weak library = app.settings] in library?.appearance.bubbled ?? true }

    // MARK: Power Saving
    func readBattery() -> Int? {
        let root = "/sys/class/power_supply"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [] {
            func read(_ file: String) -> String? { (try? String(contentsOfFile: "\(root)/\(name)/\(file)", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) }
            // A mouse's or a headset's battery says scope "Device".
            if read("type") == "Battery", read("scope") != "Device", read("status") == "Discharging", let level = read("capacity").flatMap(Int.init) { return level }
        }
        return nil
    }
    func applyPower() {
        PowerSaving.apply(settings)
        // Glass and whatever moves are laid out again with the theme.
        app.settings.onTheme?(app.settings.themeName)
        app.history.setNeedsUpdate()
    }
    func followBattery() {
        let before = PowerSaving.isOn(settings)
        PowerSaving.battery = app.option("--battery").flatMap(Int.init) ?? readBattery()
        if PowerSaving.isOn(settings) != before { applyPower() }
    }
    // The desktop's own switch ("Reduce Animation" in GNOME), as the Mac follows its Reduce Motion. `--reduce-motion` for checks.
    func readDesktop() { PowerSaving.desktopReducesMotion = app.flag("--reduce-motion") || alkudesktop_animations(nil) == 0 }
    desktopAnimationsChanged = { readDesktop(); PowerSaving.apply(settings) }
    _ = alkudesktop_animations { MainActor.assumeIsolated { desktopAnimationsChanged?() } }
    readDesktop()
    PowerSaving.apply(settings)
    MediaClock.shared.isUnseen = { alkudesktop_unseen() == 1 }
    app.after(0.2) { if !PowerSaving.allows("blur", settings) { applyPower() }; followBattery() }
    Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in followBattery() }

    app.settings.onGeneral = { name in
        switch name {
        case "contactsTab", "callsTab":
            if !TabBarLibrary.shown.contains(tabBar.selectedKey) { tabBar.select("chats") }
            _ = tabBarView.handle("tabs", tabBar.tabsEvent())
        case "bigEmoji": app.history.setNeedsUpdate()
        case "power": applyPower()
        default: break
        }
    }
    _ = tabBarView.handle("tabs", tabBar.tabsEvent())

    // MARK: Double click
    selectionClicks.onDouble = { id, point in
        // A second click on a link or a picture is the picture's.
        guard historyClicks.hit(in: historyView, at: point) == nil else { return false }
        return app.actions.doubleClicked(id, settings.string("general.doubleClick") ?? "reply")
    }

    selectionClicks.onTriple = { id, point in
        guard historyClicks.hit(in: historyView, at: point) == nil else { return false }
        return app.actions.tripleClicked(id)
    }

    // MARK: Keys
    app.onKey { event in
        guard event.type == .keyDown, !app.menu.isOpen else { return false }
        let mods = event.modifierFlags.intersection([.control, .command, .option, .shift])
        let ctrl = mods == .control || mods == .command
        if mods == [.control, .shift] || mods == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "f" { searchHost?.focusSearch(); return true }
        if mods == [.control, .shift] || mods == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "m" { showAccountSwitcher(); return true }
        let typing = inputView.focusedFieldId == "chat.input.text"
        guard pane.chatId != nil, app.shell.page == "chats", !app.shell.chatIsCovered, typing || app.window.firstResponder == nil || app.window.firstResponder === app.window || inputView.focusedFieldId == nil,
              listTop.focusedFieldId == nil, headerView.focusedFieldId == nil else { return false }
        switch event.keyCode {
        case 36, 76:
            guard typing, settings.string("general.sendKey") == "cmdEnter" else { return false }
            if ctrl { pane.submit(); return true }
            guard mods.isEmpty, let field = inputView.textInputResponder(id: "chat.input.text") else { return false }
            field.keyDown(with: LoomInputEvent(type: .keyDown, locationInWindow: .zero, timestamp: event.timestamp, window: app.window, modifierFlags: .shift, keyCode: 36, characters: "\r", charactersIgnoringModifiers: "\r"))
            return true
        case 53 where mods.isEmpty && (pane.editing != nil || pane.replyTo != nil) && app.actions.selected == nil:
            if pane.editing != nil { pane.setEdit(nil) } else { pane.setReply(nil) }
            return true
        case 126 where mods.isEmpty && pane.field.text.isEmpty && pane.editing == nil:
            app.actions.editLast()
            return true
        case 124 where mods.isEmpty && pane.field.text.isEmpty:
            if let chat = pane.chatId { app.openProfile(chat) }
            return true
        case 125, 126:
            guard ctrl, pane.editing == nil, let message = pane.stepReply(older: event.keyCode == 126) else { return ctrl }
            app.revealMessage(message)
            return true
        default: return false
        }
    }
}

nonisolated(unsafe) private var desktopAnimationsChanged: (() -> Void)?

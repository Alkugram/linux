import AlkuCore
import AlkuLoom
import CAlkuWeb
import Foundation
import LoomCore
import LoomUI

/// Lockdown Mode in the window: its page, the slider that asks, and the places where it stands before something risky
/// (Sources/AlkuLoom/Lockdown*.swift has the rules).
///   --lockdown                   (demo) starts with the mode on
///   --lockdown-rule <id>=<rule>  (demo) with this rule; several with commas
///   --lockdown-page              opens its page
@MainActor
func installLockdown(_ app: AppContext) {
    if app.demo != nil {
        for pair in (app.option("--lockdown-rule") ?? "").split(separator: ",") {
            let parts = pair.split(separator: "=").map(String.init)
            if parts.count == 2, let category = Lockdown.Category(rawValue: parts[0]), let rule = Lockdown.Rule(rawValue: parts[1]) { Lockdown.set(category, rule) }
        }
        if app.flag("--lockdown") { Lockdown.setEnabled(true) }
    }
    let modals = app.modals, strings = app.strings, account = app.account
    // Asked in the window alone: it comes forward.
    Lockdown.confirm = { question, done in modals.confirmLockdown(title: question.title, text: question.text, action: question.action, done: done) }
    Lockdown.tell = { modals.info(text: $0) }
    account.client.hold = { [weak account] request, go in account.map { Lockdown.holds(request, $0, go: go) } ?? false }

    app.settings.onLockdown = { on in MainActor.assumeIsolated { switchLockdown(on, app) } }
    app.settings.onLockdownManual = { modals.info(text: strings("Lockdown.SettingsController.ContactsManual")) }
    let others = app.settings.onProtectionPage
    app.settings.onProtectionPage = { id in
        if id == "lockdown" { MainActor.assumeIsolated { app.pushSettingsPage("settings.lockdown", "Lockdown.SettingsController.IntroTitle", [:]) } } else { others?(id) }
    }
    Lockdown.onChange.append {
        alkuweb_restrict(Lockdown.rule(.advancedWebFeatures) == .allow ? 0 : 1)
        app.history.lockdownChanged()
        tabPages.setNeedsUpdate()
        LoomTransaction.flush()
    }
    Lockdown.changed()
    if app.flag("--lockdown-page") { app.after(1) { openSettings("privacy"); app.pushSettingsPage("settings.lockdown", "Lockdown.SettingsController.IntroTitle", [:]) } }
}

/// On after the window that explains it, off after the slider.
@MainActor
private func switchLockdown(_ on: Bool, _ app: AppContext) {
    let strings = app.strings
    guard on else {
        app.modals.confirmLockdown(title: strings("Lockdown.SettingsController.DisableTitle"), text: strings("Lockdown.Intro.DisableInfo"),
                                   action: strings("Lockdown.SettingsController.DisableOk")) { if $0 { Lockdown.setEnabled(false) } }
        return
    }
    app.modals.open(AboutFeature(title: strings("Lockdown.SettingsController.IntroTitle"), text: strings("Lockdown.SettingsController.IntroText"), facts: [
        .init(icon: "hidden.about.photo", title: strings("Lockdown.Intro.MediaTitle"), text: strings("Lockdown.Intro.MediaText")),
        .init(icon: "hidden.about.link", title: strings("Lockdown.SettingsController.WebTitle"), text: strings("Lockdown.Intro.WebText")),
        .init(icon: "hidden.about.file", title: strings("Lockdown.SettingsController.FilesTitle"), text: strings("Lockdown.Intro.FilesText")),
    ], footer: strings("Lockdown.Intro.Footer")), button: strings("Lockdown.SettingsController.EnableOk")) { _ in Lockdown.setEnabled(true) }
}

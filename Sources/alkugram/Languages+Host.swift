import AlkuDesktop
import AlkuLoom
import Foundation
import TDClient

/// The language of the first start (LanguageSuggestion) and the desktop's leave to notify.
///   --suggest-language <code>   demo: Telegram suggests this language ("suggested_language_pack_id")
///   ALKUGRAM_NOTIFICATIONS=denied   as if the desktop refused the notifications
func installLanguages(_ app: AppContext, sign flow: AuthFlow, pages: TabPagesLibrary) {
    let settings = app.settings
    settings.onOpenLanguages = { app.openSettings("language") }
    flow.host.applyLanguage = { [weak flow] in
        settings.changeLanguage($0)
        flow?.language = nil
    }
    let suggested = app.option("--suggest-language")
    if let code = suggested { app.account.store.apply(TDObject("updateOption", ["name": "suggested_language_pack_id", "value": ["@type": "optionValueString", "value": code]])) }
    // Never over a shot of the real account.
    let asks = shot == nil || suggested != nil
    var offered = false, words = ""
    func look() {
        if authShown {
            let state = "\(app.account.store.options["suggested_language_pack_id"] ?? "") \(app.strings.packId)"
            guard state != words else { return }
            words = state
            Task { @MainActor in flow.language = await settings.signInLanguage() }
        } else if asks, !offered, app.demo != nil || app.account.authState == .ready, settings.suggestsLanguage {
            offered = true
            app.after(1) { settings.offerLanguage() }
        }
    }
    app.onAccountChange { if $0 == "updateOption" || $0 == "updateAuthorizationState" { look() } }
    app.after(0.3) { look() }

    // The mark in Settings follows the desktop's switch: read again when the window is come back to.
    var status = NotificationPermission.status(), front = true
    pages.notificationsDenied = { status == .denied }
    settings.notificationAuthorization = { status.rawValue }
    settings.onNotificationSettings = { NotificationPermission.openSystemSettings() }
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak window = app.window] _ in
        let isFront = window?.isKeyWindow == true
        defer { front = isFront }
        guard isFront, !front else { return }
        let now = NotificationPermission.status()
        guard now != status else { return }
        status = now
        pages.setNeedsUpdate()
        settings.setNeedsUpdate()
    }
}

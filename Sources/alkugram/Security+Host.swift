import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The security pages of Settings: devices, connected websites, privacy with its exceptions, blocked users, auto-delete, the
/// sign-in email, two-step verification. The pages are the Mac's documents over SettingsLibrary; this gives them the window.
func installSecurity(_ app: AppContext) {
    let settings = app.settings
    settings.modals = app.modals
    settings.pickers = app.pickers
    settings.onOpenProfile = app.openProfile
    settings.pickPicture = { done in
        FileChooser.open(title: app.strings("AlkuGram.Link.Picture"), media: true) { done($0.first) }
    }
    installUnknownLogin(app)
}

/// The card above the chats when someone signed in to the account elsewhere (UnknownLogin).
///   --demo-login   (with --demo) an invented new login a second after the start
private func installUnknownLogin(_ app: AppContext) {
    let login = UnknownLogin(account: app.account, strings: app.strings, modals: app.modals)
    login.width = { chatList.width }
    chatList.topRows = { login.rows() }
    chatList.onLoginAnswer = { login.answer($0, mine: $1) }
    login.onChange = { chatList.setNeedsUpdate() }
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { update in raw?(update); login.apply(update) }
    guard let demo = app.demo, app.flag("--demo-login") else { return }
    for request in ["confirmSession", "terminateSession"] {
        demo.server.on(request) { _ in
            demo.server.push(TDObject("updateUnconfirmedSession", ["unconfirmed_session_count": 0]))
            return TDObject("ok")
        }
    }
    app.after(1) { demo.server.push(UnknownLogin.demoUpdate()) }
}

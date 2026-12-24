import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

private var phoneChange: PhoneChange?

/// Settings ▸ edit ▸ Change Number: Next on the Mac's page opens the sign-in's number and code pages (PhoneChange),
/// where the Mac sends the user to a phone.
///   --settings-push settings.phone.intro   (with --settings account) the page; in demo the code is 12345, the number
///                                          ending in 00 is taken
func installPhoneChange(_ app: AppContext) {
    let alert = settingsUI.onAlert
    settingsUI.onAlert = { title, text, options, buttons, done in
        guard text == app.strings("ChangePhone.UseMobile") else { alert?(title, text, options, buttons, done); return }
        app.modals.openAlert(title: app.strings("EditAccount.ChangeNumber"), text: app.strings("ChangePhoneNumber.Intro.Alert"),
                         buttons: [.init("ok", app.strings("Navigation.Next"), .accent), .init("cancel", app.strings("Alert.Cancel", fallback: "Cancel"))]) { id, _ in
            if id == "ok" { startPhoneChange(app) }
        }
    }
    guard let demo = app.demo else { return }
    demo.server.on("sendPhoneNumberCode") { request in
        if request.string("phone_number")?.hasSuffix("00") == true { return TDObject("error", ["code": 400, "message": "PHONE_NUMBER_OCCUPIED"]) }
        return TDObject("authenticationCodeInfo", ["phone_number": request.string("phone_number") ?? "", "type": ["@type": "authenticationCodeTypeSms", "length": 5], "timeout": 60])
    }
    demo.server.on("checkPhoneNumberCode") { request in
        request.string("code") == "12345" ? TDObject("ok") : TDObject("error", ["code": 400, "message": "PHONE_CODE_INVALID"])
    }
}

private func startPhoneChange(_ app: AppContext) {
    let change = PhoneChange(strings: app.strings) { app.account.client.send($0, completion: $1) }
    phoneChange = change
    let flow: AuthFlow = change.flow
    let libraries = Screens.declarations(AuthFlow.libraryNames)
    flow.install(into: libraries)
    var views: [String: LoomView] = [:]
    for (step, document) in [("phone", "auth.phone"), ("code", "auth.code")] {
        do {
            let view = try app.makeView(document, libraries: libraries)
            view.backgroundToken = "background"
            view.hostedLayers = nil // the sign-in's animations (SettingsDetailView.push)
            views[step] = view
        } catch { FileHandle.standardError.write(Data("alkugram: \(document).loom: \(error)\n".utf8)); return }
    }
    let bound = ["authPhone.code": "phoneCode", "authPhone.number": "phoneNumber"]
    flow.host.secretText = { name in
        if let state = bound[name] { return views["phone"]?.runtime.value(of: state)?.text ?? "" }
        return name == "authCode.code" ? views["code"]?.secretField(name).text ?? "" : ""
    }
    flow.host.setSecretText = { name, text in
        if let state = bound[name] { views["phone"]?.runtime.set(state, .string(text)); return }
        guard name == "authCode.code", let field = views["code"]?.secretField(name) else { return }
        if text.isEmpty { field.clear() } else { field.set(text) }
    }
    flow.host.focus = { id in _ = views.values.contains { $0.window != nil && $0.focusField(id: id) } }
    flow.host.menu = { items, pick in
        showAccountsDialog(["kind": .string("menu"), "items": .list(items.map { .record(["id": .string($0.id), "title": .string($0.title)]) })]) { id in
            if let id { pick(id) }
        }
    }
    flow.host.openURL = authFlow.host.openURL
    views["code"]?.secretField("authCode.code").onSubmit = { [weak flow] _ in flow?.submitCode() }
    let title = app.strings("EditAccount.ChangeNumber")
    change.onStep = { step in
        let top = settingsDetail.stack.last?.view
        guard let view = views[step], top !== view else { return }
        if step == "phone", top === views["code"] { settingsDetail.pop(); return }
        settingsDetail.push(view, title: title, key: "EditAccount.ChangeNumber", name: "phoneChange." + step)
        app.after(0.1) { flow.host.focus(step == "phone" ? "phoneNumber" : "code") }
    }
    change.onError = { app.modals.toast($0); flow.host.focus("phoneNumber") }
    change.onDone = { text in
        // Back at the page the change was started from.
        while settingsDetail.stack.count > 1, settingsDetail.stack.last?.name.hasPrefix("phoneChange.") == true || settingsDetail.stack.last?.name == "settings.phone.intro" { settingsDetail.pop() }
        app.modals.toast(text)
        phoneChange = nil
    }
    change.start()
}

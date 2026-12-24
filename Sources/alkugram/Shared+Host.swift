import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import TDClient

/// The shared building blocks' wiring, and the example of a feature's host file: the message actions' and Settings'
/// dialogs go to the window's modals. Command line, demo mode only:
///   --peer-picker one|many|contacts|limit [--peer-pick <id,id…>] [--peer-query <text>]
///     --demo-confirm presses the picker's or the modal's button
///   --modal alert1|alert2|alert3|options|form|form-error|input|values|toast
///   --demo-send text|sticker|file|gif       sends with a reply to the open chat's newest message and prints the request
///   --demo-ttl <days> [--demo-refuse]       changes the account's TTL as Settings does (the server refusing it)
func installShared(_ app: AppContext, settingsUI: SettingsUILibrary) {
    let modals = app.modals
    app.actions.modal.present = { title, info, options, ok, cancel, destructive, width, done in
        let modal = modals.openAlert(title: title, text: info, options: options.map { ($0.text, $0.on) },
                                     buttons: [.init("ok", ok, destructive ? .red : .accent)] + (cancel.isEmpty ? [] : [.init("cancel", cancel)]), width: width) { done($0 == "ok", $1) }
        return { modal?.finish(nil) }
    }
    // Settings pages keep their own menu, which opens at their right click.
    let menu = settingsUI.onMenu
    modals.connect(settingsUI)
    settingsUI.onMenu = menu
    app.settings.onError = { modals.toast($0) }
    guard app.demo != nil else { return }
    installSharedDemo(app)
}

private func installSharedDemo(_ app: AppContext) {
    let modals = app.modals, confirms = app.flag("--demo-confirm")
    if let kind = app.option("--peer-picker") {
        let picks = (app.option("--peer-pick") ?? "").split(separator: ",").map(String.init), query = app.option("--peer-query")
        var request = PeerPickerRequest()
        switch kind {
        case "many": request = .init(source: .contactsAndChats, limit: 0)
        case "contacts": request = .init(source: .contacts, kinds: .users, limit: 0)
        case "limit": request = .init(limit: 2)
        default: request.actions = [.init(title: app.strings("Compose.Popover.NewGroup", fallback: "New Group"), icon: "icon.sidebar.Group") {}]
        }
        app.demo?.server.on("getContacts") { _ in TDObject("users", ["total_count": 3, "user_ids": [2001, 2002, 2003]]) }
        app.after(0.6) {
            app.after(1) {
                guard let view = app.pickers.session?.modal?.view else { return }
                for id in picks { view.handle("togglePeer", [.string(id)]) }
                if confirms { view.handle("primary") }
                if let query { view.runtime.set("query", .string(query)); view.handle("searchChanged", [.string(query)]) }
            }
            print("alkugram: picked \(await app.pickers.pick(request)?.description ?? "nothing")")
        }
    }
    if let kind = app.option("--modal") {
        if confirms { app.after(1.6) { modals.top?.press() } }
        app.after(0.6) { await showDemoModal(app, kind) }
    }
    if let kind = app.option("--demo-send") {
        app.after(1) { demoSend(app, kind) }
    }
    if let days = app.option("--demo-ttl").flatMap(Int.init) {
        if app.flag("--demo-refuse") { app.demo?.server.fail("setAccountTtl", "TTL_DAYS_INVALID") }
        app.after(1) { app.settings.setAccountTtl(days: days) }
    }
}

@MainActor
private func showDemoModal(_ app: AppContext, _ kind: String) async {
    let modals = app.modals, strings = app.strings
    let text = strings("ChatList.Filter.Confirm.Remove.Text", fallback: "Are you sure you want to remove this folder?")
    let title = strings("ChatList.Filter.Confirm.Remove.Header", fallback: "Delete Folder")
    let ok = strings("ChatList.Filter.Confirm.Remove.OK", fallback: "Delete"), cancel = strings("Alert.Cancel", fallback: "Cancel")
    var answer = ""
    switch kind {
    case "alert1": modals.info(title: title, text: text)
    case "alert2": answer = "\(await modals.confirm(title: title, text: text, ok: ok, destructive: true))"
    case "alert3":
        answer = "\(await modals.alert(title: title, text: text, buttons: [.init("ok", ok, .red), .init("more", strings("Modal.Done", fallback: "Done")), .init("cancel", cancel)]))"
    case "options": answer = "\(await modals.alert(title: title, text: text, options: [(ok, true), (title, false)], buttons: [.init("ok", ok, .accent), .init("cancel", cancel)]))"
    case "input": answer = await modals.input(title: title, placeholder: strings("ChatList.Filter.Name.Placeholder", fallback: "Folder Name"), value: "Work", limit: 32) ?? "nil"
    case "values":
        let values = ["1", "2", "3"].map { Value.record(["title": .string($0), "words": .list([.string($0)])]) }
        answer = "\(String(describing: await modals.present("input.values", title: title, state: ["values": .list(values)])))"
    case "toast": modals.toast(text, title: title)
    default:
        var form = ModalForm(title: title, sections: [
            .init(header: strings("ChatList.Filter.Name.Header", fallback: "FOLDER NAME"), rows: [
                .text("name", placeholder: strings("ChatList.Filter.Name.Placeholder", fallback: "Folder Name"), value: kind == "form-error" ? "" : "Work", limit: 12),
                .toggle("muted", strings("ChatList.Filter.MutedChats", fallback: "Muted"), on: true)]),
            .init(footer: text, rows: [.choice("kind", options: [("groups", strings("ChatList.Filter.Groups", fallback: "Groups")),
                                                                  ("channels", strings("ChatList.Filter.Channels", fallback: "Channels"))], selected: "channels")]),
        ])
        form.check = { $0.text("name").isEmpty ? .init("name", strings("UnknownError", fallback: "An error occurred, please try again later.")) : nil }
        if kind == "form-error" { app.after(0.3) { modals.top?.press() } }
        answer = "\(String(describing: await modals.form(form)))"
    }
    if !answer.isEmpty { print("alkugram: modal \(kind): \(answer)") }
}

private func demoSend(_ app: AppContext, _ kind: String) {
    guard let chat = app.pane.writeChatId, let last = app.account.history.messages(chat).last(where: { !$0.isService }) else { return }
    app.pane.setReply(last.id)
    let file: [String: Any] = ["@type": "inputFileLocal", "path": "/tmp/demo"]
    let content: [String: Any]
    switch kind {
    case "sticker": content = ["@type": "inputMessageSticker", "sticker": ["@type": "inputSticker", "sticker": file, "width": 512, "height": 512], "emoji": "👍"]
    case "gif": content = ["@type": "inputMessageAnimation", "animation": ["@type": "inputAnimation", "animation": file, "duration": 1, "width": 100, "height": 100]]
    case "file": content = ["@type": "inputMessageDocument", "document": ["@type": "inputDocument", "document": file]]
    default: content = ["@type": "inputMessageText", "text": ["@type": "formattedText", "text": "Demo reply", "entities": []]]
    }
    app.pane.send([[content]])
}

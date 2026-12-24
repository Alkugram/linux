import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// The Downloads tab of the list's search: chatlist.downloads.loom in the results' place. The tab is there once a file
/// was downloaded from a chat. For shots: `--search "" --search-tab downloads` with `--demo-downloads`.
func installDownloads(_ app: AppContext, search: ChatSearch, results: LoomView) {
    let downloads = Downloads(account: app.account, history: app.history, strings: app.strings)
    if let demo = app.demo {
        demo.installDownloads()
        if app.flag("--demo-downloads") { demo.fillDownloads() }
    }
    let libraries = Screens.declarations(["downloads", "ui"])
    downloads.install(into: libraries)
    let ui = SettingsUILibrary()
    ui.install(into: libraries)
    app.modals.connect(ui)
    let view: LoomView
    do { view = try app.makeView("chatlist.downloads", libraries: libraries) } catch { fail("chatlist.downloads: \(error)") }

    downloads.onError = { app.modals.toast($0) }
    downloads.onAction = { what, message in
        switch what {
        case "open": if let path = app.account.files.state(message.file).path { historyFiles?.open(path, message) }
        case "finder": if let path = app.account.files.state(message.file).path { historyFiles?.onReveal?(path) }
        case "save": historyFiles?.save(message)
        case "forward": app.actions.forward([message.id], from: message.chatId)
        case "goto": searchHost?.openMessage(message.chatId, message.id)
        default: break
        }
    }
    downloads.onChange = { search.hasDownloads = !downloads.isEmpty }
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { update in
        raw?(update)
        downloads.apply(update)
        if update.type == "updateAuthorizationState", app.account.authState == .ready { downloads.load() }
    }
    if app.demo != nil || app.account.authState == .ready { downloads.load() }

    let state = search.onState
    search.onState = {
        state?()
        let place = search.tab == .downloads ? view : results
        if app.shell.searchResults !== place { app.shell.searchResults = place }
    }
    let rows = search.onRows
    search.onRows = { rows?($0); downloads.query = search.query }
}

import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomUI

/// "Export Chat History…" in a chat's menu: what to export and where, then the progress. One export at a time; its
/// window may be closed while it runs, and the menu item brings it back.
/// "Export Telegram Data" in Settings ▸ Data and Storage does the same for the account; one of the two runs at a time.
///   --export-account <folder>   exports the account into it (demo mode only)   --export-account-window   only opens the window
///   --export <folder>   exports the open chat into it (demo mode only)   --export-window   only opens the window
@MainActor
func installChatExport(_ app: AppContext) {
    let library = ChatExportLibrary(strings: app.strings)
    let calendar = CalendarSearch(strings: app.strings)
    var running: ChatExport?
    var account: AccountExport?

    func showProgress(_ export: ChatExport) {
        app.modals.open("chat.export.progress", libraries: ["exportProgress"], implement: { ChatExportLibrary.installProgress(export, into: $0) }) { _ in }
    }
    // What a run that was killed left of an encrypted export. Not in shots of a real account: another AlkuGram may be at it.
    if app.demo != nil || shot == nil { ExportPasswordPage.sweep(app.account) }
    /// The switch "Encrypt Export": asks for the password first; given up, nothing is exported.
    func withPassword(_ encrypts: Bool, _ run: @escaping (ExportPassword?) -> Void) {
        guard encrypts else { run(nil); return }
        ExportPasswordPage.ask(app.modals, app.strings) { if let password = $0 { run(password) } }
        LoomTransaction.flush()
    }
    func start(_ chat: Int64, _ settings: ChatExport.Settings) {
        let export = ChatExport(account: app.account, chatId: chat, settings: settings, palette: app.palette)
        running = export
        // Invented files never arrive.
        if app.demo != nil { export.patience = 0.5 }
        export.onEnd = { [weak export] in
            running = nil
            switch export?.update {
            case let .completed(page):
                print("alkugram: export: \(page.path)")
                app.modals.toast(app.strings("ChatExport.Completed", fallback: "Chat history exported successfully."))
                if shot == nil { showInFileManager(page.path) }
            case let .failed(why): app.modals.toast(why, title: app.strings("ChatExport.Failed", fallback: "Failed to export chat history"))
            default: print("alkugram: export: cancelled")
            }
        }
        export.start()
        showProgress(export)
    }
    func open(_ chat: Int64) {
        if let running { showProgress(running); return }
        if let account { showProgress(account); return }
        library.start = { settings, encrypts in
            withPassword(encrypts) { var settings = settings; settings.password = $0; start(chat, settings) }
        }
        app.modals.open("chat.export", state: library.state(folder: MediaViewer.downloadsFolder), libraries: ["chatExport"], implement: library.installSettings) { _ in }
    }
    exportChatForTools = { chat, settings in
        guard running == nil, account == nil else { return false }
        start(chat, settings)
        return true
    }
    library.pickFolder = { FolderChooser.pick(title: app.strings("ChatExport.Folder", fallback: "Folder"), $0) }
    library.pickDay = { current, chosen in
        app.modals.open("calendar.search", state: calendar.state(current), libraries: ["calendarSearch", "calendarModal"], implement: calendar.install) { value in
            if let day = value?.asDouble { chosen(Date(timeIntervalSince1970: day)) }
        }
    }
    chatMenu.onExport = open

    func showProgress(_ export: AccountExport) {
        app.modals.open("export.account.progress", libraries: ["exportProgress", "peers"], implement: { libraries in
            AccountExportLibrary.installProgress(export, into: libraries, peer: { id in
                guard let chat = app.account.store.chats[id] else { return ("", "") }
                return (id == app.account.store.myId ? app.strings("Peer.SavedMessages", fallback: "Saved Messages") : chat.title, app.avatars.name(for: chat, size: 32))
            }, show: { showInFileManager($0.path) })
        }) { _ in }
    }
    func start(_ settings: AccountExport.Settings) {
        let export = AccountExport(account: app.account, settings: settings, palette: app.palette)
        account = export
        if app.demo != nil { export.patience = 0.5 }
        export.onEnd = { [weak export] in
            account = nil
            switch export?.update {
            case let .completed(page):
                print("alkugram: account export: \(page.path)")
                app.modals.toast(app.strings("ChatExport.Completed", fallback: "Chat history exported successfully."))
                if shot == nil { showInFileManager(page.path) }
            case let .failed(why): app.modals.toast(why, title: app.strings("ChatExport.Failed", fallback: "Export failed"))
            default: print("alkugram: account export: cancelled")
            }
        }
        export.start()
        showProgress(export)
    }
    func openAccount() {
        if let running { showProgress(running); return }
        if let account { showProgress(account); return }
        app.modals.open("export.account", state: AccountExportLibrary.state(library, folder: MediaViewer.downloadsFolder), libraries: ["chatExport", "fullExport"],
                        implement: { AccountExportLibrary.installSettings(into: $0, library) { settings, encrypts in
                            withPassword(encrypts) { var settings = settings; settings.password = $0; start(settings) }
                        } }) { _ in }
    }
    app.settings.onExport = openAccount
    if app.flag("--export-account-window") { app.after(1.5, openAccount) }
    if let folder = app.option("--export-account"), app.demo != nil {
        // --export-encrypted <password>: as one encrypted zip
        var settings = AccountExport.Settings(sections: AccountExport.Sections(rawValue: 2047), chats: ChatExport.Settings(folder: folder), format: .both)
        settings.password = app.option("--export-encrypted").map(ExportPassword.init)
        app.after(1.5) { start(settings) }
    }
    // --export-password-window: only the window that asks for the password.
    if app.flag("--export-password-window") { app.after(1.5) { withPassword(true) { print("alkugram: export password: \($0 == nil ? "given up" : "typed")") } } }
    if app.flag("--export-window") { app.after(1.5) { if let chat = app.pane.chatId { open(chat) } } }
    if let folder = app.option("--export"), app.demo != nil { app.after(1.5) { if let chat = app.pane.chatId { start(chat, ChatExport.Settings(folder: folder)) } } }
}

/// Exports a chat for an AI tool (McpWrite+Host.swift); false: another export runs.
nonisolated(unsafe) var exportChatForTools: ((Int64, ChatExport.Settings) -> Bool)?

/// FileManager1.ShowItems over D-Bus, else the folder itself.
func showInFileManager(_ path: String) {
    func run(_ tool: String, _ arguments: [String]) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: tool) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
    if run("/usr/bin/dbus-send", ["--session", "--print-reply", "--dest=org.freedesktop.FileManager1", "--type=method_call", "/org/freedesktop/FileManager1",
                                 "org.freedesktop.FileManager1.ShowItems", "array:string:\(URL(fileURLWithPath: path).absoluteString)", "string:"]) { return }
    _ = run("/usr/bin/xdg-open", [(path as NSString).deletingLastPathComponent])
}

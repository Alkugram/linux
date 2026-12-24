import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// Files in the chat: download, cancel, open, show in their folder, Save As… (HistoryFiles). A file is handed to
/// xdg-open only from a click, and never when it is a program.
/// For shots and checks: `--file-tap <message id>[:button|thumb|download|folder]` clicks a file row with the pointer
/// (`--file-taps <n>` times, `--file-every <seconds>` apart), `--file-save <path>` answers the save dialog, `--file-save-as <message id>` picks Save As….
func installFiles(_ app: AppContext, view: LoomView, clicks: HistoryClicks, voice: VoicePlayback) {
    let files = HistoryFiles(account: app.account, history: app.history, strings: app.strings)
    historyFiles = files
    var played: [String: Value] = [:], moving: [String: Value] = [:]
    func push() { view.runtime.set("live", .record(LoomRecord(moving.merging(played) { $1 }))) }
    voice.onLive = { value in
        played = [:]
        if case let .record(rows) = value { for (key, row) in rows { played[key] = row } }
        push()
    }
    files.onLive = { rows in moving = rows; push() }
    files.onToast = { app.modals.toast($0) }
    files.onOpen = { path in
        print("alkugram: file: open \(path)")
        guard !quiet else { return }
        DesktopFiles.open(path)
    }
    files.onReveal = { path in
        print("alkugram: file: show in folder \(path)")
        guard !quiet else { return }
        DesktopFiles.reveal(path)
    }
    files.onSaveDialog = { name, done in
        if let place = app.option("--file-save") { done(place); return }
        FileChooser.save(title: app.strings("Chat.Context.SaveMedia", fallback: "Save As..."), name: name, folder: MediaViewer.downloadsFolder, done)
    }
    app.actions.onSave = { files.save($0) }
    let click = clicks.onClick
    clicks.onClick = { target, row in
        if target.hasPrefix("file:") { files.tap(target) } else { click?(target, row) }
    }
    if let spec = app.option("--file-tap") {
        let times = app.option("--file-taps").flatMap(Int.init) ?? 1, every = app.option("--file-every").flatMap(Double.init) ?? 1
        for index in 0..<times {
            app.after((app.demo != nil ? 1.5 : max(1.5, after - 6)) + Double(index) * every) { clickRow(spec, "file", app, view) }
        }
    }
    if let id = app.option("--file-save-as").flatMap(Int64.init) {
        app.after(1.5) { app.account.history.messages(app.history.chatId ?? 0).first { $0.id == id }.map(files.save) }
    }
    app.demo?.installFiles()
}

/// Opens, saves and shows files for other places too (the Downloads tab).
private(set) var historyFiles: HistoryFiles?

/// Headless shots start no other programs.
private var quiet: Bool { shot != nil && !flag("--files-for-real") }

/// The desktop's own programs for files, started without waiting for them.
enum DesktopFiles {
    static func open(_ path: String) { start(["/usr/bin/xdg-open", path]) }

    /// FileManager1.ShowItems selects the file in the file manager; without one its folder opens.
    static func reveal(_ path: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            // dbus-send splits an array at commas.
            let url = URL(fileURLWithPath: path).absoluteString.replacingOccurrences(of: ",", with: "%2C")
            if run(["/usr/bin/dbus-send", "--session", "--print-reply", "--dest=org.freedesktop.FileManager1", "--type=method_call",
                    "/org/freedesktop/FileManager1", "org.freedesktop.FileManager1.ShowItems", "array:string:\(url)", "string:"]) { return }
            _ = run(["/usr/bin/xdg-open", (path as NSString).deletingLastPathComponent])
        }
    }

    private static func start(_ command: [String]) {
        DispatchQueue.global(qos: .userInitiated).async { _ = run(command) }
    }

    @discardableResult
    private static func run(_ command: [String]) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: command[0]) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

/// Clicks a message's target with the pointer (`pointerClick`, through the view's own press handling). `spec`:
/// `<message id>[:<last part of the target>]`; `kind`: what the target starts with.
func clickRow(_ spec: String, _ kind: String, _ app: AppContext, _ view: LoomView) {
    let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
    guard let id = Int64(parts[0]) else { return }
    for key in app.history.rows(forMessage: id) {
        guard let hit = app.history.hits(row: key).first(where: { $0.target.hasPrefix(kind + ":") && (parts.count < 2 || $0.target.hasSuffix(":" + parts[1])) }),
              let element = view.element(id: "m\(key)") else { continue }
        let row = view.rect(of: element)
        let point = CGPoint(x: row.minX + hit.rect.midX, y: row.minY + hit.rect.midY)
        print("alkugram: click \(hit.target) at \(Int(point.x)),\(Int(point.y))")
        pointerClick(view, at: point)
        return
    }
    print("alkugram: click: message \(id) shows no \(kind) \(parts.count > 1 ? parts[1] : ""); it has \(app.history.rows(forMessage: id).flatMap { app.history.hits(row: $0).map(\.target) })")
}

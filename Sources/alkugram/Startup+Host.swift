import AlkuCore
import AlkuDesktop
import AlkuLoom
import Foundation

/// Settings ▸ General ▸ Start with the System: the startup entry in ~/.config/autostart, with `--hidden` when the window is to
/// stay away (Tray+Host.swift). Demo mode and shots write to a folder of their own, never to the desktop's.
/// `--autostart-dir <folder>` names another one.
func installStartup(_ app: AppContext) {
    let settings = LocalSettings.shared, rows = app.settings.system
    // A Flatpak cannot write the desktop's folder: it would have to ask the Background portal.
    guard !FileManager.default.fileExists(atPath: "/.flatpak-info") else { return }
    let folder = app.option("--autostart-dir").map { URL(fileURLWithPath: $0) }
        ?? (app.demo != nil || shot != nil ? URL(fileURLWithPath: directory).appendingPathComponent("autostart") : Autostart.defaultDirectory())
    func entry() -> Autostart {
        Autostart(directory: folder, command: [Autostart.program()] + (settings.bool("general.startHidden") ? ["--hidden"] : []))
    }
    func attempt(_ body: () throws -> Void) {
        do { try body() } catch { FileHandle.standardError.write(Data("alkugram: startup entry: \(error.localizedDescription)\n".utf8)) }
    }
    rows.autostart = { entry().isOn }
    rows.setAutostart = { on in attempt { try entry().set(on) } }
    let general = app.settings.onGeneral
    app.settings.onGeneral = { name in
        general?(name)
        if name == "startHidden" { attempt { try entry().refresh() } }
    }
    // The app may have moved since (another AppImage).
    app.after(3) { attempt { try entry().refresh() } }
}

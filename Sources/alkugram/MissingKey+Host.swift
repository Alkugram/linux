import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUILinux

/// Shows the window about the missing API credentials and waits: the credentials once the user has put them in place and
/// pressed Check Again; the app ends when the window is closed. The terminal gets the reason too. No value is ever shown.
func askForCredentials(palette: Palette, scale: Double) -> ApiCredentials {
    let reason = "no API credentials: set ALKUGRAM_API_ID and ALKUGRAM_API_HASH or ~/.config/AlkuGram/api.json, or use --test-dc"
    let theme = AppTheme(palette: palette, scale: scale).loomTheme, strings = Strings.shared, size = CGSize(width: 520, height: 400)
    let libraries = Screens.declarations([])
    var context = LoomUIContext(theme: theme, localize: { strings($0) })
    context.libraries = libraries
    guard let document = try? Screens.compile("alkugram.api.missing", libraries: libraries) else { fail(reason) }
    FileHandle.standardError.write(Data("alkugram: \(reason)\n".utf8))
    let view = LoomView(document: document, theme: theme, environment: AppEnvironment(strings: strings), frame: CGRect(origin: .zero, size: size), native: context, trust: .app)
    view.backgroundToken = "background"
    view.runtime.set("file", .string("~/.config/AlkuGram/api.json"))
    view.runtime.set("damaged", .bool(ApiCredentials.fileExists))
    let window = LoomLinuxWindow(title: "AlkuGram", size: size)
    var found: ApiCredentials?
    view.onEmit = { name, _ in
        switch name {
        case "site":
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xdg-open")
            process.arguments = ["https://my.telegram.org"]
            try? process.run()
        case "check":
            found = ApiCredentials.user()
            if found != nil { window.close(); return }
            view.runtime.set("damaged", .bool(ApiCredentials.fileExists))
            view.handle("failed")
        default: window.close()
        }
    }
    window.contentView = view
    window.show()
    if let script = option("--key-do") { // for checks: the steps of --do (Script+Host) in this window
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await runScript(script, every: 0.6, in: window) { window.snapshot()?.png() }
        }
    }
    LoomLinuxDisplay.shared.run()
    guard let found else { fflush(stdout); _exit(1) }
    return found
}

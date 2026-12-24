import AlkuCore
import AlkuDesktop
import AlkuLoom
import CAlkuWeb
import Foundation
import LoomUICore
import TDClient

/// Mini apps in windows of their own (docs/bots.md). Command line, demo mode: `--webapp-html <file>` shows that page in
/// place of the demo's, `--webapp-shot <file>` writes the window as a PNG, `--webapp-press <button,…>` presses its
/// buttons ("main"), `--webapp-answer <n>` answers its dialogs.
@MainActor
func installWebApps(_ app: AppContext, bots: BotActions) {
    let folder = app.account.config.directory.appendingPathComponent("webapps", isDirectory: true)
    let apps = WebApps(account: app.account, strings: app.strings, modals: app.modals, bots: bots, palette: app.palette, folder: folder)
    webApps = apps
    apps.log = { print("alkugram: \($0)") }
    apps.openTelegramLink = { openLink($0) }
    apps.openOutside = { openExternal($0) }
    apps.showMain = { app.window.show() }
    apps.readClipboard = { TextClipboard.read($0) }
    apps.composeStory = { path, caption in
        guard let posting = storyPosting else { return }
        posting.compose(path)
        if !caption.isEmpty { posting.composer?.setCaption(caption) }
        LoomTransaction.flush()
    }
    apps.secrets = WebAppSecrets(keyring: app.demo != nil ? MemoryKeyring() : SecretService.onSessionBus(), folder: folder) { app.account.store.myId }
    installQRScanner(app, apps: apps)
    apps.saved = { path in
        print("alkugram: mini app: saved \(path)")
        app.modals.toast(app.strings("GalleryView.FastSave.Image1", fallback: "Saved to Downloads").replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]()", with: ""))
    }
    let demo = app.demo != nil, strings = app.strings
    apps.checkEngine = {
        if let problem = alkuweb_check().map({ String(cString: $0) }) {
            if problem == "sandbox" { throw WebAppNoSandbox() }
            throw WebKitMissing(text: problem)
        }
    }
    apps.makeWindow = { bot, title in
        // Each bot has cookies and storage of its own; demo mode keeps none.
        let window = WebKitWindow(folder: demo ? nil : folder.appendingPathComponent(String(bot), isDirectory: true), title: title, strings: strings)
        if demo {
            window.page = app.option("--webapp-html").flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? DemoBots.page
            window.answer = app.option("--webapp-answer").flatMap(Int.init)
            for (index, name) in (app.option("--webapp-press") ?? "").split(separator: ",").enumerated() { app.after(3 + Double(index)) { window.onEvent?(String(name)) } }
            // --webapp-download <address>: fetches it as a page's file and says where it is (checks; http too).
            if let url = app.option("--webapp-download") { app.after(3) { Task { @MainActor in print("alkugram: mini app download: \(await window.download(url) ?? "failed")") } } }
            if let path = app.option("--webapp-shot") { app.after(5) { _ = window.shot(path) }
                app.after(6) { print("alkugram: mini app shot \(window.shot(path))") } }
        }
        return window
    }
    bots.openWebApp = { request in
        guard bots.active else { return }
        Task { @MainActor in await apps.open(request) }
    }
    app.after(0) { linkOpener?.openWebApp = bots.openWebApp }
    app.after(0) {
        linkOpener?.openGuard = { bot, query in
            guard bots.active else { return }
            Task { @MainActor in await apps.openGuard(bot: bot, query: query) }
        }
    }
    apps.onJoined = { chat in
        app.openChat(chat)
        LoomTransaction.flush()
    }
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { update in
        raw?(update)
        if update.type == "updateChatJoinResult" { MainActor.assumeIsolated { apps.handle(update) } }
    }
    app.onTheme { palette in
        MainActor.assumeIsolated {
            apps.palette = palette
            for session in apps.sessions { session.themeChanged() }
        }
    }
    // The passcode covers the main window only: these leave the screen until the unlock.
    app.after(0) { windowLock?.onChange = { apps.isLocked = $0 } }
    app.after(0) { apps.isLocked = windowLock?.isLocked ?? false }
    // Signing out closes the apps and forgets what they stored.
    let state = app.account.onAuthorizationState
    app.account.onAuthorizationState = { object in
        state?(object)
        guard object.type == "authorizationStateLoggingOut" else { return }
        MainActor.assumeIsolated { apps.closeAll(); apps.secrets?.forget() }
        try? FileManager.default.removeItem(at: folder)
    }
}

/// For invoices of mini apps (Payments+Host.swift).
var webApps: WebApps?

private struct WebKitMissing: Error { var text: String }

@MainActor
private final class WebKitWindow: WebAppWindow {
    var onMessage: ((String, String, String, String?) -> Void)?
    var onEvent: ((String) -> Void)?
    var onOutside: ((String) -> Void)?
    /// Demo mode's page and answer to dialogs.
    var page: String?
    var answer: Int?
    private var web: OpaquePointer?

    init(folder: URL?, title: String, strings: Strings) {
        // The window keeps this object until it closes.
        var callbacks = alkuweb_callbacks()
        callbacks.context = Unmanaged.passRetained(self).toOpaque()
        callbacks.message = { context, json, address in
            guard let context, let json, let address else { return }
            let window = Unmanaged<WebKitWindow>.fromOpaque(context).takeUnretainedValue(), current = String(cString: address)
            guard let parts = (try? JSONSerialization.jsonObject(with: Data(String(cString: json).utf8))) as? [String: String],
                  let origin = parts["origin"], let event = parts["event"] else { return }
            MainActor.assumeIsolated { window.onMessage?(origin, event, parts["data"] ?? "", WebAppBridge.origin(current)) }
        }
        callbacks.event = { context, name in
            guard let context, let name else { return }
            let window = Unmanaged<WebKitWindow>.fromOpaque(context).takeUnretainedValue(), event = String(cString: name)
            MainActor.assumeIsolated {
                switch event {
                case "large", "compact":
                    LocalSettings.shared.set(WebAppWindowSize.key, event == "large")
                    window.fit(large: event == "large")
                default: window.onEvent?(event)
                }
            }
        }
        callbacks.outside = { context, address in
            guard let context, let address else { return }
            let window = Unmanaged<WebKitWindow>.fromOpaque(context).takeUnretainedValue(), url = String(cString: address)
            MainActor.assumeIsolated { window.onOutside?(url) }
        }
        web = alkuweb_new(folder?.path, title, strings("WebApp.Reload", fallback: "Reload Page"), strings("WebApp.Settings", fallback: "Settings"), Int32(WebAppWindowSize.compact.width), Int32(WebAppWindowSize.compact.height), callbacks)
        let large = LocalSettings.shared.bool(WebAppWindowSize.key)
        alkuweb_menu(web, strings("WebApp.Fullscreen", fallback: "Fullscreen"), strings("AlkuGram.Bot.App.LargeWindow", fallback: "Browser Window"),
                     strings("AlkuGram.Bot.App.CompactWindow", fallback: "Compact Window"), large ? 1 : 0)
        if large { fit(large: true) }
    }

    /// "…" ▸ Browser Window and Compact Window; the next one opens in the size chosen last.
    private func fit(large: Bool) {
        guard let web else { return }
        var width: Int32 = 0, height: Int32 = 0
        alkuweb_monitor(web, &width, &height)
        let size = large ? WebAppWindowSize.large(screen: CGSize(width: Double(width), height: Double(height))) : WebAppWindowSize.compact
        alkuweb_resize(web, Int32(size.width), Int32(size.height))
    }

    var size: (width: Double, height: Double) {
        var width: Int32 = 0, height: Int32 = 0
        if let web { alkuweb_size(web, &width, &height) }
        return (Double(width), Double(height))
    }

    func load(_ url: String) {
        guard let web else { return }
        if let page { alkuweb_open_html(web, page, url) } else { alkuweb_open(web, url) }
    }

    func run(_ script: String) { if let web { alkuweb_run(web, script) } }

    func setButton(_ name: String, visible: Bool, active: Bool, busy: Bool, text: String, color: String?, textColor: String?) {
        if let web { alkuweb_button(web, name, visible ? 1 : 0, active ? 1 : 0, busy ? 1 : 0, text, color, textColor) }
    }

    func setBackground(_ color: String) { if let web { alkuweb_background(web, color) } }

    func ask(_ title: String, _ text: String, _ buttons: [String]) async -> Int? {
        guard let web else { return nil }
        print("alkugram: mini app dialog: \(buttons.count) buttons")
        if let answer { return answer }
        return await withCheckedContinuation { continuation in
            let box = Unmanaged.passRetained(Answer(continuation)).toOpaque()
            var texts: [UnsafePointer<CChar>?] = buttons.map { UnsafePointer(strdup($0)) }
            texts.append(nil)
            alkuweb_ask(web, title, text, texts, -1, { context, button in
                guard let context else { return }
                Unmanaged<Answer>.fromOpaque(context).takeRetainedValue().continuation.resume(returning: button < 0 ? nil : Int(button))
            }, box)
            for text in texts { free(UnsafeMutablePointer(mutating: text)) }
        }
    }

    func setFullscreen(_ on: Bool) { if let web { alkuweb_fullscreen(web, on ? 1 : 0) } }

    func download(_ url: String) async -> String? {
        guard let web else { return nil }
        let path = NSTemporaryDirectory() + "/alkugram-app-\(UUID().uuidString)"
        let done: Int? = await withCheckedContinuation { continuation in
            alkuweb_download(web, url, path, { context, done in
                guard let context else { return }
                Unmanaged<Answer>.fromOpaque(context).takeRetainedValue().continuation.resume(returning: Int(done))
            }, Unmanaged.passRetained(Answer(continuation)).toOpaque())
        }
        return done == 1 ? path : nil
    }

    func setHidden(_ hidden: Bool) { if let web { alkuweb_hide(web, hidden ? 1 : 0) } }

    func close() {
        guard let web else { return }
        self.web = nil
        alkuweb_close(web)
        // After WebKit's last signals.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { Unmanaged.passUnretained(self).release() }
    }

    func shot(_ path: String) -> Bool { web.map { alkuweb_shot($0, path) != 0 } ?? false }

    private final class Answer {
        let continuation: CheckedContinuation<Int?, Never>
        init(_ continuation: CheckedContinuation<Int?, Never>) { self.continuation = continuation }
    }
}

import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUILinux

/// Shows the recovery window when the user's own run before this one crashed right after it opened, then marks a crash of this
/// one. Never in shots, demo mode, on other folders or on the test servers, unless asked for:
///   --crash-recovery        the window, here and now; its reset only says what it would delete
///   --crash-marks <folder>  marks and reads crashes there (for checks with --demo)
///   --crash-now <seconds>   crashes, for checks with --crash-marks
func recoverFromCrash(palette: Palette, scale: Double) {
    let isAsked = flag("--crash-recovery"), marks = option("--crash-marks").map { URL(fileURLWithPath: $0) }, crash = option("--crash-now").flatMap(Double.init)
    let root = AccountsDirectory.defaultRoot().standardizedFileURL
    let isUsers = !demo && shot == nil && !testDC && URL(fileURLWithPath: directory).standardizedFileURL.path.hasPrefix(root.path + "/")
    guard let folder = marks ?? (isUsers ? root.deletingLastPathComponent() : nil) else {
        if isAsked { showRecovery(palette: palette, scale: scale, files: nil) }
        return
    }
    let marker = CrashRecovery.take(folder)
    if let marker { print("alkugram: the run before crashed: signal \(marker.signal) after \(marker.seconds) s") }
    if isAsked || marker?.isInstant == true {
        showRecovery(palette: palette, scale: scale, files: isUsers && marks == nil && !isAsked ? CrashRecovery.local(accounts: root, settings: LocalSettings.shared.url) : nil)
    }
    CrashRecovery.arm(folder)
    if let crash, marks != nil { DispatchQueue.main.asyncAfter(deadline: .now() + crash) { raise(SIGSEGV) } }
}

/// Waits until the window is closed. `files`: what a confirmed reset deletes; nil when this run must not delete anything.
private func showRecovery(palette: Palette, scale: Double, files: [URL]?) {
    let look = AppTheme(palette: palette, scale: scale), strings = Strings.shared, size = CGSize(width: 420, height: 432)
    look.generated["recoveryIcon"] = { _ in AppIcons.searchPath.flatMap { AuthScreen.photoImage($0 + "/hicolor/256x256/apps/org.alkugram.AlkuGram.png") } }
    let theme = look.loomTheme, libraries = Screens.declarations([])
    var context = LoomUIContext(theme: theme, localize: { strings($0) })
    context.libraries = libraries
    guard let document = try? Screens.compile("recovery.window", libraries: libraries) else { return }
    let view = LoomView(document: document, theme: theme, environment: AppEnvironment(strings: strings), frame: CGRect(origin: .zero, size: size), native: context, trust: .app)
    view.backgroundToken = "background"
    let window = AppWindow(title: strings("CrashRecovery.Title"), size: size)
    var model = CrashRecovery.Model(), quits = false
    func draw() { for (name, value) in model.state(strings) { view.runtime.set(name, value) } }
    func follow(_ step: CrashRecovery.Model.Step) {
        draw()
        switch step {
        case .none: break
        case .goOn: window.close()
        case .quit: quits = true; window.close()
        case let .open(page):
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xdg-open")
            process.arguments = [page]
            try? process.run()
        case .check:
            Task { @MainActor in
                // The click is the user's leave for this one question; a run that is not theirs asks nobody.
                let checker = AlkuGramUpdateChecker(service: AlkuGramService(allowed: files != nil)), answer = await checker.check(force: true)
                switch answer {
                case .nothing, .upToDate: model.update = .upToDate
                case let .available(update): model.update = .available(version: update.version.isEmpty ? String(update.build) : update.version, page: update.url, opened: false)
                case .failed: model.update = .failed(checker.words(answer)?.text ?? "")
                }
                draw()
            }
        case .reset:
            guard let files else { print("alkugram: a reset was confirmed; this run deletes nothing"); window.close(); return }
            for left in CrashRecovery.reset(files) { FileHandle.standardError.write(Data("alkugram: could not delete \(left.path)\n".utf8)) }
            // Everything read before the reset is read anew.
            fflush(stdout)
            var again: [UnsafeMutablePointer<CChar>?] = [strdup(CommandLine.arguments[0]), nil]
            execv("/proc/self/exe", &again)
            fail("could not start again: \(String(cString: strerror(errno)))")
        }
    }
    view.runtime.set("icon", .string("recoveryIcon:app"))
    view.runtime.set("appearance", .string(palette.isDark ? "dark" : "light"))
    view.runtime.set("glow", palette.isDark ? .list([.string("#2481cc52"), .string("#2481cc00")]) : .list([.string("#2481cc33"), .string("#2481cc00")]))
    draw()
    view.onEmit = { name, _ in follow(model.press(name)) }
    window.onKey = { event in
        switch event.keyCode {
        case 36, 76: follow(model.pressReturn()); return true
        case 53: follow(model.pressEscape()); return true
        default: return false
        }
    }
    window.contentView = view
    window.show()
    if let picture = shot { // asked for with --crash-recovery only
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if let png = window.snapshot()?.png() { try? Data(png).write(to: URL(fileURLWithPath: picture)) }
            fflush(stdout)
            _exit(0)
        }
    } else if let script = option("--key-do") {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            await runScript(script, every: 0.6, in: window) { window.snapshot()?.png() }
        }
    }
    LoomLinuxDisplay.shared.run()
    if quits { fflush(stdout); _exit(0) }
}

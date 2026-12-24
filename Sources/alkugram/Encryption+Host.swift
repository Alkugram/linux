import AlkuCore
import AlkuDesktop
import AlkuLoom
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import LoomUILinux

/// The keys of the accounts' databases (DatabaseKeys) and what the window does with them: it waits for the passcode or the
/// keyring before TDLib starts, explains a key that cannot be had, and encrypts an account that has no key yet.
///
/// THE SWITCH: an account that signed in before encryption stays as it is until the user presses Settings ▸ Privacy ▸ Passcode ▸
/// "Encrypt This Account's Data" (`EncryptionHost.encrypt`, the only caller of `DatabaseKeys.migrate` for a plain database).
/// Accounts added from now on are encrypted from their first start.
///
///   --demo-encryption <off|keyring|file|passcode|unfinished|damaged>  (with --demo) what the page says; `off` can be pressed
@MainActor final class EncryptionHost {
    let keys: DatabaseKeys?
    private let app: AppContext
    private var demoState: String
    private var working = false
    /// Headless shots never ask the desktop to unlock anything.
    private var prompts: Bool { shot == nil }
    private var started = false

    init(_ app: AppContext, passcode: PasscodeStore) {
        self.app = app
        demoState = demo ? app.option("--demo-encryption") ?? "" : ""
        keys = demo ? nil : DatabaseKeys(root: accountsDirectory.root, keyring: SecretService.onSessionBus(), passcode: passcode)
        keys?.repairPasscode()
        keys?.onChange = { [weak self] in self?.app.settings.passcodeChanged() }
        app.settings.encryption = { [weak self] in self?.state ?? "" }
        app.settings.onEncrypt = { [weak self] in self?.encrypt() }
    }

    /// For the settings page (settings.passcode_settings.loom).
    var state: String {
        guard let keys else { return working ? "working" : demoState }
        if working { return "working" }
        switch keys.status(currentFolder) {
        case .absent: return ""
        case .plain: return "off"
        case .unfinished: return "unfinished"
        case .damaged: return "damaged"
        case let .encrypted(protection): return protection.rawValue
        }
    }

    // MARK: Opening the account

    /// Starts TDLib once the key is there. An account with a key waits behind the passcode; one without starts at once.
    func openAccount() {
        guard let keys else { app.account.start(); return }
        if keys.needsPasscode(currentFolder), let lock = windowLock, !lock.isLocked { lock.lock() }
        if let lock = windowLock, lock.isLocked, keys.status(currentFolder) != .plain { lock.afterUnlock = { [weak self] in self?.obtain() }; return }
        obtain()
    }

    private func obtain() {
        guard let keys, !started else { return }
        Task { @MainActor in
            do {
                app.account.databaseKeys = try await keys.candidates(currentFolder, prompt: prompts)
            } catch {
                FileHandle.standardError.write(Data("alkugram: database key: \(error)\n".utf8))
                explain(Self.reason(error))
                return
            }
            started = true
            app.account.onDatabase = { [weak self] key in
                guard let self else { return }
                guard let key else {
                    FileHandle.standardError.write(Data("alkugram: TDLib refused the database's key\n".utf8))
                    self.explain("AlkuGram.Key.Missing")
                    return
                }
                Task { @MainActor in await keys.opened(currentFolder, with: key) }
            }
            let changed = app.account.onAuthState
            app.account.onAuthState = { [weak self] state in
                changed?(state)
                if state == .ready { MainActor.assumeIsolated { self?.finishInterrupted() } }
            }
            app.account.start()
        }
    }

    /// Finishes an encryption that was interrupted: the user had asked for it.
    func finishInterrupted() {
        guard let keys, !app.account.isEncrypted, keys.status(currentFolder) == .unfinished, shot == nil else { return }
        run(restarts: false)
    }

    static func reason(_ error: Error) -> String {
        switch error as? DatabaseKeys.Failure {
        case .keyring(.locked): return "AlkuGram.Key.KeyringLocked"
        case .keyring(.absent), .keyring(.failed): return "AlkuGram.Key.KeyringAbsent"
        case .damaged: return "AlkuGram.Key.Damaged"
        case .noSpace, .cannotWrite: return "AlkuGram.Key.CannotWrite"
        default: return "AlkuGram.Key.Missing"
        }
    }

    /// The window's only content while the key cannot be had.
    private func explain(_ reason: String) {
        FileHandle.standardError.write(Data("alkugram: \(strings(reason))\n".utf8))
        let others = otherAccounts()
        let recovery = PasscodeLockScreen.Recovery(reason: reason, canRetry: true, actions: (others.isEmpty ? [] : ["switch"]) + ["reset", "quit"])
        windowLock?.explain(recovery, retry: { [weak self] in
            // TDLib has refused the key it was given: from the beginning.
            if self?.started == true { relaunch(into: currentFolder, testDC: testDC) } else { self?.obtain() }
        }) { [weak self] action, screen in
            switch action {
            case "switch": if let next = otherAccounts().first { relaunch(into: next.url) }
            case "reset": self?.confirmErase(screen)
            default: fflush(stdout); _exit(0)
            }
        }
    }

    // MARK: Giving up a key

    private func confirmErase(_ screen: PasscodeLockScreen) {
        screen.modals.openAlert(title: strings("AlkuGram.Key.ResetTitle"), text: strings("AlkuGram.Key.ResetText"),
                                buttons: [.init("ok", strings("AlkuGram.Key.ResetOK"), .red), .init("cancel", strings("Modal.Cancel"))]) { [weak self] id, _ in
            if id == "ok" { self?.erase(currentFolder) { finishLogOut() } }
        }
    }

    /// Whether a forgotten passcode takes the only way to some account's data with it.
    var passcodeIsTheOnlyWay: Bool {
        guard let keys else { return false }
        return ([currentFolder] + otherAccounts().map(\.url)).contains { keys.needsPasscode($0) }
    }

    /// Removes an account from this computer only: its data cannot be opened, so Telegram is not told. After a warning.
    func erase(_ folder: URL, done: @escaping () -> Void) {
        forget(folder) {
            accountsDirectory.remove(folder)
            done()
        }
    }

    /// Takes the key of a folder that is about to be deleted out of the keyring; a keyring that does not answer is left.
    func forget(_ folder: URL, done: @escaping () -> Void) {
        guard let keys else { done(); return }
        var finished = false
        func finish() { if !finished { finished = true; done() } }
        Task { @MainActor in await keys.discard(folder); finish() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { finish() }
    }

    // MARK: The switch

    private func encrypt() {
        guard !working, state == "off" || state == "unfinished" else { return }
        app.modals.openAlert(title: strings("AlkuGram.Encryption.Confirm"), text: strings("AlkuGram.Encryption.ConfirmText"),
                             buttons: [.init("ok", strings("AlkuGram.Encryption.ConfirmOK")), .init("cancel", strings("Modal.Cancel"))]) { [weak self] id, _ in
            if id == "ok" { self?.run(restarts: true) }
        }
    }

    private func run(restarts: Bool) {
        guard !working else { return }
        working = true
        app.settings.passcodeChanged()
        guard let keys else {
            app.after(1.5) { [self] in working = false; demoState = "keyring"; app.settings.passcodeChanged() }
            return
        }
        Task { @MainActor in
            defer { working = false; app.settings.passcodeChanged() }
            do { try await keys.migrate(app.account) } catch {
                FileHandle.standardError.write(Data("alkugram: encryption: \(error)\n".utf8))
                let noSpace = (error as? DatabaseKeys.Failure) == .noSpace
                app.modals.openAlert(title: strings("AlkuGram.Encryption.Failed"), text: strings(noSpace ? "AlkuGram.Encryption.NoSpace" : "AlkuGram.Encryption.FailedText"),
                                     buttons: [.init("ok", strings("Modal.OK"))]) { _, _ in }
                return
            }
            print("alkugram: the database is encrypted")
            // TDLib takes part in secret chats only when it starts with a key.
            if restarts { relaunch(into: currentFolder, testDC: testDC) }
        }
    }

    // MARK: Starting again unlocked

    private static let pipeVariable = "ALKUGRAM_KEY_PIPE"

    /// The program that replaces this one (execv) needs the passcode's half of the keys: through a pipe it inherits, never the
    /// command line or the environment.
    func passOn() {
        guard let key = keys?.handover else { return }
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { return }
        let sent = [UInt8](key).withUnsafeBytes { write(ends[1], $0.baseAddress, $0.count) }
        close(ends[1])
        if sent == key.count { setenv(Self.pipeVariable, String(ends[0]), 1) } else { close(ends[0]) }
    }

    /// What `passOn` left. Read in any case, so that it does not stay open; used only when the one-time pass was right.
    static func takePipe() -> Data? {
        guard let end = ProcessInfo.processInfo.environment[pipeVariable].flatMap(Int32.init), end > 2 else { return nil }
        unsetenv(pipeVariable)
        var info = stat()
        guard fstat(end, &info) == 0, info.st_mode & S_IFMT == S_IFIFO else { return nil }
        defer { close(end) }
        var bytes = [UInt8](repeating: 0, count: 32)
        return read(end, &bytes, 32) == 32 ? Data(bytes) : nil
    }
}

// The window's own functions are not marked @MainActor, but run on the main thread.
extension EncryptionHost {
    nonisolated func open() { MainActor.assumeIsolated { openAccount() } }
    nonisolated func eraseAccount(_ folder: URL, done: @escaping () -> Void) { MainActor.assumeIsolated { erase(folder, done: done) } }
    nonisolated func forgetKey(_ folder: URL, done: @escaping () -> Void) { MainActor.assumeIsolated { forget(folder, done: done) } }
    nonisolated func handOver() { MainActor.assumeIsolated { passOn() } }
    nonisolated func needsPasscode(_ folder: URL) -> Bool { MainActor.assumeIsolated { keys?.needsPasscode(folder) == true } }
    nonisolated var forgettingLosesData: Bool { MainActor.assumeIsolated { passcodeIsTheOnlyWay } }
}

/// Set by `installPasscode`, before the window decides whether it is locked.
var encryption: EncryptionHost?

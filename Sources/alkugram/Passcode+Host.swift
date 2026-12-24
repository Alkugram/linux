import AlkuCore
import AlkuDesktop
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import LoomUILinux

/// The passcode's hold on the window; nil until the features are installed.
var windowLock: WindowLock?

/// Shows a view as the window's content (the chats or the sign-in), or keeps it for later while the window is locked.
func showContent(_ view: LoomCoreView) {
    if let windowLock, windowLock.isLocked { windowLock.behind = view; return }
    view.frame = CGRect(origin: .zero, size: window.contentSize)
    window.contentView = view
}

/// Locks the window with the local passcode: at the start, after some time without input, with Ctrl+L, from the Settings
/// tab's menu and when the desktop's screen locks. Locked, PasscodeLockScreen is the window's only content: the chats and
/// their dialogs are out of the window, keys and clicks reach the lock screen only, and notifications name nobody.
final class WindowLock {
    let store: PasscodeStore
    private let app: AppContext
    private(set) var screen: PasscodeLockScreen?
    /// What the window shows once it is unlocked.
    var behind: LoomCoreView?
    /// Seconds since the computer started, sleep included, at the last input.
    private var lastInput = WindowLock.clock()
    /// Hears when the lock screen comes and goes: windows of their own (mini apps) hide.
    var onChange: ((Bool) -> Void)?
    /// What waits for the unlock (a clicked notification's chat).
    private var later: (() -> Void)?
    /// Opens the account, which waits for the passcode.
    var afterUnlock: (() -> Void)?

    init(store: PasscodeStore, app: AppContext) {
        self.store = store
        self.app = app
    }

    var isLocked: Bool { screen != nil }

    static func clock() -> Double {
        var time = timespec()
        clock_gettime(CLOCK_BOOTTIME, &time)
        return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
    }

    func lock() {
        guard !isLocked, store.isSet else { return }
        cover().focus()
        LoomTransaction.flush()
        print("alkugram: locked")
    }

    /// Says why the account's data cannot be opened, in place of everything else; after the unlock when a passcode is asked for.
    func explain(_ recovery: PasscodeLockScreen.Recovery, retry: @escaping () -> Void, action: @escaping (String, PasscodeLockScreen) -> Void) {
        if isLocked { afterUnlock = { [weak self] in self?.explain(recovery, retry: retry, action: action) }; return }
        let screen = cover()
        screen.recovery = recovery
        screen.onRetry = { [weak self] in self?.unlock(); retry() }
        screen.onAction = { [weak screen] in if let screen { action($0, screen) } }
        LoomTransaction.flush()
    }

    /// Puts a new lock screen in the place of the window's content.
    private func cover() -> PasscodeLockScreen {
        nativeMenus.close()
        viewerMenus.close()
        app.menu.close()
        app.modals.closeAll()
        app.settings.forgetPasswords()
        viewer.close()
        stories.close()
        app.silence()
        let screen: PasscodeLockScreen
        do { screen = try PasscodeLockScreen(store: store, strings: app.strings) { [app] in try app.makeView($0, libraries: $1) } } catch {
            fail("the lock screen could not be loaded: \(error)")
        }
        screen.onUnlock = { [weak self] in self?.unlock() }
        screen.onLogOut = { logOutEverywhere() }
        screen.logOutText = { [app] in app.strings(encryption?.forgettingLosesData == true ? "AlkuGram.Key.ForgottenText" : "AlkuGram.Passcode.LogOut") }
        behind = window.contentView
        self.screen = screen
        onChange?(true)
        screen.frame = CGRect(origin: .zero, size: window.contentSize)
        window.contentView = screen
        return screen
    }

    private func unlock() {
        guard isLocked else { return }
        screen = nil
        onChange?(false)
        lastInput = Self.clock()
        if let behind { showContent(behind) }
        behind = nil
        let action = later
        later = nil
        let open = afterUnlock
        afterUnlock = nil
        open?()
        action?()
        reading.setNeedsUpdate()
        print("alkugram: unlocked")
    }

    /// Runs it now, or after the unlock (the latest one only).
    func whenUnlocked(_ action: @escaping () -> Void) {
        if isLocked { later = action } else { action() }
    }

    /// Whether the time without input is over. An event that comes later (the computer slept) finds the window locked.
    func checkIdle() {
        hiddenSpace?.checkIdle()
        guard !isLocked, let timeout = store.timeout, Self.clock() - lastInput >= Double(timeout) else { return }
        lock()
    }

    /// Sees each event first; true: it locked the window and goes no further.
    func takes(_ event: LoomInputEvent) -> Bool {
        guard !isLocked else { return false }
        // The passcode's file is read only after a while without input.
        if Self.clock() - lastInput > 30 { checkIdle() }
        lastInput = Self.clock()
        hiddenSpace?.lastInput = lastInput
        if isLocked { return true }
        let mods = event.type == .keyDown ? event.modifierFlags.intersection([.control, .command, .option, .shift]) : []
        guard mods == .control || mods == .command, event.keyCode == 37 || event.charactersIgnoringModifiers?.lowercased() == "l" else { return false }
        // The first press leaves the hidden chats, the next one locks.
        if hiddenSpace?.leave() == true { return true }
        guard store.isSet else { return false }
        lock()
        return true
    }

    /// The app starts again on another account: it opens unlocked if this one is.
    func passOn() {
        guard !isLocked, let pass = store.makePass() else { return }
        setenv(PasscodeStore.passVariable, pass, 1)
        encryption?.handOver()
    }
}

/// Log Out on the lock screen: every account, one after the other, this one last (then the passcode goes: finishLogOut). An
/// account whose data only the forgotten passcode opens is removed from this computer; Telegram cannot be told.
private func logOutEverywhere() {
    guard !demo else { print("alkugram: log out of every account (demo: nothing sent)"); return }
    func next() {
        if let other = otherAccounts().first { logOutOtherAccount(other, erases: true); return }
        loggingOut = true
        if encryption?.needsPasscode(currentFolder) == true { encryption?.eraseAccount(currentFolder) { finishLogOut() }; return }
        if AccountsDirectory.info(at: currentFolder) == nil { finishLogOut() } else { account.logOut() }
    }
    let changed = onAccountsChanged
    onAccountsChanged = { changed?(); next() }
    next()
}

/// The local passcode (Settings ▸ Privacy ▸ Passcode). Command line: `--passcode-timeout <seconds>` shortens the auto-lock.
@MainActor func installPasscode(_ app: AppContext) {
    // Demo mode has a passcode of its own, in its own folder.
    let folder = demo ? URL(fileURLWithPath: directory) : accountsDirectory.root
    let store = PasscodeStore(url: folder.appendingPathComponent("passcode.json"))
    let lock = WindowLock(store: store, app: app)
    windowLock = lock
    app.settings.passcode = store
    store.onChange = { app.settings.passcodeChanged() }
    let encrypted = EncryptionHost(app, passcode: store)
    encryption = encrypted
    let handover = EncryptionHost.takePipe()
    if let seconds = app.option("--passcode-timeout").flatMap(Int.init), demo { store.timeout = seconds }

    let pass = ProcessInfo.processInfo.environment[PasscodeStore.passVariable]
    unsetenv(PasscodeStore.passVariable)
    let signedIn = demo || AccountsDirectory.info(at: currentFolder) != nil || !otherAccounts().isEmpty
    if signedIn, store.isSet {
        if pass != nil, store.takePass(pass) { if let handover { encrypted.keys?.take(handover: handover) } } else { lock.lock() }
    }

    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + 2, repeating: 2)
    timer.setEventHandler { lock.checkIdle() }
    timer.resume()
    idleTimer = timer

    if let notifier = desktopNotifier {
        notifier.policy.isLocked = { lock.isLocked }
        let open = notifier.onOpen
        notifier.onOpen = { id in
            if lock.isLocked { window.show() }
            lock.whenUnlocked { open?(id) }
        }
    }
    // The desktop's own lock screen (GNOME, KDE and others tell it over D-Bus).
    if case let .success(bus) = DBusConnection.session() {
        for name in ["org.freedesktop.ScreenSaver", "org.gnome.ScreenSaver", "org.cinnamon.ScreenSaver", "org.mate.ScreenSaver"] {
            bus.subscribe(sender: nil, path: nil, interface: name, signal: "ActiveChanged") { _, args in if args[0] == .bool(true) { hiddenSpace?.leave(); lock.lock() } }
        }
        screenBus = bus
    }
}
private var idleTimer: DispatchSourceTimer?
private var screenBus: DBusConnection?

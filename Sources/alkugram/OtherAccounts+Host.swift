import AlkuCore
import AlkuDesktop
import AlkuLoom
import Foundation

/// The accounts that are not open, listening for notifications (Settings ▸ Notifications ▸ Show Notifications From), or
/// connected for a moment while AlkuGram's servers have to hear of them (AlkuGramAccounts).
var otherListeners: OtherAccounts?
nonisolated(unsafe) var alkuGramOthersDue: ((_ force: Bool) -> Void)?

///   --demo-accounts <n>  (with --demo) how many accounts Settings ▸ Notifications believes are signed in
func installOtherAccounts(_ app: AppContext) {
    let demoCount = demo ? app.option("--demo-accounts").flatMap(Int.init) : nil
    app.settings.accountCount = { demoCount ?? otherAccounts().count + 1 }
    // Shots and demo mode open nobody's account but the one they were given.
    guard !demo, shot == nil, let notifier = desktopNotifier, let badge = launcherBadge else { return }
    let setting = { (key: String) in LocalSettings.shared.bool(key) }

    func make(_ folder: AccountFolder) -> OtherAccounts.Listener? {
        guard let info = folder.info else { return nil }
        let other = Account(config: AccountConfig(directory: folder.url, testDC: info.testDC, credentials: info.testDC ? .tdlibSampleForTestDC : (ApiCredentials.user() ?? credentials),
                                                  deviceName: LocalSettings.shared.string(AccountConfig.deviceNameKey)))
        followWebProxies(other)
        let policy = NotificationPolicy(store: other.store, setting: setting, localize: { strings($0, fallback: $1) })
        policy.isActive = { window.isKeyWindow }
        policy.isLocked = { windowLock?.isLocked == true }
        policy.localTone = { LocalSettings.shared.string($0) }
        policy.topics = other.topics
        policy.accountName = { info.title }
        let faces = Avatars(account: other, palette: currentPalette, scale: scale)
        let pictures = folder.url.appendingPathComponent("alkugram/notification-avatars")
        policy.avatarPath = { [weak other] id in other?.store.chats[id].flatMap { faces.pngFile(for: $0, in: pictures) } }
        let own = DesktopNotifier(bus: notifier.bus, policy: policy)
        own.onActivationToken = notifier.onActivationToken
        own.onShow = notifier.onShow
        own.onOpen = { chat in
            window.show()
            let open = { relaunch(into: folder.url, open: chat) }
            if let windowLock, windowLock.isLocked { windowLock.whenUnlocked(open) } else { open() }
        }
        return .init(folder: folder, account: other, notifier: own, badge: LauncherBadge(bus: nil, store: other.store, setting: setting))
    }

    let listeners = OtherAccounts(make: make) { folder in
        guard let keys = encryption?.keys else { return [Data()] }
        return try await keys.candidates(folder, prompt: false)
    }
    otherListeners = listeners
    if let proxies = proxyHost?.proxy {
        listeners.proxy = { [weak proxies] in proxies?.active?.td }
        var used = proxies.active?.id
        let changed = proxies.onChange
        proxies.onChange = { [weak proxies, weak listeners] in
            changed?()
            guard let id = proxies?.active?.id, id != used else { return }
            used = id
            listeners?.proxyChanged()
        }
    }
    badge.others = { [weak listeners] in listeners?.unread ?? 0 }
    listeners.onChange = { badge.schedule() }
    notifier.policy.accountName = { [weak listeners] in
        guard let listeners, !listeners.listeners.isEmpty else { return nil }
        return AccountsDirectory.info(at: currentFolder)?.title
    }

    let notifies = { setting("notifications.enabled") && setting("notifications.allAccounts") }
    listeners.notifies = notifies
    // Once this account is open, and again when the accounts or the setting change.
    func update() {
        guard account.authState == .ready else { return }
        let all = otherAccounts()
        listeners.listen(to: notifies() ? all : MainActor.assumeIsolated { all.filter { alkuGramCloud?.others.isDue($0) == true } })
    }
    func register(_ listener: OtherAccounts.Listener, force: Bool = false) {
        guard let others = MainActor.assumeIsolated({ alkuGramCloud?.others }) else { return }
        Task { @MainActor in
            await others.update(listener.folder, listener.account, force: force)
            update()
        }
    }
    listeners.onReady = { register($0) }
    listeners.onClosed = { name in MainActor.assumeIsolated { alkuGramCloud?.others.forget(name) } }
    // As the open account: when a switch is moved, and when AlkuGram comes to the front.
    alkuGramOthersDue = { force in
        for listener in listeners.listeners.values where listener.account.authState == .ready { register(listener, force: force) }
        update()
    }
    let state = account.onAuthState
    account.onAuthState = { state?($0); if $0 == .ready { app.after(3) { update() } } }
    let accounts = onAccountsChanged
    onAccountsChanged = { accounts?(); update() }
    let changed = LocalSettings.shared.onChange
    LocalSettings.shared.onChange = { key in
        changed?(key)
        if key == "notifications.allAccounts" || key == "notifications.enabled" { update() }
    }
}

import AlkuCore
import Foundation
import TDClient

/// The signed-in accounts that are not open, for "Show notifications from all accounts" (the Mac keeps every account
/// running): each has its own TDLib client that only listens. `Account.setRunMode` is never called for them, so the client
/// refuses everything other people could notice (`TDClient.telling`): no read marks, no typing, not online.
///
/// TDLib locks its database: before another process or client opens a folder, `stop` it here and wait for `done`.
public final class OtherAccounts {
    public final class Listener {
        public let folder: AccountFolder
        public let account: Account
        public let notifier: DesktopNotifier?
        /// Its share of the launcher's badge.
        public let badge: LauncherBadge
        fileprivate var isReady = false

        public init(folder: AccountFolder, account: Account, notifier: DesktopNotifier?, badge: LauncherBadge) {
            self.folder = folder
            self.account = account
            self.notifier = notifier
            self.badge = badge
        }
        /// What notifications say after the chat's title: the user name, else the name.
        public var title: String { folder.info?.title ?? folder.name }
    }

    public private(set) var listeners: [String: Listener] = [:]
    private var starting: Set<String> = []
    /// Folders that cannot be listened to in this run: signed out, locked by another window, or a key that is not at hand.
    private var given: Set<String> = []
    private var waiting: [String: [() -> Void]] = [:]
    private var wanted: Set<String> = []

    /// Makes an account's client with its notifier and badge.
    private let make: (AccountFolder) -> Listener?
    /// The keys of its database, without asking the user for anything.
    private let keys: (URL) async throws -> [Data]
    /// The badges' sum or the number of listeners changed.
    public var onChange: (() -> Void)?
    /// An account is connected.
    public var onReady: ((Listener) -> Void)?
    /// Its client is closed.
    public var onClosed: ((_ name: String) -> Void)?
    /// False while accounts are connected for something else: they notify of nothing and count for nothing.
    public var notifies: () -> Bool = { true }

    public init(make: @escaping (AccountFolder) -> Listener?, keys: @escaping (URL) async throws -> [Data]) {
        self.make = make
        self.keys = keys
    }

    /// Listens to these accounts and to no others.
    public func listen(to folders: [AccountFolder]) {
        wanted = Set(folders.map(\.name))
        for name in listeners.keys where !wanted.contains(name) { stop(name) }
        for folder in folders where listeners[folder.name] == nil && !given.contains(folder.name) && !starting.contains(folder.name) { start(folder) }
    }

    /// Unread messages or chats of all of them.
    public var unread: Int { !notifies() ? 0 : listeners.values.filter(\.isReady).reduce(0) { $0 + $1.badge.count() } }

    private func start(_ folder: AccountFolder) {
        starting.insert(folder.name)
        Task { @MainActor in
            let found = try? await keys(folder.url)
            starting.remove(folder.name)
            guard let found, wanted.contains(folder.name), !given.contains(folder.name), let listener = make(folder) else {
                if found == nil { given.insert(folder.name) }
                return
            }
            listeners[folder.name] = listener
            follow(listener)
            listener.account.databaseKeys = found
            listener.account.start()
        }
    }

    private func follow(_ listener: Listener) {
        let name = listener.folder.name
        let raw = listener.account.onRawUpdate
        listener.account.onRawUpdate = { [weak self, weak listener] update in
            raw?(update)
            if self?.notifies() == true { listener?.notifier?.handle(update) }
            listener?.badge.handle(update)
        }
        listener.badge.onSend = { [weak self] _ in self?.onChange?() }
        // Another AlkuGram has it open, or the key is wrong.
        listener.account.onDatabase = { [weak self, weak listener] key in
            guard key != nil else { self?.giveUp(name); return }
            if let self, let listener { self.useProxy(listener) }
        }
        listener.account.onError = { [weak self] _ in self?.giveUp(name) }
        listener.account.onAuthState = { [weak self, weak listener] state in
            guard let self, let listener else { return }
            switch state {
            case .ready:
                listener.isReady = true
                self.onReady?(listener)
                // TDLib counts unread chats only of a list that was loaded; a read.
                Task { @MainActor in await listener.account.loadMainChats(count: 20) }
            case .waitPhoneNumber, .waitCode, .waitPassword, .waitRegistration, .waitOtherDevice: self.giveUp(name)
            case .closed: self.closed(name)
            default: break
            }
        }
    }

    /// The open account's proxy (TDLib's object), nil without one. The Mac has one list for all accounts; TDLib one for each,
    /// and an account must not connect past the proxy the user turned on.
    public var proxy: () -> [String: Any]? = { nil }
    private func useProxy(_ listener: Listener) {
        if let proxy = proxy() { listener.account.client.send(TDObject("addProxy", ["proxy": proxy, "enable": true, "comment": ""])) }
    }
    /// The user turned on another proxy.
    public func proxyChanged() { for listener in listeners.values { useProxy(listener) } }

    private func giveUp(_ name: String) {
        given.insert(name)
        stop(name)
    }

    /// Lets go of an account; `done` once TDLib has closed its database (at once when it was not open here). `forGood`: another
    /// process or client takes it over.
    public func stop(_ name: String, forGood: Bool = false, done: (() -> Void)? = nil) {
        if forGood { given.insert(name) }
        guard let listener = listeners[name] else { done?(); return }
        let isFirst = waiting[name] == nil
        waiting[name, default: []] += done.map { [$0] } ?? []
        if isFirst { listener.account.close() }
    }

    /// Lets go of all of them, before the program is replaced.
    public func stopAll(done: @escaping () -> Void) {
        wanted = []
        let names = Array(listeners.keys)
        guard !names.isEmpty else { done(); return }
        var left = names.count
        for name in names { stop(name, forGood: true) { left -= 1; if left == 0 { done() } } }
    }

    private func closed(_ name: String) {
        // The client is in the middle of telling this: it goes after.
        let listener = listeners.removeValue(forKey: name)
        DispatchQueue.main.async { withExtendedLifetime(listener) {} }
        onChange?()
        onClosed?(name)
        for done in waiting.removeValue(forKey: name) ?? [] { done() }
        // The setting was turned on again meanwhile.
        if let listener, wanted.contains(name), !given.contains(name) { start(listener.folder) }
    }
}

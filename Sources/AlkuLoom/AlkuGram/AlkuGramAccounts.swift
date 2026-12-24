import AlkuCore
import Foundation

/// The signed-in accounts that are not open: the Mac registers each of them for the Alk badge and publishes its key for hidden
/// messages (AlkuGramPresence.accountStarted), so this does too. The list of who uses AlkuGram is read by the open account only.
///
/// The Mac keeps every account connected. Here another account is connected for notifications, or, with those off, only while
/// something is due (`isDue`): a registration a day, a key every three days, or taking either out after its switch went off.
@MainActor public final class AlkuGramAccounts {
    private struct Entry { var account: Account, presence: AlkuGramPresence, hidden: HiddenMessages }
    private let service: AlkuGramService, settings: LocalSettings, keyring: Keyring?
    private let clientKey: () -> Result<AlkuGramClientKey, AlkuGramClientKey.Problem>
    private var entries: [String: Entry] = [:]
    private var tried: [String: Double] = [:]
    public private(set) var working: Set<String> = []
    var now: () -> Double = { Date().timeIntervalSince1970 }
    /// How long to wait for TDLib to say whose account it is.
    var patience = 15.0

    init(service: AlkuGramService, settings: LocalSettings, keyring: Keyring?, clientKey: @escaping () -> Result<AlkuGramClientKey, AlkuGramClientKey.Problem>) {
        self.service = service
        self.settings = settings
        self.keyring = keyring
        self.clientKey = clientKey
    }

    private static func file(_ folder: URL) -> URL { folder.appendingPathComponent("alkugram/presence.json") }

    /// Whether the account in this folder has anything to ask of the servers now. Reads files and settings only.
    public func isDue(_ folder: AccountFolder) -> Bool {
        guard service.isOpen, let info = folder.info, !info.testDC else { return false }
        if working.contains(folder.name) { return true }
        if let last = tried[folder.name], now() - last < AlkuGramPresence.retry { return false }
        if case .success = clientKey(), AlkuGramPresence.isDue(Self.file(folder.url), settings, now: now()) { return true }
        return keyring != nil && HiddenMessages.isDue(info.userId, settings, now: now())
    }

    /// Does what is due for an account that is connected. `force`: a switch was moved, so a failure of just now does not count.
    public func update(_ folder: AccountFolder, _ account: Account, force: Bool = false) async {
        if force { tried[folder.name] = nil }
        guard isDue(folder), working.insert(folder.name).inserted else { return }
        defer { working.remove(folder.name) }
        let end = Date().addingTimeInterval(patience)
        while account.store.myId == nil, Date() < end { try? await Task.sleep(nanoseconds: 50_000_000) }
        // Never under another account's name: the folder says who it was.
        guard account.store.myId == folder.info?.userId else { tried[folder.name] = now(); return }
        var entry: Entry
        if let made = entries[folder.name], made.account === account { entry = made } else {
            let proof = AlkuGramProof(account, service)
            entry = Entry(account: account,
                          presence: AlkuGramPresence(service: service, settings: settings, file: Self.file(folder.url), readsList: false, clientKey: clientKey) { await proof.initData() },
                          hidden: HiddenMessages(account, service: service, settings: settings, keyring: keyring) { await proof.initData() })
            entry.presence.now = now
            entry.hidden.now = now
            entries[folder.name] = entry
        }
        await entry.presence.update(force: true)
        if keyring != nil { await entry.hidden.update(force: true) }
        // Still due: it failed, so not again before a while.
        tried[folder.name] = now()
    }

    /// Its client is gone.
    public func forget(_ name: String) { entries[name] = nil }
}

import Foundation
import PlatformServices

/// The same keys and defaults as AlkuGram for macOS.
public struct AlkuGramSettings: Equatable {
    public var spyMode = false
    public var ghostMode = false
    public var alwaysOnline = false
    public var unreadCountOnAvatars = true
    public var showSecondsInTime = true
    public var showDeletedMark = true
    public var showProfileIdRow = true
    public var dimDeletedMessages = true
    public var showEditedMark = true
    public var showEditHistory = true
    public var smartEditHistory = false
    public var hideGroupAvatars = false
    public var hideStories = false
    public var buttonContextMenu = true
    public var hideAds = true
    public var hideWallet = true
    public var tripleTapEnabled = true
    public var tripleTapReactions: [String] = ["b:👍", "b:❤", "b:🔥"]
    public var mentionInlineBotsLimit = 3
    public var trackBotMessages = false
    public var larpOfficialBadge = false
    public var larpBotBadgeFileId: Int64 = 0
    public var larpBotBadgeOrganization = ""
    public var larpPhoneMode = 0
    public var larpPhone = ""
    public var repeatSendCount = 5
    public var repeatSendIntervalMs = 1000
    public var repeatSendIntervalInMs = false
    public var hideExpiredSubscriptions = true
    public var giftMarketPrices = false
    public var showViewsGain = true
    public var showMessageIds = false
    public var ignoreCopyProtection = true
    public var deleteUnreadAfter = 0
    public var longTextMode = 0
    public var massBlockSkipContacts = true
    public var massBlockSkipAdmins = true
    public var massBlockSkipBots = true
    public var unreadButtonMode = 0
    public var showAlkuGramPresence = true
    public var explorer = 0
    /// The wallet card's design (`AlkuGramCardDesign.id`), empty for Telegram's own.
    public var cardDesign = ""
    public var showNumberOwnerWallet = false
    public var transferSpeed = 1
    public var disableBotWidgets = false
    public var hideAllChatsFolder = false
    public var askSpyStories = true
    public var chatAvatarStories = true
    public var voiceAsText = false
    public var hideNewsAds = true
    public var checkUpdates = true
    public var sendStats = true
    public var sendCrashes = true
    public var showAlkBadges = true
    public var mcpServer = false
    public var hiddenEnabled = true
    public var hiddenRevealOnHold = false
    public var hiddenMatchCovers = true
    public var chatLockInterval = -1

    public init() {}

    private typealias Field = (key: String, read: (inout AlkuGramSettings, Any) -> Void, write: (AlkuGramSettings) -> Any)

    private static func field<T>(_ name: String, _ path: WritableKeyPath<AlkuGramSettings, T>) -> Field {
        ("alkugram." + name, { settings, stored in if let value = stored as? T { settings[keyPath: path] = value } }, { $0[keyPath: path] })
    }

    /// Kept as an Int: UserDefaults outside macOS gives no Int64 back.
    private static func field(_ name: String, _ path: WritableKeyPath<AlkuGramSettings, Int64>) -> Field {
        ("alkugram." + name, { settings, stored in if let value = stored as? Int { settings[keyPath: path] = Int64(value) } }, { Int($0[keyPath: path]) })
    }

    private static let fields: [Field] = [
        field("spyMode", \.spyMode),
        field("ghostMode", \.ghostMode),
        field("alwaysOnline", \.alwaysOnline),
        field("unreadCountOnAvatars", \.unreadCountOnAvatars),
        field("showSecondsInTime", \.showSecondsInTime),
        field("showDeletedMark", \.showDeletedMark),
        field("showProfileIdRow", \.showProfileIdRow),
        field("dimDeletedMessages", \.dimDeletedMessages),
        field("showEditedMark", \.showEditedMark),
        field("showEditHistory", \.showEditHistory),
        field("smartEditHistory", \.smartEditHistory),
        field("hideGroupAvatars", \.hideGroupAvatars),
        field("hideStories", \.hideStories),
        field("buttonContextMenu", \.buttonContextMenu),
        field("hideAds", \.hideAds),
        field("hideWallet", \.hideWallet),
        field("tripleTapEnabled", \.tripleTapEnabled),
        field("tripleTapReactions", \.tripleTapReactions),
        field("mentionInlineBotsLimit", \.mentionInlineBotsLimit),
        field("trackBotMessages", \.trackBotMessages),
        field("larpOfficialBadge", \.larpOfficialBadge),
        field("larpBotBadgeFileId", \.larpBotBadgeFileId),
        field("larpBotBadgeOrganization", \.larpBotBadgeOrganization),
        field("larpPhoneMode", \.larpPhoneMode),
        field("larpPhone", \.larpPhone),
        field("repeatSendCount", \.repeatSendCount),
        field("repeatSendIntervalMs", \.repeatSendIntervalMs),
        field("repeatSendIntervalInMs", \.repeatSendIntervalInMs),
        field("hideExpiredSubscriptions", \.hideExpiredSubscriptions),
        field("giftMarketPrices", \.giftMarketPrices),
        field("showViewsGain", \.showViewsGain),
        field("showMessageIds", \.showMessageIds),
        field("ignoreCopyProtection", \.ignoreCopyProtection),
        field("deleteUnreadAfter", \.deleteUnreadAfter),
        field("longTextMode", \.longTextMode),
        field("massBlockSkipContacts", \.massBlockSkipContacts),
        field("massBlockSkipAdmins", \.massBlockSkipAdmins),
        field("massBlockSkipBots", \.massBlockSkipBots),
        field("unreadButtonMode", \.unreadButtonMode),
        field("showAlkuGramPresence", \.showAlkuGramPresence),
        field("explorer", \.explorer),
        field("cardDesign", \.cardDesign),
        field("showNumberOwnerWallet", \.showNumberOwnerWallet),
        field("transferSpeed", \.transferSpeed),
        field("disableBotWidgets", \.disableBotWidgets),
        field("hideAllChatsFolder", \.hideAllChatsFolder),
        field("askSpyStories", \.askSpyStories),
        field("chatAvatarStories", \.chatAvatarStories),
        field("voiceAsText", \.voiceAsText),
        field("hideNewsAds", \.hideNewsAds),
        field("checkUpdates", \.checkUpdates),
        field("sendStats", \.sendStats),
        field("sendCrashes", \.sendCrashes),
        field("showAlkBadges", \.showAlkBadges),
        field("mcpServer", \.mcpServer),
        field("hidden.enabled", \.hiddenEnabled),
        field("hidden.revealOnHold", \.hiddenRevealOnHold),
        field("hidden.matchCovers", \.hiddenMatchCovers),
        field("chatLockInterval", \.chatLockInterval),
    ]

    init(_ defaults: UserDefaults) {
        for field in Self.fields { if let stored = defaults.object(forKey: field.key) { field.read(&self, stored) } }
    }

    func write(to defaults: UserDefaults) {
        for field in Self.fields { defaults.set(field.write(self), forKey: field.key) }
    }
}

public final class AlkuGramSettingsStore {
    public static let shared = AlkuGramSettingsStore()

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var value: AlkuGramSettings
    private var observers: [UUID: (AlkuGramSettings) -> Void] = [:]

    public init(defaults: UserDefaults = .settings) {
        self.defaults = defaults
        value = AlkuGramSettings(defaults)
    }

    public var current: AlkuGramSettings {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    /// Calls `observer` now and after every change, on the thread that made it, until the returned closure is called.
    public func observe(_ observer: @escaping (AlkuGramSettings) -> Void) -> () -> Void {
        let id = UUID()
        lock.lock()
        observers[id] = observer
        let now = value
        lock.unlock()
        observer(now)
        return { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.observers[id] = nil
            self.lock.unlock()
        }
    }

    public func update(_ change: (inout AlkuGramSettings) -> Void) {
        lock.lock()
        let old = value
        change(&value)
        let new = value, told = old == new ? [] : Array(observers.values)
        lock.unlock()
        guard old != new else { return }
        new.write(to: defaults)
        told.forEach { $0(new) }
    }
}

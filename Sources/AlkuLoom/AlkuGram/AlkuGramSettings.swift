import Foundation

/// A text of AlkuGram's own in the app's language: Russian, or English for every other one (`alkuL` on the Mac).
public func alkuL(_ ru: String, _ en: String) -> String { Strings.shared.language == "ru" ? ru : en }

/// AlkuGram's switches with the Mac's names (`AlkuGramSettings`), kept in LocalSettings under "alkugram.<name>".
public enum AlkuGramSwitch: String, CaseIterable {
    case spyMode, ghostMode, alwaysOnline, unreadCountOnAvatars, showSecondsInTime, showDeletedMark, showProfileIdRow, dimDeletedMessages
    case showEditedMark, showEditHistory, smartEditHistory, hideGroupAvatars, hideStories, buttonContextMenu, hideAds, tripleTapEnabled
    case trackBotMessages, larpOfficialBadge, hideExpiredSubscriptions, showViewsGain, showMessageIds, ignoreCopyProtection
    case massBlockSkipContacts, massBlockSkipAdmins, massBlockSkipBots, hideAllChatsFolder, askSpyStories, voiceAsText, disableBotWidgets
    // AlkuGram's own servers (docs/alkugram-service.md). Only showAlkuGramPresence and the two of the hidden messages are the
    // Mac's; the Mac does the rest without a switch, so here these are on.
    case checkUpdates, showAlkuGramPresence, showAlkBadges, sendStats, sendCrashes
    case hiddenEnabled = "hidden.enabled", hiddenRevealOnHold = "hidden.revealOnHold", hiddenMatchCovers = "hidden.matchCovers"
    // Questions to third parties (MarketService, docs/market.md), both off by default.
    case giftMarketPrices, showNumberOwnerWallet
    /// The @wallet mini app is left out of Settings; on, as on the Mac.
    case hideWallet

    public var key: String { "alkugram." + rawValue }
    public var isOn: Bool { isOn(in: .shared) }
    public func isOn(in settings: LocalSettings) -> Bool { settings.bool(key) }
}

/// AlkuGram's choices, kept the same way.
public enum AlkuGramNumber: String, CaseIterable {
    case mentionInlineBotsLimit, repeatSendIntervalMs, deleteUnreadAfter, longTextMode, unreadButtonMode, larpPhoneMode, chatLockInterval
    case larpBotBadgeFileId, explorer

    public var key: String { "alkugram." + rawValue }
    public var value: Int { value(in: .shared) }
    public func value(in settings: LocalSettings) -> Int { settings.value(key).flatMap { ($0 as? NSNumber)?.intValue } ?? 0 }
}

extension LocalSettings {
    /// `AlkuGramSettingsStore`'s defaults on the Mac; what is not here is off, or 0.
    static let alkuGramDefaults: [String: Any] = [
        "alkugram.unreadCountOnAvatars": true, "alkugram.showSecondsInTime": true, "alkugram.showDeletedMark": true, "alkugram.showProfileIdRow": true,
        "alkugram.dimDeletedMessages": true, "alkugram.showEditedMark": true, "alkugram.showEditHistory": true, "alkugram.buttonContextMenu": true,
        "alkugram.hideAds": true, "alkugram.tripleTapEnabled": true, "alkugram.tripleTapReactions": ["b:👍", "b:❤", "b:🔥"],
        "alkugram.mentionInlineBotsLimit": 3, "alkugram.repeatSendIntervalMs": 1000, "alkugram.hideExpiredSubscriptions": true, "alkugram.showViewsGain": true,
        "alkugram.ignoreCopyProtection": true, "alkugram.massBlockSkipContacts": true, "alkugram.massBlockSkipAdmins": true, "alkugram.massBlockSkipBots": true,
        "alkugram.askSpyStories": true, "alkugram.chatLockInterval": -1, "alkugram.checkUpdates": true, "alkugram.showAlkuGramPresence": true, "alkugram.showAlkBadges": true,
        "alkugram.sendStats": true, "alkugram.sendCrashes": true,
        "alkugram.hideWallet": true, "alkugram.hidden.enabled": true, "alkugram.hidden.matchCovers": true,
    ]
}

import Foundation

/// The Settings tab's pages, opened in the right column as Telegram for macOS opens them: each is the Mac's own
/// document, keyed by the id settings.root.loom's rows pass to settingsRoot.open.
public enum SettingsPages {
    public struct Page {
        /// The row id in settings.root.loom.
        public let id: String
        /// The Mac document (`Mac/Loom`).
        public let document: String
        /// settingsRoot.destination's `screen` while the page is open (marks the row as selected; "ownProfile" marks
        /// My Profile).
        public let screen: String
        /// The bar's title where the document has none.
        public var title: String?
    }

    public static let all: [Page] = [
        Page(id: "info", document: "settings.editAccountInfo", screen: "settings.editAccountInfo"),
        Page(id: "headerEdit", document: "settings.editAccountInfo", screen: "settings.editAccountInfo"),
        Page(id: "setProfileColor", document: "settings.selectcolor", screen: "settings.selectcolor"),
        Page(id: "alkugram", document: "alkugram.settings", screen: "alkugram.settings"),
        Page(id: "general", document: "settings.general", screen: "settings.general"),
        Page(id: "calls", document: "calls.settings", screen: "settings.general"),
        Page(id: "notifications", document: "settings.notifications", screen: "settings.notifications"),
        Page(id: "privacy", document: "settings.privacy", screen: "settings.privacy"),
        Page(id: "data", document: "settings.data_storage", screen: "settings.data_storage"),
        Page(id: "sessions", document: "settings.sessions", screen: "settings.sessions"),
        Page(id: "appearance", document: "settings.appearance", screen: "settings.appearance"),
        Page(id: "language", document: "settings.language", screen: "settings.language"),
        Page(id: "stickers", document: "stickers.installed", screen: "stickers.installed"),
        Page(id: "filters", document: "settings.folders", screen: "settings.folders"),
        Page(id: "business", document: StarsLibrary.businessDocument, screen: "premium.boarding", title: "PremiumBoarding.Business.TelegramBusiness"),
        Page(id: "proxy", document: "proxy.list", screen: "proxy.list"),
    ]

    /// Pages driven as the Mac's screens are (SettingsDetailView: appear, removed, back, the bar's buttons). The others
    /// predate that; a page joins when its buttons do something.
    public static func isManaged(_ document: String) -> Bool {
        ["hiddenchats.phrase", "settings.lockdown", "settings.sessions", "settings.blocked", "settings.autoremove", "settings.passcode", "settings.passcode_settings",
         "settings.editAccountInfo", "settings.username", "settings.selectcolor", "settings.phone.intro",
         "settings.general", "calls.settings", "settings.appearance", "settings.litemode", "settings.shortcuts", "settings.auto_download", "alkugram.autosave", "settings.autonight", "settings.network_usage", "storage.usage", "storage.exceptions",
         "settings.data_storage", "settings.notifications", "settings.notificationcategory", "settings.notificationsound", "settings.reactionnotifications"].contains(document)
            || ["settings.privacy", "settings.twostep", "sessions.", "proxy.", "business."].contains { document.hasPrefix($0) }
    }

    public static func page(_ id: String) -> Page? { all.first { $0.id == id } }

    /// The libraries the pages compile against (the Mac catalog's declarations).
    public static let libraries = ["ui", "navigate", "appearance", "skins", "language", "notifications", "privacySecurity", "liteMode", "alkugram",
                                   "sessions", "dataStorage", "folders", "installedStickers", "editAccountInfo", "account",
                                   "generalSettings", "folderEditor", "archive", "proxy", "session", "webSessions", "selectivePrivacy",
                                   "privacyExceptions", "messagesPrivacy", "blockedPeers", "peers", "globalAutoremove", "twoStep", "passcode",
                                   "passcodeSettings", "motion", "lockdown",
                                   "featuredStickers", "archivedStickers", "customEmoji", "stickerPreview",
                                   "autoDownload", "networkUsage", "storageUsageScreen", "storageUsage", "alkuStorage", "alkuAutosave", "storageExceptions",
                                   "calls", "usernames", "selectColor", "changePhoneIntro", "autoNight"] + BusinessLibrary.libraryNames
}

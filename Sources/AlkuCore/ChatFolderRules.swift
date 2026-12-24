import Foundation
import TDClient

/// What a folder's rules need to know about a chat (TDLib's `chatFolder` matches chats by these).
public struct ChatFolderFacts: Equatable {
    public enum Kind: Equatable { case contact, nonContact, bot, group, channel }
    public var kind: Kind
    public var muted = false
    public var unread = false
    public var archived = false

    public init(kind: Kind, muted: Bool = false, unread: Bool = false, archived: Bool = false) {
        self.kind = kind
        self.muted = muted
        self.unread = unread
        self.archived = archived
    }
}

/// A chat folder's definition as TDLib's `chatFolder` holds it (getChatFolder / editChatFolder / createChatFolder):
/// its name and icon, the chats pinned, included and excluded, the chat types it includes and what it leaves out.
/// The folder menu's "Add to folder" toggling follows Telegram for macOS (`searchPeerFolderUpdate`).
public struct ChatFolderRules: Equatable {
    public var title: String
    /// The name's custom emoji entities as TDLib gives them (kept as they are).
    public var titleEntities: [[String: Any]] = []
    public var animateEmoji = true
    /// `chatFolderIcon.name` ("" lets TDLib choose one).
    public var icon: String
    /// -1: no colour tag.
    public var colorId = -1
    public var isShareable = false
    public var pinned: [Int64] = []
    public var included: [Int64] = []
    public var excluded: [Int64] = []
    public var excludeMuted = false
    public var excludeRead = false
    public var excludeArchived = false
    public var includeContacts = false
    public var includeNonContacts = false
    public var includeBots = false
    public var includeGroups = false
    public var includeChannels = false

    public init(title: String, icon: String = "") {
        self.title = title
        self.icon = icon
    }

    public static func == (a: ChatFolderRules, b: ChatFolderRules) -> Bool {
        a.title == b.title && a.icon == b.icon && a.colorId == b.colorId && a.isShareable == b.isShareable && a.pinned == b.pinned
            && a.included == b.included && a.excluded == b.excluded && a.excludeMuted == b.excludeMuted && a.excludeRead == b.excludeRead
            && a.excludeArchived == b.excludeArchived && a.categories == b.categories && a.animateEmoji == b.animateEmoji
            && NSArray(array: a.titleEntities).isEqual(to: b.titleEntities)
    }

    /// The included chat types, in the Mac's bit order (contacts 1, nonContacts 2, groups 4, channels 8, bots 16).
    public var categories: Int {
        get {
            (includeContacts ? 1 : 0) | (includeNonContacts ? 2 : 0) | (includeGroups ? 4 : 0) | (includeChannels ? 8 : 0) | (includeBots ? 16 : 0)
        }
        set {
            includeContacts = newValue & 1 != 0
            includeNonContacts = newValue & 2 != 0
            includeGroups = newValue & 4 != 0
            includeChannels = newValue & 8 != 0
            includeBots = newValue & 16 != 0
        }
    }

    public init(_ folder: TDObject) {
        let name = folder.object("name")
        let text = name?.object("text")
        title = text?.string("text") ?? folder.string("title") ?? ""
        titleEntities = text?["entities"] as? [[String: Any]] ?? []
        animateEmoji = name.map { $0["animate_custom_emoji"] as? Bool ?? true } ?? true
        icon = folder.object("icon")?.string("name") ?? folder.string("icon_name") ?? ""
        colorId = Int(folder.int("color_id") ?? -1)
        isShareable = folder.bool("is_shareable")
        func ids(_ key: String) -> [Int64] { (folder[key] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.int64Value ?? ($0 as? String).flatMap { Int64($0) } } }
        pinned = ids("pinned_chat_ids")
        included = ids("included_chat_ids")
        excluded = ids("excluded_chat_ids")
        excludeMuted = folder.bool("exclude_muted")
        excludeRead = folder.bool("exclude_read")
        excludeArchived = folder.bool("exclude_archived")
        includeContacts = folder.bool("include_contacts")
        includeNonContacts = folder.bool("include_non_contacts")
        includeBots = folder.bool("include_bots")
        includeGroups = folder.bool("include_groups")
        includeChannels = folder.bool("include_channels")
    }

    /// The `chatFolder` object for editChatFolder / createChatFolder.
    public var td: [String: Any] {
        [
            "@type": "chatFolder",
            "name": ["@type": "chatFolderName", "text": ["@type": "formattedText", "text": title, "entities": titleEntities],
                     "animate_custom_emoji": animateEmoji],
            "icon": ["@type": "chatFolderIcon", "name": icon],
            "color_id": colorId, "is_shareable": isShareable,
            "pinned_chat_ids": pinned, "included_chat_ids": included, "excluded_chat_ids": excluded,
            "exclude_muted": excludeMuted, "exclude_read": excludeRead, "exclude_archived": excludeArchived,
            "include_contacts": includeContacts, "include_non_contacts": includeNonContacts, "include_bots": includeBots,
            "include_groups": includeGroups, "include_channels": includeChannels,
        ]
    }

    /// The `chatFolderInfo` TDLib sends in updateChatFolders for this folder (demo mode makes its own).
    public func info(id: Int64) -> [String: Any] {
        ["@type": "chatFolderInfo", "id": id,
         "name": ["@type": "chatFolderName", "text": ["@type": "formattedText", "text": title, "entities": titleEntities], "animate_custom_emoji": animateEmoji],
         "icon": ["@type": "chatFolderIcon", "name": icon.isEmpty ? "Custom" : icon], "color_id": colorId,
         "is_shareable": isShareable, "has_my_invite_links": false]
    }

    /// Whether the folder shows the chat (TDLib's rule: pinned and included chats always, excluded never, then the
    /// exclusions and the chat types).
    public func contains(_ chatId: Int64, _ facts: ChatFolderFacts) -> Bool {
        if pinned.contains(chatId) || included.contains(chatId) { return true }
        if excluded.contains(chatId) { return false }
        if excludeArchived && facts.archived { return false }
        if excludeMuted && facts.muted { return false }
        if excludeRead && !facts.unread { return false }
        switch facts.kind {
        case .contact: return includeContacts
        case .nonContact: return includeNonContacts
        case .bot: return includeBots
        case .group: return includeGroups
        case .channel: return includeChannels
        }
    }

    /// The folder with no chats and no chat types would be refused by the server.
    public var isEmpty: Bool { categories == 0 && included.isEmpty && pinned.isEmpty }

    public enum ToggleResult: Equatable { case updated(ChatFolderRules), includeLimitReached, excludeLimitReached, wouldBeEmpty }

    /// "Add to folder ▸ <folder>" for a chat: takes it out when the folder shows it (and excludes it when the types
    /// would still bring it in), puts it in otherwise (`searchPeerFolderUpdate`).
    public func toggling(_ chatId: Int64, _ facts: ChatFolderFacts, limit: Int) -> ToggleResult {
        var rules = self
        if contains(chatId, facts) {
            rules.included.removeAll { $0 == chatId }
            rules.pinned.removeAll { $0 == chatId }
            if !rules.isShareable, rules.contains(chatId, facts) {
                guard rules.excluded.contains(chatId) || rules.excluded.count < limit else { return .excludeLimitReached }
                if !rules.excluded.contains(chatId) { rules.excluded.append(chatId) }
            }
        } else {
            rules.excluded.removeAll { $0 == chatId }
            if !rules.contains(chatId, facts) {
                guard rules.included.count + rules.pinned.count < limit else { return .includeLimitReached }
                rules.included.append(chatId)
            }
        }
        if rules.isEmpty { return .wouldBeEmpty }
        return .updated(rules)
    }

    /// "Remove from folder" in an open folder (ChatListRowItem): shared folders and folders without chat types lose
    /// it from their chats; the others exclude it.
    public func removing(_ chatId: Int64, limit: Int) -> ToggleResult {
        var rules = self
        if rules.isShareable || rules.categories == 0 {
            rules.included.removeAll { $0 == chatId }
            rules.pinned.removeAll { $0 == chatId }
        } else {
            guard rules.excluded.contains(chatId) || rules.excluded.count < limit else { return .excludeLimitReached }
            rules.included.removeAll { $0 == chatId }
            rules.pinned.removeAll { $0 == chatId }
            if !rules.excluded.contains(chatId) { rules.excluded.append(chatId) }
        }
        if rules.isEmpty { return .wouldBeEmpty }
        return .updated(rules)
    }
}

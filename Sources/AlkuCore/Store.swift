import Foundation
import TDClient

public struct ChatSummary {
    public var id: Int64
    public var title: String
    public var type: String
    public var userId: Int64?
    public var unreadCount: Int
    public var unreadMentionCount: Int
    public var lastMessage: TDObject?
    public var draft: TDObject?
    public var muted: Bool
    public var photo: TDObject?
    public var lastReadOutboxId: Int64
    public var lastReadInboxId: Int64
    public var raw: TDObject
    /// Messages with reactions the user has not seen yet.
    public var unreadReactionCount: Int { Int(raw.int("unread_reaction_count") ?? 0) }
}

public struct UserSummary {
    public var id: Int64
    public var firstName: String
    public var lastName: String
    public var username: String?
    public var isVerified: Bool
    public var isPremium: Bool
    public var type: String
    public var statusType: String
    public var raw: TDObject

    public var name: String { lastName.isEmpty ? firstName : firstName + " " + lastName }
}

/// A chat list TDLib keeps positions in: the main list, the archive, or a folder.
public enum ChatListKind: Hashable {
    case main
    case archive
    case folder(Int64)

    public init?(_ list: TDObject?) {
        switch list?.type {
        case "chatListMain": self = .main
        case "chatListArchive": self = .archive
        case "chatListFolder": self = .folder(list?.int("chat_folder_id") ?? 0)
        default: return nil
        }
    }

    public var td: [String: Any] {
        switch self {
        case .main: return ["@type": "chatListMain"]
        case .archive: return ["@type": "chatListArchive"]
        case let .folder(id): return ["@type": "chatListFolder", "chat_folder_id": id]
        }
    }
}

/// `updateUnreadChatCount` for one list: chats with unread messages, and how many of them are not muted.
public struct UnreadChats: Equatable {
    public var count: Int
    public var unmuted: Int

    public init(count: Int, unmuted: Int) {
        self.count = count
        self.unmuted = unmuted
    }
}

/// A chat folder from `updateChatFolders`: its id, title and icon name.
public struct ChatFolder: Equatable {
    public var id: Int64
    public var title: String
    public var icon: String
    /// The title's custom emoji (`textEntity`).
    public var entities: [TDObject] = []

    public static func == (a: ChatFolder, b: ChatFolder) -> Bool {
        a.id == b.id && a.title == b.title && a.icon == b.icon && a.emojiKey == b.emojiKey
    }
    /// Tells apart the same title with other custom emoji.
    public var emojiKey: String { entities.map { "\($0.int("offset") ?? 0):\($0.object("type")?.int("custom_emoji_id") ?? 0)" }.joined(separator: ",") }

    public init(id: Int64, title: String, icon: String, entities: [TDObject] = []) {
        self.entities = entities
        self.id = id
        self.title = title
        self.icon = icon
    }
}

/// What TDLib has told the client about chats and users, kept as TDLib's updates describe it. The chat list
/// order follows `ChatPosition.order` (larger first), pinned chats first, as TDLib documents.
public final class Store {
    public private(set) var chats: [Int64: ChatSummary] = [:]
    /// Hidden chats (TDVeil) are kept here instead, up to date, for the counts and for when their space opens.
    public private(set) var veiled: [Int64: ChatSummary] = [:]
    /// Which chats are hidden now; the client's own.
    public var veil = TDVeil() { didSet { sorted = [:] } }
    public private(set) var users: [Int64: UserSummary] = [:]
    /// Position of each chat in each list: (order, isPinned). Missing or order 0 means not in the list.
    private var positions: [ChatListKind: [Int64: (order: Int64, pinned: Bool)]] = [:]
    /// The user's chat folders, in their order, and whether "All chats" sits first (`main_chat_list_position` 0). None
    /// while a hidden space is open: it has one list.
    public var folders: [ChatFolder] { veil.space == nil ? allFolders : [] }
    public private(set) var allFolders: [ChatFolder] = []
    /// Unread chats per list as TDLib counts them (`updateUnreadChatCount`), and messages (`updateUnreadMessageCount`): hidden
    /// chats are in these numbers.
    private var countedChats: [ChatListKind: UnreadChats] = [:]
    private var countedMessages: [ChatListKind: UnreadChats] = [:]
    /// Unread chats per list, without the hidden ones.
    public var unreadChats: [ChatListKind: UnreadChats] { without(countedChats) { _ in 1 } }
    /// Unread messages per list, without those in hidden chats.
    public var unreadMessages: [ChatListKind: UnreadChats] { without(countedMessages) { $0.unreadCount } }

    private func without(_ counts: [ChatListKind: UnreadChats], _ share: (ChatSummary) -> Int) -> [ChatListKind: UnreadChats] {
        // Also those of the space that is open: nothing outside it tells of them.
        let hidden = (Array(veiled.values) + (veil.space ?? []).compactMap { veil.isHidden($0) ? chats[$0] : nil }).filter { $0.unreadCount > 0 || $0.raw.bool("is_marked_as_unread") }
        guard !hidden.isEmpty else { return counts }
        return Dictionary(uniqueKeysWithValues: counts.map { kind, count in
            let inside = hidden.filter { order($0.id, in: kind) != 0 }
            return (kind, UnreadChats(count: max(0, count.count - inside.reduce(0) { $0 + share($1) }),
                                      unmuted: max(0, count.unmuted - inside.filter { !$0.muted }.reduce(0) { $0 + share($1) })))
        })
    }

    /// The hidden chats changed, or a space was opened or closed: each chat goes where it belongs. Returns those
    /// that show again.
    @discardableResult
    func veilChanged() -> [ChatSummary] {
        var shown: [ChatSummary] = []
        let hidden = veil.hiddenNow
        for (id, chat) in chats where hidden.contains(id) { chats[id] = nil; veiled[id] = chat }
        for (id, chat) in veiled where !hidden.contains(id) { veiled[id] = nil; chats[id] = chat; shown.append(chat) }
        return shown
    }
    public private(set) var mainListPosition = 0
    /// Communities TDLib told about, by id: there is no request for one's name (`updateCommunity`).
    public private(set) var communities: [Int64: TDObject] = [:]
    public private(set) var myId: Int64?
    public private(set) var options: [String: Any] = [:]
    /// The username endings besides "bot" that a Premium account may give its bots.
    public private(set) var botSuffixes: [String] = []
    /// Telegram's emoji reactions in its order.
    public private(set) var activeReactions: [String] = []
    /// Emoji that go as dice when they are sent alone (updateDiceEmojis; the usual ones until TDLib tells).
    public internal(set) var diceEmojis = ["🎲", "🎯", "🏀", "⚽", "🎳", "🎰"]
    /// Each user's latest `UserStatus` object (online, offline with `was_online`, recently, …).
    public private(set) var statuses: [Int64: TDObject] = [:]
    /// Member counts of basic groups and supergroups, by their group id ("b<id>" / "s<id>").
    public private(set) var memberCounts: [String: Int] = [:]
    /// Online members of open groups (`updateChatOnlineMemberCount`, sent for chats opened with `openChat`).
    public var onlineCounts: [Int64: Int] = [:]
    /// Each chat's `videoChat` (`group_call_id` 0 when there is none), from the chat and `updateChatVideoChat`.
    public var videoChats: [Int64: TDObject] = [:]
    /// Each chat's `chatJoinRequestsInfo` (total_count, user_ids), from the chat and `updateChatPendingJoinRequests`;
    /// none when nobody is waiting.
    public var joinRequests: [Int64: TDObject] = [:]
    /// The supergroups and channels TDLib told about (`updateSupergroup`): the member status and the forum flag.
    public private(set) var supergroups: [Int64: TDObject] = [:]
    /// Basic groups (`updateBasicGroup`: the member status) and secret chats (`updateSecretChat`: the state).
    public private(set) var basicGroups: [Int64: TDObject] = [:]
    public private(set) var secretChats: [Int64: TDObject] = [:]

    /// The account's wallpaper for light and dark themes (`updateDefaultBackground`), by `for_dark_theme`. TDLib keeps
    /// it for this client only: what another Telegram app shows is not told.
    public private(set) var defaultBackgrounds: [Bool: ChatBackground] = [:]
    /// The wallpaper a chat is drawn with: its own, else the account's.
    public func background(_ chatId: Int64?, dark: Bool) -> ChatBackground? {
        ChatBackground(chat: chatId.flatMap { chats[$0]?.raw.object("background") }) ?? defaultBackgrounds[dark]
    }

    public init() {}

    /// A room (TDRooms) was left.
    func removeRoom(_ id: Int64) { if TDRooms.contains(id) { chats[id] = nil } }

    /// The notification settings of private chats, groups and channels, by scope type ("notificationSettingsScopePrivateChats", …).
    public private(set) var scopeNotifications: [String: TDObject] = [:]

    /// The scope a chat's default notification settings come from.
    public static func notificationScope(_ chat: TDObject) -> String {
        let type = chat.object("type")
        switch type?.type {
        case "chatTypeBasicGroup": return "notificationSettingsScopeGroupChats"
        case "chatTypeSupergroup": return type?.bool("is_channel") == true ? "notificationSettingsScopeChannelChats" : "notificationSettingsScopeGroupChats"
        default: return "notificationSettingsScopePrivateChats"
        }
    }

    /// Whether a TDLib chat is muted: by itself, or with its kind.
    func isMuted(_ chat: TDObject) -> Bool {
        guard let own = chat.object("notification_settings") else { return false }
        let settings = own.bool("use_default_mute_for") ? scopeNotifications[Self.notificationScope(chat)] : own
        return (settings?.int("mute_for") ?? 0) > 0
    }

    /// Chat ids of the main list in display order.
    public var mainList: [Int64] { list(.main) }

    /// Chat ids of a list in display order.
    public func list(_ kind: ChatListKind) -> [Int64] {
        if let space = veil.space {
            // An open space is one list of its chats, archived ones too, in the order of their last messages.
            guard kind != .archive else { return [] }
            func place(_ id: Int64) -> Int64 { max(order(id, in: .main), order(id, in: .archive)) }
            return space.filter { chats[$0] != nil && place($0) != 0 }.sorted { (place($0), $0) > (place($1), $1) }
        }
        return everydayList(kind)
    }

    /// The list as it is outside a hidden space, whether one is open or not.
    public func everydayList(_ kind: ChatListKind) -> [Int64] {
        // What is kept belongs to the main thread, like the rest of the store.
        guard Thread.isMainThread else { return everydayOrder(kind) }
        let version = veil.version
        if let kept = sorted[kind], kept.version == version { return kept.ids }
        let ids = everydayOrder(kind)
        sorted[kind] = (version, ids)
        return ids
    }
    /// The lists as last sorted, until a position in them or the hidden chats change: every row asks for them.
    private var sorted: [ChatListKind: (version: Int, ids: [Int64])] = [:]

    private func everydayOrder(_ kind: ChatListKind) -> [Int64] {
        (positions[kind] ?? [:]).filter { $0.value.order != 0 && !veil.isHidden($0.key) }
            .sorted { a, b in a.value.order != b.value.order ? a.value.order > b.value.order : a.key > b.key }
            .map(\.key)
    }

    public func isPinned(_ chatId: Int64, in kind: ChatListKind = .main) -> Bool { veil.space == nil && positions[kind]?[chatId]?.pinned ?? false }

    /// The same whatever is open.
    func isPinnedByTDLib(_ chatId: Int64, in kind: ChatListKind) -> Bool { positions[kind]?[chatId]?.pinned ?? false }

    /// The chat's `ChatPosition.order` in a list (0 when it is not there).
    public func order(_ chatId: Int64, in kind: ChatListKind) -> Int64 { positions[kind]?[chatId]?.order ?? 0 }

    /// The last update of the types that carry a whole state (`keptUpdates`): colours, themes, folders' tags.
    public private(set) var latest: [String: TDObject] = [:]
    static let keptUpdates: Set<String> = ["updateAccentColors", "updateProfileAccentColors", "updateEmojiChatThemes", "updateChatFolders",
                                           "updateReactionNotificationSettings", "updateDefaultBackground", "updateDefaultReactionType", "updateStoryStealthMode"]

    public func apply(_ update: TDObject) {
        if Self.keptUpdates.contains(update.type) { latest[update.type] = update }
        switch update.type {
        case "updateNewChat":
            guard let chat = update.object("chat") else { return }
            insert(chat)
            if let id = chat.int("id") { joinRequests[id] = chat.object("pending_join_requests") }
        case "updateChatTitle":
            edit(update) { $0.title = update.string("title") ?? $0.title }
        case "updateChatPhoto":
            edit(update) { $0.photo = update.object("photo") }
        case "updateChatLastMessage":
            edit(update) { $0.lastMessage = update.object("last_message") }
            applyPositions(update)
        case "updateChatPosition":
            if let position = update.object("position"), let chatId = update.int("chat_id") {
                applyPosition(chatId, position)
            }
        case "updateChatReadInbox":
            edit(update) {
                $0.unreadCount = Int(update.int("unread_count") ?? 0)
                $0.lastReadInboxId = update.int("last_read_inbox_message_id") ?? $0.lastReadInboxId
            }
        case "updateChatReadOutbox":
            edit(update) { $0.lastReadOutboxId = update.int("last_read_outbox_message_id") ?? $0.lastReadOutboxId }
        case "updateChatUnreadMentionCount":
            edit(update) { $0.unreadMentionCount = Int(update.int("unread_mention_count") ?? 0) }
        case "updateMessageMentionRead":
            edit(update) { $0.unreadMentionCount = Int(update.int("unread_mention_count") ?? 0) }
        case "updateChatUnreadReactionCount", "updateMessageUnreadReactions":
            edit(update) { $0.raw.fields["unread_reaction_count"] = update.int("unread_reaction_count") ?? 0 }
        case "updateChatUnreadPollVoteCount", "updateMessageContainsUnreadPollVotes":
            edit(update) { $0.raw.fields["unread_poll_vote_count"] = update.int("unread_poll_vote_count") ?? 0 }
        case "updateChatDraftMessage":
            edit(update) { $0.draft = update.object("draft_message") }
            applyPositions(update)
        case "updateChatReplyMarkup":
            edit(update) { $0.raw.fields["reply_markup_message"] = update.object("reply_markup_message")?.fields }
        case "updateChatNotificationSettings":
            edit(update) {
                $0.raw.fields["notification_settings"] = update["notification_settings"]
                $0.muted = isMuted($0.raw)
            }
        case "updateScopeNotificationSettings":
            guard let scope = update.object("scope")?.type, let settings = update.object("notification_settings") else { break }
            scopeNotifications[scope] = settings
            // The chats without a mute of their own follow it.
            for (id, chat) in chats where Self.notificationScope(chat.raw) == scope { chats[id]?.muted = isMuted(chat.raw) }
            for (id, chat) in veiled where Self.notificationScope(chat.raw) == scope { veiled[id]?.muted = isMuted(chat.raw) }
        case "updateDefaultBackground":
            defaultBackgrounds[update.bool("for_dark_theme")] = ChatBackground(update.object("background"))
        case "updateChatBackground":
            edit(update) { $0.raw.fields["background"] = update["background"] }
        case "updateChatTheme":
            edit(update) { $0.raw.fields["theme"] = update["theme"] }
        case "updateChatMessageAutoDeleteTime":
            edit(update) { $0.raw.fields["message_auto_delete_time"] = update["message_auto_delete_time"] }
        case "updateChatIsTranslatable":
            edit(update) { $0.raw.fields["is_translatable"] = update.bool("is_translatable") }
        case "updateChatTextCompositionParameters":
            edit(update) { $0.raw.fields["text_composition_parameters"] = update["text_composition_parameters"] }
        case "updateChatActionBar":
            edit(update) { $0.raw.fields["action_bar"] = update["action_bar"] }
        case "updateChatBusinessBotManageBar":
            edit(update) { $0.raw.fields["business_bot_manage_bar"] = update["business_bot_manage_bar"] }
        case "updateChatEmojiStatus":
            edit(update) { $0.raw.fields["emoji_status"] = update["emoji_status"] }
        case "updateChatViewAsTopics":
            edit(update) { $0.raw.fields["view_as_topics"] = update.bool("view_as_topics") }
        case "updateChatAvailableReactions":
            edit(update) { $0.raw.fields["available_reactions"] = update["available_reactions"] }
        case "updateChatPermissions":
            edit(update) { $0.raw.fields["permissions"] = update["permissions"] }
        case "updateChatIsMarkedAsUnread":
            edit(update) { $0.raw.fields["is_marked_as_unread"] = update.bool("is_marked_as_unread") }
        case "updateUser":
            if let user = update.object("user") { insertUser(user) }
        case "updateUserStatus":
            if let id = update.int("user_id"), var user = users[id] {
                user.statusType = update.object("status")?.type ?? user.statusType
                users[id] = user
            }
            if let id = update.int("user_id"), let status = update.object("status") { statuses[id] = status }
        case "updateBasicGroup":
            if let group = update.object("basic_group"), let id = group.int("id") {
                memberCounts["b\(id)"] = Int(group.int("member_count") ?? 0)
                basicGroups[id] = group
            }
        case "updateSecretChat":
            if let chat = update.object("secret_chat"), let id = chat.int("id") { secretChats[id] = chat }
        case "updateChatAccentColors":
            edit(update) { chat in
                for field in ["accent_color_id", "background_custom_emoji_id", "profile_accent_color_id", "profile_background_custom_emoji_id"] where update[field] != nil {
                    chat.raw.fields[field] = update[field]
                }
                chat.raw.fields["upgraded_gift_colors"] = update["upgraded_gift_colors"]
            }
        case "updateChatHasWelcomeMessages": edit(update) { $0.raw.fields["has_welcome_messages"] = update.bool("has_welcome_messages") }
        case "updateChatHasProtectedContent": edit(update) { $0.raw.fields["has_protected_content"] = update.bool("has_protected_content") }
        // What the composer depends on, kept in the chat's own fields.
        case "updateChatPermissions": edit(update) { $0.raw.fields["permissions"] = update["permissions"] }
        case "updateChatMessageSender": edit(update) { $0.raw.fields["message_sender_id"] = update["message_sender_id"] }
        case "updateChatBlockList": edit(update) { $0.raw.fields["block_list"] = update["block_list"] }
        case "updateChatDefaultDisableNotification": edit(update) { $0.raw.fields["default_disable_notification"] = update.bool("default_disable_notification") }
        case "updateChatHasScheduledMessages": edit(update) { $0.raw.fields["has_scheduled_messages"] = update.bool("has_scheduled_messages") }
        case "updateSupergroup":
            if let group = update.object("supergroup"), let id = group.int("id") {
                memberCounts["s\(id)"] = Int(group.int("member_count") ?? 0)
                supergroups[id] = group
            }
        case "updateChatOnlineMemberCount":
            if let id = update.int("chat_id") { onlineCounts[id] = Int(update.int("online_member_count") ?? 0) }
        case "updateChatPendingJoinRequests":
            if let id = update.int("chat_id") { joinRequests[id] = update.object("pending_join_requests") }
        case "updateChatVideoChat":
            if let id = update.int("chat_id") { videoChats[id] = update.object("video_chat") }
        case "updateUnreadChatCount", "updateUnreadMessageCount":
            if let kind = ChatListKind(update.object("chat_list")) {
                let count = UnreadChats(count: Int(update.int("unread_count") ?? 0), unmuted: Int(update.int("unread_unmuted_count") ?? 0))
                if update.type == "updateUnreadChatCount" { countedChats[kind] = count } else { countedMessages[kind] = count }
            }
        case "updateChatFolders":
            allFolders = update.objects("chat_folders").map { info in
                ChatFolder(id: info.int("id") ?? 0,
                           title: info.object("name")?.object("text")?.string("text") ?? info.string("title") ?? "",
                           icon: info.object("icon")?.string("name") ?? "",
                           entities: info.object("name")?.object("text")?.objects("entities") ?? [])
            }
            mainListPosition = Int(update.int("main_chat_list_position") ?? 0)
        case "updateCommunity": if let community = update.object("community"), let id = community.int("id") { communities[id] = community }
        case "updateActiveEmojiReactions": activeReactions = update["emojis"] as? [String] ?? []
        case "updateAllowedBotUsernamePremiumSuffixes": botSuffixes = update.fields["suffixes"] as? [String] ?? []
        case "updateDiceEmojis": diceEmojis = update["emojis"] as? [String] ?? []
        case "updateOption":
            if let name = update.string("name") {
                options[name] = update.object("value")?["value"]
                if name == "my_id" { myId = update.object("value")?.int("value") }
            }
        default:
            break
        }
    }

    private func insert(_ chat: TDObject) {
        guard let id = chat.int("id") else { return }
        let type = chat.object("type")
        let summary = ChatSummary(
            id: id,
            title: chat.string("title") ?? "",
            type: type?.type ?? "",
            userId: type?.int("user_id"),
            unreadCount: Int(chat.int("unread_count") ?? 0),
            unreadMentionCount: Int(chat.int("unread_mention_count") ?? 0),
            lastMessage: chat.object("last_message"),
            draft: chat.object("draft_message"),
            muted: isMuted(chat),
            photo: chat.object("photo"),
            lastReadOutboxId: chat.int("last_read_outbox_message_id") ?? 0,
            lastReadInboxId: chat.int("last_read_inbox_message_id") ?? 0,
            raw: chat
        )
        if veil.conceals(id) { veiled[id] = summary } else { chats[id] = summary }
        for position in chat.objects("positions") { applyPosition(id, position) }
        if let videoChat = chat.object("video_chat") { videoChats[id] = videoChat }
    }

    private func insertUser(_ user: TDObject) {
        guard let id = user.int("id") else { return }
        if let status = user.object("status") { statuses[id] = status }
        users[id] = UserSummary(
            id: id,
            firstName: user.string("first_name") ?? "",
            lastName: user.string("last_name") ?? "",
            username: (user.object("usernames")?["active_usernames"] as? [String])?.first,
            isVerified: user.object("verification_status")?.bool("is_verified") ?? user.bool("is_verified"),
            isPremium: user.bool("is_premium"),
            type: user.object("type")?.type ?? "",
            statusType: user.object("status")?.type ?? "",
            raw: user
        )
    }

    private func edit(_ update: TDObject, _ change: (inout ChatSummary) -> Void) {
        guard let id = update.int("chat_id") else { return }
        if var chat = chats[id] { change(&chat); chats[id] = chat }
        if var chat = veiled[id] { change(&chat); veiled[id] = chat }
    }

    private func applyPositions(_ update: TDObject) {
        guard let id = update.int("chat_id") else { return }
        for position in update.objects("positions") { applyPosition(id, position) }
    }

    private func applyPosition(_ chatId: Int64, _ position: TDObject) {
        guard let kind = ChatListKind(position.object("list")) else { return }
        positions[kind, default: [:]][chatId] = (position.int("order") ?? 0, position.bool("is_pinned"))
        sorted[kind] = nil
    }
}

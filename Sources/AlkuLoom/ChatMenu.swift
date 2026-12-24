import AlkuCore
import Foundation
import LoomCore
import TDClient

// The open chat's header ⋯ menu, as Telegram for macOS builds it in `ChatController.buildChatActionsMenu()`
// (packages/ChatUI/Sources/ChatUI/ChatController+Menus.swift, the `.history` / `.peer` case, lines 93–297), with
// AlkuGram's additions there (Chat Rules, Block / Unblock All Members). Mute's durations are the ones the header's
// Mute asks for (ChatController+ChatMembershipActions.swift, `chatInteraction.toggleNotifications`, lines 43–75).

/// What kind of chat the menu is for.
public enum ChatMenuKind: Equatable {
    /// A private chat with a person.
    case user
    case bot
    /// The user's own chat.
    case savedMessages
    /// Telegram's service notifications (777000) and similar service accounts (the Mac's `isServicePeer`).
    case service
    case secret
    case basicGroup
    case supergroup
    case channel
}

/// What the menu needs to know about the chat: its kind and the user's rights in it.
public struct ChatMenuChat: Equatable {
    public var kind: ChatMenuKind
    public var muted: Bool
    /// The user owns the group or channel.
    public var isCreator: Bool
    /// The user is an administrator (or the owner).
    public var isAdmin: Bool
    /// `can_manage_video_chats` (the Mac's `groupAccess.canMakeVoiceChat`); owners and basic-group admins have it.
    public var canManageVideoChats: Bool
    /// `can_delete_messages` (part of the Mac's `canManageDestructTimer` for supergroups and channels).
    public var canDeleteMessages: Bool
    /// The supergroup has a public username (the Mac's `canClearHistory` leaves public supergroups out).
    public var isPublic: Bool
    /// `has_protected_content`: the Mac does not offer Export for it (`chatExportIsRestricted`).
    public var isProtected: Bool
    /// The member list can be read (`can_get_members`, the Mac's `canDisplayParticipants`).
    public var canGetMembers: Bool
    /// `message_auto_delete_time`, 0 when off.
    public var autoDeleteTime: Int
    /// A bot with topics (`has_topics`): the Mac shows only Search there.
    public var isForumBot: Bool

    public init(kind: ChatMenuKind, muted: Bool = false, isCreator: Bool = false, isAdmin: Bool = false, canManageVideoChats: Bool = false,
                canDeleteMessages: Bool = false, isPublic: Bool = false, isProtected: Bool = false, canGetMembers: Bool = false,
                autoDeleteTime: Int = 0, isForumBot: Bool = false) {
        self.kind = kind
        self.muted = muted
        self.isCreator = isCreator
        self.isAdmin = isAdmin || isCreator
        self.canManageVideoChats = canManageVideoChats || isCreator
        self.canDeleteMessages = canDeleteMessages || isCreator
        self.isPublic = isPublic
        self.isProtected = isProtected
        self.canGetMembers = canGetMembers
        self.autoDeleteTime = autoDeleteTime
        self.isForumBot = isForumBot
    }
}

/// The items of the chat menu and its second-level menus, without strings or the server (tests check these).
public enum ChatMenuModel {
    /// Mute's durations, as the header's Mute offers them (ChatController+ChatMembershipActions.swift lines 52–60):
    /// 1 hour, 4 hours, 8 hours, 1 day, 3 days, forever (`Int32.max`).
    public static let muteDurations: [(id: String, key: String, fallback: String, seconds: Int)] = [
        ("mute3600", "ChatList.Mute.1Hour", "For 1 Hour", 3600),
        ("mute14400", "ChatList.Mute.4Hours", "For 4 Hours", 4 * 3600),
        ("mute28800", "ChatList.Mute.8Hours", "For 8 Hours", 8 * 3600),
        ("mute86400", "ChatList.Mute.1Day", "For 1 Day", 86400),
        ("mute259200", "ChatList.Mute.3Days", "For 3 Days", 3 * 86400),
        ("muteForever", "ChatList.Mute.Forever", "Forever", Int(Int32.max)),
    ]

    /// Auto-Delete's values (Int32.secondsInDay / InWeek / InMonth: a month is 31 days on the Mac).
    public static let autoDeleteValues = [0, 86400, 7 * 86400, 31 * 86400]

    /// AlkuGram's own titles, which the Mac writes in code (`alkuL(ru, en)`): by item id.
    public static let alkuTitles: [String: (ru: String, en: String)] = [
        "rules": ("Правила чата", "Chat Rules"),
        "rule.locked": ("Вход по код-паролю", "Open with Passcode"),
        "rule.noRead": ("Не отправлять прочтение", "Don’t Send Read Receipts"),
        "rule.noTyping": ("Не показывать «печатает…»", "Hide “typing…”"),
        "rule.hidden": ("Скрытые сообщения 🤫", "Hidden Messages 🤫"),
        "rule.verify": ("Сверить ключи", "Verify Keys"),
        "blockAll": ("Заблокировать всех участников", "Block All Members"),
        "unblockAll": ("Разблокировать всех участников", "Unblock All Members"),
    ]

    /// The header menu for a chat, in the Mac's order.
    public static func items(_ chat: ChatMenuChat) -> [MenuItem] {
        if chat.kind == .bot && chat.isForumBot {
            // buildChatActionsMenu, lines 27–43: a bot with topics gets Search (and New Topic when the user manages them).
            return [MenuItem("search", "Context.Menu.Search", "Search", icon: "menu_search")]
        }
        let isUser = [.user, .bot, .service].contains(chat.kind)
        var items: [MenuItem] = [
            MenuItem("edit", "Chat.Context.Edit1", "Edit", icon: "menu_edit"),
            MenuItem("info", "Chat.Context.Info", "Info", icon: "menu_show_info"),
        ]
        if chat.kind != .savedMessages {
            items.append(chat.muted
                ? MenuItem("unmute", "Chat.Context.DisableNotifications", "Unmute", icon: "menu_unmuted")
                : MenuItem("mute", "Chat.Context.EnableNotifications", "Mute", icon: "menu_mute", submenu: true))
        }
        let isGroupOrChannel = [.basicGroup, .supergroup, .channel].contains(chat.kind)
        if isGroupOrChannel && chat.canManageVideoChats {
            items.append(chat.kind == .channel
                ? MenuItem("videoChat", "PeerInfo.Action.LiveStream", "Live Stream", icon: "menu_video_chat")
                : MenuItem("videoChat", "PeerInfo.Action.VoiceChat", "Video Chat", icon: "menu_video_chat"))
        }
        if isUser {
            if chat.kind == .user {
                items.append(MenuItem("videoCall", "PeerInfo.Action.VideoCall", "Video", icon: "menu_video_call"))
            }
            if chat.kind != .service {
                items.append(MenuItem("createGroup", "Chat.Context.CreateGroup", "Create Group", icon: "menu_create_group"))
                items.append(MenuItem("wallpaper", "PeerInfo.ChatBackground", "Change Wallpaper", icon: "menu_change_colors"))
            }
        }
        if chat.kind != .secret && !chat.isProtected {
            items.append(MenuItem("export", "ChatExport.MenuTitle", "Export Chat History…", icon: "menu_file"))
        }
        items.append(MenuItem("rules", "", "Chat Rules", icon: "menu_lock", submenu: true))
        if canMassBlock(chat) {
            items.append(MenuItem("blockAll", "", "Block All Members", icon: "menu_restrict"))
            items.append(MenuItem("unblockAll", "", "Unblock All Members", icon: "menu_unblock"))
        }
        items.append(.separator)
        if canManageAutoDelete(chat) && chat.kind != .savedMessages && chat.kind != .service && chat.kind != .secret {
            items.append(MenuItem("autoDelete", "Chat.Context.AutoDelete", "Auto-Delete Messages", icon: autoDeleteIcon(chat.autoDeleteTime), submenu: true))
        }
        if canClearHistory(chat) || (canManageAutoDelete(chat) && chat.kind != .savedMessages) {
            items.append(MenuItem("clear", "Chat.Context.ClearHistory", "Clear Chat History", icon: "menu_clear_history"))
        }
        switch chat.kind {
        case .basicGroup: items.append(MenuItem("delete", "ChatList.Context.DeleteAndExit", "Delete and Leave", destructive: true, icon: "menu_delete"))
        case .channel: items.append(MenuItem("leave", "ChatList.Context.LeaveChannel", "Leave Channel", destructive: true, icon: "menu_leave"))
        case .supergroup: items.append(MenuItem("leave", "ChatList.Context.LeaveGroup", "Leave Group", destructive: true, icon: "menu_leave"))
        default: items.append(MenuItem("delete", "ChatList.Context.DeleteChat", "Delete Chat", destructive: true, icon: "menu_delete"))
        }
        return items
    }

    /// `items` for a kind and mute state, the user an ordinary member.
    public static func items(kind: ChatMenuKind, muted: Bool, isCreator: Bool = false, isAdmin: Bool = false) -> [MenuItem] {
        items(ChatMenuChat(kind: kind, muted: muted, isCreator: isCreator, isAdmin: isAdmin))
    }

    /// Mute's second menu: the durations, then as the chat list's Mute has them "Mute Until..." before Forever, and Sound.
    public static func muteItems() -> [MenuItem] {
        var items = muteDurations.map { duration in
            let icon = duration.seconds == Int(Int32.max) ? "menu_mute" : duration.seconds < 86400 ? "menu_mute_for_1_hour" : "menu_mute_for_2_days"
            return MenuItem(duration.id, duration.key, duration.fallback, icon: icon)
        }
        items.insert(contentsOf: [.separator, untilItem], at: items.count - 1)
        return items + [.separator, soundItem]
    }

    static let untilItem = MenuItem("muteUntil", "ChatList.Mute.Until", "Mute Until...", icon: "menu_schedule_message")
    static let soundItem = MenuItem("sound", "ChatList.Context.Sound", "Sound", icon: "menu_music", submenu: true)

    /// How long a Mute item mutes for, in seconds.
    public static func muteSeconds(_ id: String) -> Int? { muteDurations.first { $0.id == id }?.seconds }

    /// Auto-Delete's second menu: Never, 1 day, 1 week, 1 month and the current value when it is another one.
    /// Ids are "autoDelete<seconds>"; `selected` is the current value's id.
    public static func autoDeleteItems(current: Int) -> (items: [MenuItem], selected: String) {
        var values = autoDeleteValues
        if !values.contains(current) { values.append(current) }
        let items = values.map { value in
            value == 0 ? MenuItem("autoDelete0", "AutoremoveMessages.Never", "Never", icon: autoDeleteIcon(0))
                       : MenuItem("autoDelete\(value)", "", "", icon: autoDeleteIcon(value))
        }
        return (items, "autoDelete\(current)")
    }

    /// Chat Rules' second menu (AlkuGram, lines 185–219): the chat's local rules. Hidden Messages and Verify Keys come from
    /// `moreRules`: they need AlkuGram's servers.
    public static func ruleItems(kind: ChatMenuKind) -> [MenuItem] {
        ["rule.locked", "rule.noRead", "rule.noTyping"].map { MenuItem($0, "", alkuTitles[$0]?.en ?? $0) }
    }

    /// The Mac's `best(_:)` for Auto-Delete's glyph.
    static func autoDeleteIcon(_ value: Int) -> String {
        switch value {
        case 0: return "menu_autodelete_never"
        case 86400: return "menu_autodelete_1d"
        case 7 * 86400: return "menu_autodelete_1w"
        case 31 * 86400: return "menu_autodelete_1m"
        default: return "menu_autodelete_customize"
        }
    }

    /// `Peer.canManageDestructTimer` (SyncCoreExtension.swift): people (not bots), secret chats, basic groups, and
    /// supergroups and channels where the user owns it or may delete messages.
    static func canManageAutoDelete(_ chat: ChatMenuChat) -> Bool {
        switch chat.kind {
        case .user, .service, .savedMessages, .secret, .basicGroup: return true
        case .bot: return false
        case .supergroup, .channel: return chat.isCreator || chat.canDeleteMessages
        }
    }

    /// `Peer.canClearHistory`: basic groups, private and secret chats, and supergroups without a username.
    static func canClearHistory(_ chat: ChatMenuChat) -> Bool {
        switch chat.kind {
        case .channel: return false
        case .supergroup: return !chat.isPublic
        default: return true
        }
    }

    /// `AlkuGramMassBlock.canMassBlock`: any basic group; supergroups and channels the user owns or administers, and
    /// supergroups whose member list can be read.
    static func canMassBlock(_ chat: ChatMenuChat) -> Bool {
        switch chat.kind {
        case .basicGroup: return true
        case .channel: return chat.isAdmin
        case .supergroup: return chat.isAdmin || chat.canGetMembers
        default: return false
        }
    }

    /// Splits a question into lines of at most `width` characters for `.info` rows (MenuOverlay shortens longer ones).
    public static func wrap(_ text: String, width: Int = 30) -> [String] {
        var lines: [String] = []
        for paragraph in text.components(separatedBy: "\n") {
            var line = ""
            for word in paragraph.split(separator: " ") {
                if line.isEmpty { line = String(word) }
                else if line.count + 1 + word.count <= width { line += " " + word }
                else { lines.append(line); line = String(word) }
            }
            if !line.isEmpty { lines.append(line) }
        }
        return lines
    }
}

/// The open chat's ⋯ menu, opened by `MenuOverlay`: as a native menu, Mute, Auto-Delete and Chat Rules are submenus;
/// drawn in the window (no submenus) they open their second menu at the same place. Clear History, Delete / Leave and Block All first ask in a small menu: the Mac's
/// question as `.info` rows, its destructive button(s), Cancel. Changes go to TDLib (setChatNotificationSettings,
/// setChatMessageAutoDeleteTime, deleteChatHistory, leaveChat, setMessageSenderBlockList); with `loadsFromServer`
/// off (demo mode) nothing is sent: Mute / Unmute change the demo chat's state through a local
/// `updateChatNotificationSettings`, the rest is logged.
public final class ChatMenuController {
    let account: Account
    let strings: Strings
    let pane: ChatPaneLibrary
    public let menu: MenuOverlay
    /// Whether the menu may ask and change things on the server (off in demo mode).
    public var loadsFromServer = true
    /// Where what is not available yet (and, in demo mode, what would have been sent) is reported.
    public var log: (String) -> Void = { FileHandle.standardError.write(Data("alkugram: \($0)\n".utf8)) }

    /// Edit: the Mac's selection mode (`changeState()`).
    public var onSelect: ((Int64) -> Void)?
    /// Search (bots with topics). Without it the pane's in-chat search opens.
    public var onSearch: ((Int64) -> Void)?
    /// Info: the chat's profile. Without it the pane's info panel opens.
    public var onProfile: ((Int64) -> Void)?
    /// Video Chat / Live Stream (`makeVoiceChat`).
    public var onVideoChat: ((Int64) -> Void)?
    /// Video (a video call with the person).
    public var onVideoCall: ((Int64) -> Void)?
    /// Create Group with the person.
    public var onCreateGroup: ((Int64) -> Void)?
    /// Change Wallpaper (`showChatThemeSelector`).
    public var onWallpaper: ((Int64) -> Void)?
    /// Export Chat History….
    public var onExport: ((Int64) -> Void)?
    /// One of Chat Rules' items ("rule.locked", "rule.noRead", "rule.noTyping").
    public var onRule: ((Int64, String) -> Void)?
    /// The rules that are on for a chat; their items get a check mark.
    public var rulesOn: ((Int64) -> Set<String>)?
    /// More of Chat Rules' items for a chat (hidden messages).
    public var moreRules: ((Int64) -> [String])?
    /// After Delete Chat / Leave went through (the Mac closes the chat then).
    public var onChatRemoved: ((Int64) -> Void)?
    /// Called with the items each time a menu of this controller opens (the command line prints them).
    public var onMenu: (([MenuItem]) -> Void)?

    /// Mute Until...: asks for a date (the app's date picker), then calls back with it.
    public var onMuteUntil: ((_ chosen: @escaping (Date) -> Void) -> Void)?
    /// The account's saved notification sounds, for the Sound submenu (`loadSounds`).
    public internal(set) var sounds: [ChatSound] = []
    /// The sound being tried out.
    var soundPlayer: SoundPlayer?
    var soundWanted: Int64?

    /// A short notice over the window (the Mac's showModalText).
    public var onNotice: ((String) -> Void)?
    private func notice(_ text: String) { log(text); onNotice?(text) }

    /// How requests reach TDLib (tests replace it).
    var send: (TDObject) async throws -> TDObject
    /// The pause between two blocks of Block All Members (the Mac's 0.35 s).
    var massBlockPause: UInt64 = 350_000_000

    public init(account: Account, strings: Strings, pane: ChatPaneLibrary, menu: MenuOverlay) {
        self.account = account
        self.strings = strings
        self.pane = pane
        self.menu = menu
        let client = account.client
        send = { try await client.request($0) }
    }

    var russian: Bool { strings.language.hasPrefix("ru") }

    func title(_ item: MenuItem) -> String {
        if let alku = ChatMenuModel.alkuTitles[item.id] { return russian ? alku.ru : alku.en }
        if item.id.hasPrefix("autoDelete"), let value = Int(item.id.dropFirst("autoDelete".count)), value > 0 {
            return durationText(value)
        }
        return item.key.isEmpty ? item.fallback : strings(item.key, fallback: item.fallback)
    }

    /// The Mac's `autoremoveLocalized` for whole days, weeks and months (4 weeks and more are months).
    func durationText(_ seconds: Int) -> String {
        let days = seconds / 86400, weeks = days / 7
        let unit: (key: String, count: Int, english: String) =
            seconds < 86400 ? ("Timer.Hours", max(1, seconds / 3600), "hour")
            : seconds < 7 * 86400 ? ("Timer.Days", days, "day")
            : weeks >= 4 ? ("Timer.Months", weeks / 4, "month")
            : ("Timer.Weeks", weeks, "week")
        let (key, count) = (unit.key, unit.count)
        if strings.language.hasPrefix("en") { return "\(count) \(unit.english)\(count == 1 ? "" : "s")" }
        return strings.plural(key, count)
    }

    // MARK: - What the chat is

    /// The menu's view of a chat from what the store has (no server).
    public func describe(_ chat: ChatSummary) -> ChatMenuChat {
        let type = chat.raw.object("type")
        var info = ChatMenuChat(kind: .user, muted: chat.muted, isProtected: account.keepsContent(chat.id),
                                autoDeleteTime: Int(chat.raw.int("message_auto_delete_time") ?? 0))
        switch type?.type {
        case "chatTypeSecret": info.kind = .secret
        case "chatTypeBasicGroup": info.kind = .basicGroup
        case "chatTypeSupergroup":
            info.kind = type?.bool("is_channel") == true ? .channel : .supergroup
            if let group = account.store.supergroups[type?.int("supergroup_id") ?? 0] { apply(group, to: &info) }
        default:
            let userId = type?.int("user_id") ?? chat.userId ?? 0
            let user = account.store.users[userId]
            if chat.id == account.store.myId || (userId != 0 && userId == account.store.myId) { info.kind = .savedMessages }
            else if [777000, 42777, 333000].contains(userId) { info.kind = .service }
            else if user?.type == "userTypeBot" {
                info.kind = .bot
                info.isForumBot = user?.raw.object("type")?.bool("has_topics") ?? false
            }
        }
        return info
    }

    /// The user's status and the username of a `supergroup` (or `basicGroup`) object.
    func apply(_ group: TDObject, to info: inout ChatMenuChat) {
        if let status = group.object("status") {
            let rights = status.object("rights")
            info.isCreator = status.type == "chatMemberStatusCreator"
            info.isAdmin = info.isCreator || status.type == "chatMemberStatusAdministrator"
            info.canManageVideoChats = info.isCreator || (info.kind == .basicGroup && info.isAdmin) || (rights?.bool("can_manage_video_chats") ?? false)
            info.canDeleteMessages = info.isCreator || (rights?.bool("can_delete_messages") ?? false)
        }
        let active = group.object("usernames")?["active_usernames"] as? [String] ?? []
        info.isPublic = !active.isEmpty || !(group.string("username") ?? "").isEmpty
    }

    /// `describe` with what TDLib knows now: getChat (mute, auto-delete), getSupergroup / getBasicGroup (the user's
    /// rights) and getSupergroupFullInfo (can_get_members). All reads.
    @MainActor func describeFromServer(_ chat: ChatSummary) async -> ChatMenuChat {
        var info = describe(chat)
        if let fresh = try? await send(TDObject("getChat", ["chat_id": chat.id])) {
            info.muted = (fresh.object("notification_settings")?.int("mute_for") ?? 0) > 0
            info.autoDeleteTime = Int(fresh.int("message_auto_delete_time") ?? 0)
            info.isProtected = fresh.bool("has_protected_content") && !AlkuGramSwitch.ignoreCopyProtection.isOn
        }
        let type = chat.raw.object("type")
        switch info.kind {
        case .supergroup, .channel:
            let id = type?.int("supergroup_id") ?? 0
            if let group = try? await send(TDObject("getSupergroup", ["supergroup_id": id])) { apply(group, to: &info) }
            if let full = try? await send(TDObject("getSupergroupFullInfo", ["supergroup_id": id])) { info.canGetMembers = full.bool("can_get_members") }
        case .basicGroup:
            if let group = try? await send(TDObject("getBasicGroup", ["basic_group_id": type?.int("basic_group_id") ?? 0])) { apply(group, to: &info) }
        default:
            break
        }
        return info
    }

    // MARK: - Opening

    /// The submenus of items that features add with `moreItems` (Translate).
    public var moreSubmenu: ((String, Int64) -> MenuSubmenu?)?

    /// Opens the open chat's menu with its top-right corner at `point` (under the header's ⋯ button).
    public func open(at point: CGPoint, in bounds: CGSize) {
        guard let chatId = pane.chatId else { return }
        open(chat: chatId, at: point, in: bounds)
    }

    public func open(chat chatId: Int64, at point: CGPoint, in bounds: CGSize) {
        guard let chat = account.store.chats[chatId] else { return }
        loadSounds()
        guard loadsFromServer else {
            let info = describe(chat)
            show(ChatMenuModel.items(info), info: info, chatId: chatId, at: point, in: bounds)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let info = await self.describeFromServer(chat)
            guard self.pane.chatId == nil || self.pane.chatId == chatId else { return }
            self.show(ChatMenuModel.items(info), info: info, chatId: chatId, at: point, in: bounds)
        }
    }

    /// The menu as features change it (topics: New Topic, a topic's own menu), and their items' actions (true: done).
    public var moreItems: ((Int64, [MenuItem]) -> [MenuItem])?
    public var pickMore: ((String, Int64) -> Bool)?

    func show(_ items: [MenuItem], info: ChatMenuChat, chatId: Int64, at point: CGPoint, in bounds: CGSize) {
        let items = moreItems?(chatId, items) ?? items
        menu.open(items, at: point, alignRight: true, in: bounds, title: title,
                  submenu: { [weak self] item in self?.submenu(item.id, info: info, chatId: chatId) }) { [weak self] picked in
            if self?.pickMore?(picked, chatId) == true { return }
            self?.pick(picked, info: info, chatId: chatId, at: point, in: bounds)
        }
        onMenu?(items)
    }

    func present(_ items: [MenuItem], at point: CGPoint, in bounds: CGSize, pick: @escaping (String) -> Void) {
        menu.open(items, at: point, alignRight: true, in: bounds, title: title, pick: pick)
        onMenu?(items)
    }

    /// The submenus of Mute, Auto-Delete and Chat Rules (beside the item in a native menu, in its place otherwise).
    func submenu(_ id: String, info: ChatMenuChat, chatId: Int64) -> MenuSubmenu? {
        switch id {
        case "mute":
            return muteSubmenu(ChatMenuModel.muteItems(), chatId: chatId)
        case "unmute":
            return unmuteSubmenu(chatId: chatId)
        case "autoDelete":
            let (items, selected) = ChatMenuModel.autoDeleteItems(current: info.autoDeleteTime)
            return MenuSubmenu(items: items, title: { [weak self] item in
                let text = self?.title(item) ?? item.fallback
                return item.id == selected ? text + " ✓" : text
            }) { [weak self] picked in
                guard picked.hasPrefix("autoDelete"), let value = Int(picked.dropFirst("autoDelete".count)) else { return }
                self?.setAutoDelete(chatId, seconds: value)
            }
        case "rules":
            return MenuSubmenu(items: ChatMenuModel.ruleItems(kind: info.kind) + (moreRules?(chatId) ?? []).map { MenuItem($0, "", $0) }, title: { [weak self, on = rulesOn?(chatId) ?? []] in
                (self?.title($0) ?? $0.fallback) + (on.contains($0.id) ? " ✓" : "")
            }) { [weak self] picked in
                guard let self else { return }
                if let onRule = self.onRule { onRule(chatId, picked) } else { NotHere.tell("chat menu \(picked) for chat \(chatId)") }
            }
        default:
            return moreSubmenu?(id, chatId)
        }
    }

    // MARK: - Picking

    func pick(_ item: String, info: ChatMenuChat, chatId: Int64, at point: CGPoint, in bounds: CGSize) {
        switch item {
        case "edit": call(onSelect, "Edit (select messages)", chatId)
        case "info":
            if let onProfile { onProfile(chatId) } else { pane.showInfo(true) }
        case "search":
            if let onSearch { onSearch(chatId) } else { pane.openSearch() }
        case "videoChat": call(onVideoChat, "Video Chat", chatId)
        case "videoCall": call(onVideoCall, "Video Call", chatId)
        case "createGroup": call(onCreateGroup, "Create Group", chatId)
        case "wallpaper": call(onWallpaper, "Change Wallpaper", chatId)
        case "export": call(onExport, "Export Chat History", chatId)
        case "mute", "autoDelete", "rules":
            guard let sub = submenu(item, info: info, chatId: chatId) else { return }
            menu.openInPlace(sub, at: point, alignRight: true, in: bounds, opened: onMenu)
        case "unmute":
            setMute(chatId, seconds: 0)
        case "clear": confirmClear(info, chatId: chatId, at: point, in: bounds)
        case "delete", "leave": confirmRemove(info, chatId: chatId, at: point, in: bounds)
        case "blockAll", "unblockAll": massBlock(chatId, info: info, block: item == "blockAll", at: point, in: bounds)
        default:
            if let sub = moreSubmenu?(item, chatId) { menu.openInPlace(sub, at: point, alignRight: true, in: bounds, opened: onMenu); return }
            NotHere.tell("chat menu \(item) for chat \(chatId)")
        }
    }

    func call(_ callback: ((Int64) -> Void)?, _ name: String, _ chatId: Int64) {
        if let callback { callback(chatId) } else { NotHere.tell("chat menu \(name) for chat \(chatId)") }
    }

    // MARK: - Confirmations

    /// A small menu asking `question`: its lines as `.info` rows, then the choices (id, title, destructive) and Cancel.
    func confirm(_ question: String, choices: [(id: String, title: String, destructive: Bool)], at point: CGPoint, in bounds: CGSize,
                 then action: @escaping (String) -> Void) {
        var items = ChatMenuModel.wrap(question).enumerated().map { MenuItem("q\($0.offset)", "", $0.element, kind: .info) }
        items.append(.separator)
        items += choices.map { MenuItem($0.id, "", $0.title, destructive: $0.destructive) }
        items.append(MenuItem("cancel", "Alert.Cancel", "Cancel"))
        present(items, at: point, in: bounds) { picked in
            guard picked != "cancel", !picked.hasPrefix("q") else { return }
            action(picked)
        }
    }

    func name(_ chatId: Int64) -> String { account.store.chats[chatId]?.title ?? "" }

    /// Whether deleting a private chat may delete it for the other person too: people, not bots or yourself.
    func canRevoke(_ info: ChatMenuChat) -> Bool { info.kind == .user || info.kind == .service }

    /// ClearPeerHistory.swift `clearHistory`: the question by chat kind, Clear, and "Delete for Me and …" in private chats.
    func confirmClear(_ info: ChatMenuChat, chatId: Int64, at point: CGPoint, in bounds: CGSize) {
        let question: String
        switch info.kind {
        case .savedMessages: question = strings("peerInfo.Confirm.ClearHistory.SavedMesssages", fallback: "This will delete all messages and media in this chat from your Telegram cloud.")
        case .user, .service, .secret: question = canRevoke(info) || info.kind == .secret
            ? strings("peerInfo.Confirm.ClearHistory.UserBothSides", fallback: "Are you sure you want to delete all messages in the chat?")
            : strings("peerInfo.Confirm.ClearHistory.User", fallback: "This will delete all messages and media in this chat from your Telegram cloud. Your chat partner will still have them.")
        case .bot: question = strings("peerInfo.Confirm.ClearHistory.User", fallback: "This will delete all messages and media in this chat from your Telegram cloud. Your chat partner will still have them.")
        default: question = strings("peerInfo.Confirm.ClearHistory.Group", fallback: "This will delete all messages and media in this chat from your Telegram cloud. Other members of the group will still have them.")
        }
        var choices: [(id: String, title: String, destructive: Bool)] = [("clearForMe", strings("PeerInfo.Confirm.Clear", fallback: "Clear"), true)]
        if canRevoke(info) {
            choices.append(("clearForAll", strings("Chat.Message.DeleteForMeAndPerson", fallback: "Delete for Me and %@").replacingFirst("%@", with: name(chatId)), true))
        } else if info.kind == .supergroup && info.canDeleteMessages {
            choices.append(("clearForAll", strings("Chat.Message.DeleteForAll", fallback: "Delete for All"), true))
        }
        confirm(question, choices: choices, at: point, in: bounds) { [weak self] picked in
            self?.perform("deleteChatHistory", TDObject("deleteChatHistory", ["chat_id": chatId, "remove_from_chat_list": false, "revoke": picked == "clearForAll" || info.kind == .secret]))
        }
    }

    /// LeaveChatActions.swift `showStandardLeaveDialog`: Delete Chat / Delete and Leave / Leave Group / Leave Channel.
    public func confirmRemove(_ info: ChatMenuChat, chatId: Int64, at point: CGPoint, in bounds: CGSize) {
        let delete = strings("Confirm.Delete", fallback: "Delete")
        var choices: [(id: String, title: String, destructive: Bool)]
        let question: String
        switch info.kind {
        case .secret:
            question = account.store.secretState(chatId) == .closed ? strings("PeerInfo.Confirm.DeleteUserChat", fallback: "Are you sure you want to delete the chat?")
                : strings.filled("AlkuGram.Secret.DeleteText", [name(chatId)], fallback: "The secret chat with %@ will end, and its messages will be deleted for both of you. This can't be undone.")
            choices = [("deleteSecret", delete, true)]
        case .channel:
            question = strings("PeerInfo.Confirm.LeaveChannel", fallback: "Are you sure you want to leave this channel?")
            choices = [("leave", strings("Alert.OK", fallback: "OK"), true)]
        case .supergroup:
            question = strings("Confirm.LeaveGroup", fallback: "Are you sure you want to leave this group?")
            choices = [("leave", strings("peerInfo.Confirm.Leave", fallback: "Leave"), true)]
        case .basicGroup:
            question = strings("PeerInfo.Confirm.DeleteChat", fallback: "Are you sure you want to delete all message history and leave \"%@\"?\n\nThis action cannot be undone.").replacingFirst("%@", with: name(chatId))
            choices = [("deleteAndLeave", delete, true)]
        default:
            question = strings("PeerInfo.Confirm.DeleteUserChat", fallback: "Are you sure you want to delete the chat?")
            choices = [("delete", delete, true)]
            if canRevoke(info) {
                choices.append(("deleteForAll", strings("Chat.Message.DeleteForMeAndPerson", fallback: "Delete for Me and %@").replacingFirst("%@", with: name(chatId)), true))
            } else if info.kind == .bot {
                choices.append(("blockBot", strings("PeerInfo.StopBot", fallback: "Block Bot"), true))
            }
        }
        confirm(question, choices: choices, at: point, in: bounds) { [weak self] picked in
            guard let self else { return }
            switch picked {
            case "deleteSecret":
                let requests = self.account.secretRemoval(chatId)
                self.perform("delete secret chat", requests[0], then: requests.dropFirst().first, removes: chatId)
            case "leave":
                self.perform("leaveChat", TDObject("leaveChat", ["chat_id": chatId]), removes: chatId)
            case "deleteAndLeave":
                self.perform("leaveChat", TDObject("leaveChat", ["chat_id": chatId]), then: TDObject("deleteChatHistory", ["chat_id": chatId, "remove_from_chat_list": true, "revoke": false]), removes: chatId)
            case "blockBot":
                let userId = self.account.store.chats[chatId]?.userId ?? 0
                self.perform("block bot", Account.blockRequest(userId, true),
                             then: TDObject("deleteChatHistory", ["chat_id": chatId, "remove_from_chat_list": true, "revoke": false]), removes: chatId)
            default:
                self.perform("deleteChatHistory", TDObject("deleteChatHistory", ["chat_id": chatId, "remove_from_chat_list": true, "revoke": picked == "deleteForAll"]), removes: chatId)
            }
        }
    }

    // MARK: - Server changes

    /// Sends `request` (and `then` after it succeeded); in demo mode only logs. `removes`: the chat to report to
    /// `onChatRemoved` once done.
    func perform(_ what: String, _ request: TDObject, then next: TDObject? = nil, removes: Int64? = nil) {
        // The demo's stand-in server takes the chat out of the list.
        guard loadsFromServer || removes != nil && account.client.fake != nil else {
            log("chat menu: \(request.type)\(next.map { " + \($0.type)" } ?? "") (demo: nothing sent)")
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await self.send(request)
                if let next { _ = try await self.send(next) }
                if let removes { self.onChatRemoved?(removes) }
            } catch {
                self.log("chat menu \(what): \(error)")
                self.account.client.tell(error)
            }
        }
    }

    /// A channel added from News keeps quiet.
    public func mute(_ chatId: Int64) { setMute(chatId, seconds: Int(Int32.max)) }

    /// Mute for `seconds` (`Int32.max`: forever) or unmute (0).
    func setMute(_ chatId: Int64, seconds: Int) {
        changeNotifications(chatId, seconds == 0 ? "unmuted" : "muted for \(seconds) s") { settings in
            settings["use_default_mute_for"] = false
            settings["mute_for"] = seconds
        }
    }

    /// setChatNotificationSettings with the chat's other settings as they are (getChat first). Demo mode changes the
    /// store's chat through a local update.
    func changeNotifications(_ chatId: Int64, _ what: String, _ change: @escaping (inout [String: Any]) -> Void) {
        guard loadsFromServer else {
            var settings = account.store.chats[chatId]?.raw.object("notification_settings")?.fields ?? ["@type": "chatNotificationSettings"]
            change(&settings)
            // What TDLib would send back; it goes through Account like any update (store, onChange), nothing is sent.
            account.client.onUpdate?(TDObject("updateChatNotificationSettings", ["chat_id": chatId, "notification_settings": settings]))
            log("chat menu: \(what) chat \(chatId) (demo: nothing sent)")
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let chat = try? await self.send(TDObject("getChat", ["chat_id": chatId]))
            var settings = chat?.object("notification_settings")?.fields ?? ["@type": "chatNotificationSettings", "use_default_sound": true,
                                                                              "use_default_show_preview": true, "use_default_mute_stories": true,
                                                                              "use_default_disable_pinned_message_notifications": true,
                                                                              "use_default_disable_mention_notifications": true]
            settings["@type"] = "chatNotificationSettings"
            change(&settings)
            do {
                _ = try await self.send(TDObject("setChatNotificationSettings", ["chat_id": chatId, "notification_settings": settings]))
            } catch {
                self.log("chat menu notifications: \(error)")
                self.account.client.tell(error)
            }
        }
    }

    /// Auto-Delete: setChatMessageAutoDeleteTime.
    func setAutoDelete(_ chatId: Int64, seconds: Int) {
        perform("auto-delete", TDObject("setChatMessageAutoDeleteTime", ["chat_id": chatId, "message_auto_delete_time": seconds]))
    }

    // MARK: - Block / Unblock All Members (AlkuGram)

    /// AlkuGramMassBlock.run: the chat's members who are people (not the user, admins, bots or contacts: the Mac's
    /// default exceptions) and not yet blocked (or, to unblock, blocked), a question with their count, then
    /// setMessageSenderBlockList for each, one at a time with a pause. Demo mode asks its own stand-in for TDLib.
    func massBlock(_ chatId: Int64, info: ChatMenuChat, block: Bool, at point: CGPoint, in bounds: CGSize) {
        guard loadsFromServer || account.client.fake != nil else {
            log("chat menu: \(block ? "Block" : "Unblock") All Members of chat \(chatId) (demo: nothing sent)")
            return
        }
        let ru = russian
        Task { @MainActor [weak self] in
            guard let self else { return }
            let targets = await self.massBlockTargets(chatId, block: block)
            guard !targets.isEmpty else {
                let text = block ? (ru ? "Некого блокировать: все участники уже заблокированы или попадают в исключения." : "Nobody to block: all members are already blocked or excluded.")
                                 : (ru ? "Некого разблокировать среди участников этого чата." : "Nobody to unblock among this chat’s members.")
                self.notice(text)
                return
            }
            let n = targets.count
            let header = block ? (ru ? "Заблокировать \(n) участников?" : "Block \(n) members?") : (ru ? "Разблокировать \(n) участников?" : "Unblock \(n) members?")
            let text = block ? (ru ? "Они попадут в ваш личный чёрный список: не смогут писать вам и звонить. Это не бан в группе." : "They’ll be added to your personal block list: they won’t be able to message or call you. This is not a ban in the group.")
                             : (ru ? "Участники этого чата будут убраны из вашего чёрного списка." : "This chat’s members will be removed from your block list.")
            let ok = block ? (ru ? "Заблокировать" : "Block") : (ru ? "Разблокировать" : "Unblock")
            self.confirm(header + "\n" + text, choices: [("massBlock", ok, block)], at: point, in: bounds) { [weak self] _ in
                self?.performMassBlock(targets, block: block)
            }
        }
    }

    /// The user ids Block / Unblock All would change, from getBasicGroupFullInfo or getSupergroupMembers (pages of
    /// 200, at most 10,000), getUser for unknown people and getBlockedMessageSenders. All reads.
    @MainActor func massBlockTargets(_ chatId: Int64, block: Bool) async -> [Int64] {
        guard let type = account.store.chats[chatId]?.raw.object("type") else { return [] }
        var members: [TDObject] = []
        if type.type == "chatTypeBasicGroup" {
            members = (try? await send(TDObject("getBasicGroupFullInfo", ["basic_group_id": type.int("basic_group_id") ?? 0])))?.objects("members") ?? []
        } else if type.type == "chatTypeSupergroup" {
            var offset = 0
            while members.count < 10_000 {
                let page = (try? await send(TDObject("getSupergroupMembers", ["supergroup_id": type.int("supergroup_id") ?? 0,
                                                                              "filter": ["@type": "supergroupMembersFilterRecent"], "offset": offset, "limit": 200])))?.objects("members") ?? []
                members += page
                offset += page.count
                if page.count < 200 { break }
            }
        }
        let me = account.store.myId
        var candidates: [Int64] = []
        for member in members {
            guard let sender = member.object("member_id"), sender.type == "messageSenderUser", let id = sender.int("user_id"),
                  id != me, !candidates.contains(id) else { continue }
            let status = member.object("status")?.type
            if status == "chatMemberStatusCreator" || status == "chatMemberStatusAdministrator", AlkuGramSwitch.massBlockSkipAdmins.isOn { continue }
            var user = account.store.users[id]?.raw
            if user == nil { user = try? await send(TDObject("getUser", ["user_id": id])) }
            if user?.object("type")?.type == "userTypeBot", AlkuGramSwitch.massBlockSkipBots.isOn { continue }
            if user?.bool("is_contact") == true, AlkuGramSwitch.massBlockSkipContacts.isOn { continue }
            candidates.append(id)
        }
        var blocked = Set<Int64>()
        var offset = 0
        while true {
            let page = (try? await send(TDObject("getBlockedMessageSenders", ["block_list": ["@type": "blockListMain"], "offset": offset, "limit": 100])))?.objects("senders") ?? []
            for sender in page where sender.type == "messageSenderUser" { if let id = sender.int("user_id") { blocked.insert(id) } }
            offset += page.count
            if page.count < 100 { break }
        }
        return candidates.filter { blocked.contains($0) != block }
    }

    func performMassBlock(_ targets: [Int64], block: Bool) {
        let ru = russian
        notice(block ? (ru ? "Блокирую \(targets.count)… Можно закрыть чат." : "Blocking \(targets.count)… You can close the chat.") : (ru ? "Разблокирую \(targets.count)…" : "Unblocking \(targets.count)…"))
        Task { @MainActor [weak self] in
            guard let self else { return }
            for (index, id) in targets.enumerated() {
                if index > 0 { try? await Task.sleep(nanoseconds: self.massBlockPause) }
                _ = try? await self.send(Account.blockRequest(id, block))
            }
            self.notice(block ? (ru ? "Заблокировано: \(targets.count)" : "Blocked: \(targets.count)") : (ru ? "Разблокировано: \(targets.count)" : "Unblocked: \(targets.count)"))
        }
    }
}

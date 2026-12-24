import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient

// The chat list's row actions as Telegram for macOS has them: the row context menu
// (ChatListRowItem.chatListMenuItems, packages/ChatListUI/Sources/ChatListUI/ChatListRowItem.swift lines 1630–2080),
// the swipe actions (ChatListChromeLoomLibrary.makeChatSwipeOptions, lines 155–195), pinned chats dragged into a new
// order (`chatList.reorder`) and the Archived Chats row's Collapse / Expand.

/// What the row menu needs to know about a chat.
public struct ChatListMenuChat: Equatable {
    public var kind: ChatMenuKind
    public var pinned = false
    public var muted = false
    /// It has unread messages or mentions (the badge shows).
    public var unread = false
    /// Marked as unread by the user.
    public var markedUnread = false
    /// It sits in the archive.
    public var archived = false
    /// The open list is this folder ("Remove from folder").
    public var folder: Int64?
    /// The user's folders for "Add to folder": id, title, whether the folder shows the chat, and whether the
    /// click may change it (a folder that would be left empty may not lose its last chat).
    public var folders: [(id: Int64, title: String, included: Bool, enabled: Bool)] = []
    /// A supergroup with a username (its history cannot be cleared).
    public var isPublic = false

    public init(kind: ChatMenuKind) { self.kind = kind }

    public static func == (a: ChatListMenuChat, b: ChatListMenuChat) -> Bool {
        a.kind == b.kind && a.pinned == b.pinned && a.muted == b.muted && a.unread == b.unread && a.markedUnread == b.markedUnread
            && a.archived == b.archived && a.folder == b.folder && a.isPublic == b.isPublic
            && a.folders.map { "\($0.id)|\($0.title)|\($0.included)|\($0.enabled)" } == b.folders.map { "\($0.id)|\($0.title)|\($0.included)|\($0.enabled)" }
    }

    /// The chat may go to the archive (ChatListRowItem.canArchive: not Saved Messages, not Telegram's service
    /// notifications).
    var canArchive: Bool { kind != .savedMessages && kind != .service }
}

/// The row menu's items without strings or the server (tests check these).
public enum ChatListMenuModel {
    /// Mute ▸ for the chat list (ChatListRowItem lines 1836–1866): 1 hour, 8 hours, 3 days; Mute Until..., Forever; Sound.
    public static let muteDurations: [(id: String, key: String, fallback: String, seconds: Int, icon: String)] = [
        ("mute3600", "ChatList.Mute.1Hour", "For 1 Hour", 3600, "menu_mute_for_1_hour"),
        ("mute28800", "ChatList.Mute.8Hours", "For 8 Hours", 8 * 3600, "menu_mute_for_1_hour"),
        ("mute259200", "ChatList.Mute.3Days", "For 3 Days", 3 * 86400, "menu_mute_for_2_days"),
        ("muteForever", "ChatList.Mute.Forever", "Forever", Int(Int32.max), "menu_mute"),
    ]

    /// The row menu in the Mac's groups: pin, mute, read state; archive and folders; clear and delete.
    public static func items(_ chat: ChatListMenuChat) -> [MenuItem] {
        var first: [MenuItem] = [], second: [MenuItem] = [], third: [MenuItem] = []
        first.append(chat.pinned ? MenuItem("unpin", "ChatList.Context.Unpin", "Unpin", icon: "menu_unpin")
                                 : MenuItem("pin", "ChatList.Context.Pin", "Pin", icon: "menu_pin"))
        if chat.canArchive || chat.archived {
            second.append(chat.archived ? MenuItem("unarchive", "ChatList.Swiping.Unarchive", "Unarchive", icon: "menu_unarchive")
                                        : MenuItem("archive", "ChatList.Swiping.Archive", "Archive", icon: "menu_archive"))
        }
        if chat.kind != .savedMessages {
            first.append(chat.muted ? MenuItem("unmute", "ChatList.Context.Unmute", "Unmute", icon: "menu_unmuted")
                                    : MenuItem("mute", "ChatList.Context.Mute", "Mute", icon: "menu_mute", submenu: true))
        }
        switch chat.kind {
        case .user, .bot, .service, .secret, .savedMessages:
            third.append(MenuItem("clear", "ChatList.Context.ClearHistory", "Clear History", icon: "menu_clear_history"))
            third.append(MenuItem("delete", "ChatList.Context.DeleteChat", "Delete Chat", destructive: true, icon: "menu_delete"))
        default: break
        }
        if chat.kind != .secret {
            if !chat.markedUnread && !chat.unread {
                first.append(MenuItem("markUnread", "ChatList.Context.MaskAsUnread", "Mark as Unread", icon: "menu_unread"))
            } else {
                first.append(MenuItem("markRead", "ChatList.Context.MaskAsRead", "Mark as Read", icon: "menu_read"))
            }
        }
        switch chat.kind {
        case .basicGroup:
            third.append(MenuItem("clear", "ChatList.Context.ClearHistory", "Clear History", icon: "menu_delete"))
            third.append(MenuItem("delete", "ChatList.Context.DeleteAndExit", "Delete and Exit", destructive: true, icon: "menu_delete"))
        case .channel:
            third.append(MenuItem("leave", "ChatList.Context.LeaveChannel", "Leave Channel", destructive: true, icon: "menu_leave"))
        case .supergroup:
            if !chat.isPublic { third.append(MenuItem("clear", "ChatList.Context.ClearHistory", "Clear History", icon: "menu_clear_history")) }
            third.append(MenuItem("leave", "ChatList.Context.LeaveGroup", "Leave Group", destructive: true, icon: "menu_delete"))
        default: break
        }
        if chat.kind != .secret && !chat.folders.isEmpty {
            second.append(MenuItem("folders", "ChatList.Filter.AddToFolder", "Add to Folder...", icon: "menu_add_to_folder", submenu: true))
        }
        if chat.kind != .secret, chat.folder != nil {
            second.append(MenuItem("removeFromFolder", "ChatList.Filter.RemoveFromFolder", "Remove from Folder", icon: "menu_unarchive"))
        }
        var items: [MenuItem] = []
        for group in [first, second, third] where !group.isEmpty {
            if !items.isEmpty { items.append(.separator) }
            items += group
        }
        return items
    }

    /// Mute's second menu, as the Mac has it: durations; Mute Until..., Forever; Sound ▸.
    public static func muteItems() -> [MenuItem] {
        var items = muteDurations.map { MenuItem($0.id, $0.key, $0.fallback, icon: $0.icon) }
        items.insert(contentsOf: [.separator, ChatMenuModel.untilItem], at: 3)
        return items + [.separator, ChatMenuModel.soundItem]
    }

    public static func muteSeconds(_ id: String) -> Int? { muteDurations.first { $0.id == id }?.seconds }

    /// "Add to folder"'s second menu: one row per folder ("folder<id>"), a check on those that show the chat; a
    /// folder whose last chat it is cannot be picked (an `.info` row).
    public static func folderItems(_ chat: ChatListMenuChat) -> [MenuItem] {
        chat.folders.map { folder in
            MenuItem("folder\(folder.id)", "", folder.title + (folder.included ? "  ✓" : ""), kind: folder.enabled ? .action : .info, icon: "menu_folder")
        }
    }

    /// The Archived Chats row's menu: Collapse, or Expand when collapsed (ChatListRowItem lines 1944–1954), then
    /// Archive Settings (on the Mac in the archive's ⋯ menu, which AlkuGram for Linux's archive header lacks).
    public static func archiveItems(collapsed: Bool) -> [MenuItem] {
        [collapsed ? MenuItem("expand", "ChatList.RevealAction.Expand", "Expand", icon: "menu_expand")
                   : MenuItem("collapse", "ChatList.RevealAction.Collapse", "Collapse", icon: "menu_collapse"),
         .separator,
         MenuItem("archiveSettings", "Archive.Title", "Archive Settings", icon: "menu_archive")]
    }

    /// The swipe actions' ids (makeChatSwipeOptions): leading Read / Unread; trailing Pin / Unpin, Delete, and
    /// Archive / Unarchive in All Chats. Saved Messages and Telegram's notifications have none.
    public static func swipes(_ chat: ChatListMenuChat, allChats: Bool) -> (leading: [String], trailing: [String]) {
        guard chat.canArchive else { return ([], []) }
        var leading: [String] = []
        if chat.kind != .secret || chat.unread || chat.markedUnread {
            leading.append(!chat.markedUnread && !chat.unread && chat.kind != .secret ? "unread" : "read")
        }
        var trailing = [chat.pinned ? "unpin" : "pin", "delete"]
        if allChats { trailing.append(chat.archived ? "unarchive" : "archive") }
        return (leading, trailing)
    }
}

/// Runs the chat list's row menu, swipes and pinned drag through `MenuOverlay`'s public API. Changes go to TDLib
/// (toggleChatIsPinned, setChatNotificationSettings, viewMessages / toggleChatIsMarkedAsUnread, addChatToList,
/// editChatFolder, setPinnedChats, deleteChatHistory / leaveChat); with `loadsFromServer` off (demo mode) nothing
/// is sent and each change comes back as the updates TDLib would send.
public final class ChatListActions {
    let account: Account
    let strings: Strings
    let menu: MenuOverlay
    let chatMenu: ChatMenuController
    public let folders: ChatFolderService
    public var palette: Palette { didSet { swipeOptions = [:] } }
    /// Whether changes go to TDLib (off in demo mode).
    public var loadsFromServer = true {
        didSet { folders.loadsFromServer = loadsFromServer }
    }
    public var log: (String) -> Void = { FileHandle.standardError.write(Data("alkugram: \($0)\n".utf8)) }
    /// The last word on a chat's row menu, and what a feature's own items do (true: taken).
    public var changeItems: ((Int64, [MenuItem]) -> [MenuItem])?
    public var pickItem: ((Int64, String) -> Bool)?
    /// Called with the items each time one of the menus opens (the command line prints them).
    public var onMenu: (([MenuItem]) -> Void)?
    /// The list shown (pin and pinned order are per list).
    public var list: () -> ChatListKind = { .main }
    /// Whether the Archived Chats row is collapsed (kept on this device).
    public var archiveCollapsed = false
    public var onArchiveCollapsed: ((Bool) -> Void)?
    /// A notice for the user (pin limit, folder limits).
    public var onNotice: ((String) -> Void)?
    /// The Archived Chats row's menu ▸ Archive Settings.
    public var onArchiveSettings: (() -> Void)?
    private var swipeOptions: [String: Value] = [:], swipeLanguage = ""
    /// How requests reach TDLib (tests replace it).
    var send: (TDObject) async throws -> TDObject

    public init(account: Account, strings: Strings, palette: Palette, menu: MenuOverlay, chatMenu: ChatMenuController) {
        self.account = account
        self.strings = strings
        self.palette = palette
        self.menu = menu
        self.chatMenu = chatMenu
        folders = ChatFolderService(account: account)
        let client = account.client
        send = { try await client.request($0) }
    }

    func title(_ item: MenuItem) -> String { item.key.isEmpty ? item.fallback : strings(item.key, fallback: item.fallback) }

    // MARK: - What the chat is

    /// `withFolders`: also which folders have it, which only the menu needs.
    public func describe(_ chatId: Int64, in list: ChatListKind, withFolders: Bool = true) -> ChatListMenuChat? {
        let store = account.store
        guard let chat = store.chats[chatId] else { return nil }
        let info = chatMenu.describe(chat)
        var menuChat = ChatListMenuChat(kind: info.kind)
        menuChat.pinned = store.isPinned(chatId, in: list)
        menuChat.muted = chat.muted
        menuChat.unread = chat.unreadCount > 0 || chat.unreadMentionCount > 0
        menuChat.markedUnread = chat.raw.bool("is_marked_as_unread")
        menuChat.archived = store.list(.archive).contains(chatId)
        menuChat.isPublic = info.isPublic
        if case let .folder(id) = list { menuChat.folder = id }
        for folder in withFolders ? store.folders : [] {
            let ids = store.list(.folder(folder.id))
            let included = ids.contains(chatId)
            // TDLib does not say why a chat is in a folder; one with a single chat may not lose it.
            menuChat.folders.append((folder.id, folder.title, included, !included || ids.count > 1))
        }
        return menuChat
    }

    // MARK: - The row menu

    /// Opens the row menu for a chat row ("c<id>") or the Archived Chats row at `point`.
    /// A community's row: "ungroup" or "view".
    public var onCommunity: ((Int64, String) -> Void)?

    public func open(row key: String, at point: CGPoint, in bounds: CGSize) {
        if key == ChatListLibrary.archiveKey {
            let items = ChatListMenuModel.archiveItems(collapsed: archiveCollapsed)
            present(items, at: point, in: bounds) { [weak self] picked in
                if picked == "archiveSettings" { self?.onArchiveSettings?() } else { self?.setArchiveCollapsed(picked == "collapse") }
            }
            return
        }
        if let id = ChatListLibrary.communityId(.string(key)) {
            present([MenuItem("ungroup", "ChatList.Ungroup", "Ungroup", icon: "menu_expand"), .separator, MenuItem("view", "CommunityView.Title", "Community", icon: "menu_open_with")], at: point, in: bounds) { [weak self] in self?.onCommunity?(id, $0) }
            return
        }
        guard let chatId = ChatListLibrary.chatId(.string(key)) else { return }
        open(chat: chatId, at: point, in: bounds)
    }

    public func open(chat chatId: Int64, at point: CGPoint, in bounds: CGSize) {
        let list = self.list()
        guard let chat = describe(chatId, in: list) else { return }
        chatMenu.loadSounds()
        let items = ChatListMenuModel.items(chat)
        present(changeItems?(chatId, items) ?? items, at: point, in: bounds, submenu: { [weak self] item in
            switch item.id {
            case "mute": return self?.chatMenu.muteSubmenu(ChatListMenuModel.muteItems(), chatId: chatId)
            case "unmute": return self?.chatMenu.unmuteSubmenu(chatId: chatId)
            default: return nil
            }
        }) { [weak self] picked in
            if self?.pickItem?(chatId, picked) == true { return }
            self?.pick(picked, chat: chat, chatId: chatId, list: list, at: point, in: bounds)
        }
    }

    func present(_ items: [MenuItem], at point: CGPoint, in bounds: CGSize, submenu: ((MenuItem) -> MenuSubmenu?)? = nil, pick: @escaping (String) -> Void) {
        menu.open(items, at: point, in: bounds, title: { [weak self] in self?.title($0) ?? $0.fallback }, submenu: submenu, pick: pick)
        onMenu?(items)
    }

    func pick(_ item: String, chat: ChatListMenuChat, chatId: Int64, list: ChatListKind, at point: CGPoint, in bounds: CGSize) {
        switch item {
        case "pin", "unpin": setPinned(chatId, item == "pin", in: list)
        case "mute":
            menu.openInPlace(chatMenu.muteSubmenu(ChatListMenuModel.muteItems(), chatId: chatId), at: point, alignRight: false, in: bounds, opened: onMenu)
        case "unmute": chatMenu.setMute(chatId, seconds: 0)
        case "markRead": markRead(chatId)
        case "markUnread": markUnread(chatId)
        case "archive", "unarchive": setArchived(chatId, item == "archive")
        case "folders":
            present(ChatListMenuModel.folderItems(chat), at: point, in: bounds) { [weak self] picked in
                guard let self, picked.hasPrefix("folder"), let id = Int64(picked.dropFirst("folder".count)) else { return }
                self.folders.toggle(chatId, in: id) { [weak self] result in self?.report(result) }
            }
        case "removeFromFolder":
            if let folder = chat.folder { folders.remove(chatId, from: folder) { [weak self] result in self?.report(result) } }
        case "clear", "delete", "leave":
            guard let summary = account.store.chats[chatId] else { return }
            let info = chatMenu.describe(summary)
            if item == "clear" { chatMenu.confirmClear(info, chatId: chatId, at: point, in: bounds) }
            else { chatMenu.confirmRemove(info, chatId: chatId, at: point, in: bounds) }
        default: NotHere.tell("chat list menu \(item)")
        }
    }

    public func report(_ result: ChatFolderService.ChangeResult) {
        switch result {
        case .includeLimitReached: notice(strings("ChatList.Filter.IncludeLimitReached", fallback: "Sorry, you can only add up to 100 individual chats. Try using chat types."))
        case .excludeLimitReached: notice(strings("ChatList.Filter.ExcludeLimitReachedNew", fallback: "Sorry, you can only exclude up to %d chats.").replacingOccurrences(of: "%d", with: "\(folders.chatLimit)"))
        case .wouldBeEmpty: notice(strings("ChatList.Filter.ErrorEmpty", fallback: "Please add some chats or chat types to the folder."))
        case .failed: notice(strings("UnknownError", fallback: "An error occurred."))
        case .done: break
        }
    }

    func notice(_ text: String) {
        if let onNotice { onNotice(text) } else { log(text) }
    }

    // MARK: - Changes

    /// Demo mode: an update as TDLib would send it.
    func demo(_ update: TDObject) { account.client.onUpdate?(update) }

    func request(_ what: String, _ object: TDObject, onError: ((TDError) -> Void)? = nil) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do { _ = try await self.send(object) } catch {
                if let error = error as? TDError, let onError { onError(error) } else { self.log("chat list \(what): \(error)"); self.account.client.tell(error) }
            }
        }
    }

    func demoPosition(_ chatId: Int64, _ list: ChatListKind, order: Int64, pinned: Bool) {
        demo(TDObject("updateChatPosition", ["chat_id": chatId, "position": ["@type": "chatPosition", "list": list.td, "order": String(order), "is_pinned": pinned]]))
    }

    /// Demo mode: an order that puts an unpinned chat among the others by its last message's date.
    func demoOrder(_ chatId: Int64, in list: ChatListKind) -> Int64 {
        let store = account.store
        func date(_ id: Int64) -> Int64 { store.chats[id]?.lastMessage?.int("date") ?? 0 }
        let rest = store.list(list).filter { $0 != chatId && !store.isPinned($0, in: list) }
        if let below = rest.first(where: { date($0) <= date(chatId) }) { return store.order(below, in: list) + 1 }
        return max(1, (rest.last.map { store.order($0, in: list) } ?? 1_000) - 1)
    }

    public func setPinned(_ chatId: Int64, _ pinned: Bool, in list: ChatListKind) {
        guard loadsFromServer else {
            let store = account.store
            let pinnedIds = store.list(list).filter { store.isPinned($0, in: list) }
            if pinned {
                let order = [chatId] + pinnedIds
                for (index, id) in order.enumerated() { demoPosition(id, list, order: 50_000_000 + Int64(order.count - index) * 1000, pinned: true) }
            } else {
                demoPosition(chatId, list, order: demoOrder(chatId, in: list), pinned: false)
            }
            log("chat list: toggleChatIsPinned \(chatId) \(pinned) (demo: nothing sent)")
            return
        }
        request("pin", TDObject("toggleChatIsPinned", ["chat_list": list.td, "chat_id": chatId, "is_pinned": pinned])) { [weak self] error in
            guard let self else { return }
            if error.message.contains("PINNED") || error.code == 400 {
                self.notice(self.strings("ChatList.Context.PinErrorNew2", fallback: "You can only pin 5 chats in the main list."))
            } else {
                self.log("chat list pin: \(error)")
                self.account.client.tell(error)
            }
        }
    }

    public func setArchived(_ chatId: Int64, _ archived: Bool) {
        guard loadsFromServer else {
            let from: ChatListKind = archived ? .main : .archive, to: ChatListKind = archived ? .archive : .main
            demoPosition(chatId, to, order: account.store.order(chatId, in: from), pinned: false)
            demoPosition(chatId, from, order: 0, pinned: false)
            folders.demoCounts()
            log("chat list: addChatToList \(chatId) \(archived ? "archive" : "main") (demo: nothing sent)")
            return
        }
        request("archive", TDObject("addChatToList", ["chat_id": chatId, "chat_list": ["@type": archived ? "chatListArchive" : "chatListMain"]]))
    }

    /// Mark as Read: the chat read to its last message, mentions and reactions too, and the unread mark off.
    public func markRead(_ chatId: Int64) {
        guard let chat = account.store.chats[chatId] else { return }
        guard loadsFromServer else {
            folders.demoRead(chatId)
            folders.demoCounts()
            log("chat list: viewMessages / toggleChatIsMarkedAsUnread \(chatId) read (demo: nothing sent)")
            return
        }
        if chat.raw.bool("is_marked_as_unread") {
            request("mark read", TDObject("toggleChatIsMarkedAsUnread", ["chat_id": chatId, "is_marked_as_unread": false]))
        }
        if chat.unreadCount > 0, let last = chat.lastMessage?.int("id") {
            request("mark read", TDObject("viewMessages", ["chat_id": chatId, "message_ids": [last], "source": ["@type": "messageSourceChatList"], "force_read": true]))
        }
        if chat.unreadMentionCount > 0 { request("mark read", TDObject("readAllChatMentions", ["chat_id": chatId])) }
        if (chat.raw.int("unread_reaction_count") ?? 0) > 0 { request("mark read", TDObject("readAllChatReactions", ["chat_id": chatId])) }
    }

    public func markUnread(_ chatId: Int64) {
        guard loadsFromServer else {
            demo(TDObject("updateChatIsMarkedAsUnread", ["chat_id": chatId, "is_marked_as_unread": true]))
            folders.demoCounts()
            log("chat list: toggleChatIsMarkedAsUnread \(chatId) true (demo: nothing sent)")
            return
        }
        request("mark unread", TDObject("toggleChatIsMarkedAsUnread", ["chat_id": chatId, "is_marked_as_unread": true]))
    }

    /// A pinned chat dragged from `from` to `to` among the pinned rows: setPinnedChats with the new order.
    public func reorderPinned(from: Int, to: Int) {
        let store = account.store
        let list = self.list()
        var pinned = store.list(list).filter { store.isPinned($0, in: list) }
        guard pinned.indices.contains(from), pinned.indices.contains(to), from != to else { return }
        let moved = pinned.remove(at: from)
        pinned.insert(moved, at: to)
        guard loadsFromServer else {
            for (index, id) in pinned.enumerated() { demoPosition(id, list, order: 50_000_000 + Int64(pinned.count - index) * 1000, pinned: true) }
            log("chat list: setPinnedChats \(pinned) (demo: nothing sent)")
            return
        }
        request("reorder", TDObject("setPinnedChats", ["chat_list": list.td, "chat_ids": pinned]))
    }

    /// Mutes a chat for `seconds` (`Int32.max`: forever) or unmutes it (0), as the chat menu does.
    public func setMute(_ chatId: Int64, seconds: Int) { chatMenu.setMute(chatId, seconds: seconds) }

    public func setArchiveCollapsed(_ collapsed: Bool) {
        guard collapsed != archiveCollapsed else { return }
        archiveCollapsed = collapsed
        onArchiveCollapsed?(collapsed)
    }

    // MARK: - Swipes

    /// A swipe action's record for `.reveal` (swipeOption: the Mac's revealAction colours, title inside the pill).
    /// Every row of the list has the same few, so they are kept until the colours or the language change.
    func swipeOption(_ id: String) -> Value {
        if swipeLanguage != strings.language { swipeOptions = [:]; swipeLanguage = strings.language }
        if let known = swipeOptions[id] { return known }
        let made = makeSwipeOption(id)
        swipeOptions[id] = made
        return made
    }
    private func makeSwipeOption(_ id: String) -> Value {
        let (key, fallback, colors): (String, String, String)
        switch id {
        case "pin": (key, fallback, colors) = ("ChatList.Swiping.Pin", "Pin", "constructive")
        case "unpin": (key, fallback, colors) = ("ChatList.Swiping.Unpin", "Unpin", "constructive")
        case "mute": (key, fallback, colors) = ("ChatList.Swiping.Mute", "Mute", "neutral2")
        case "unmute": (key, fallback, colors) = ("ChatList.Swiping.Unmute", "Unmute", "neutral2")
        case "delete": (key, fallback, colors) = ("ChatList.Swiping.Delete", "Delete", "destructive")
        case "archive": (key, fallback, colors) = ("ChatList.Swiping.Archive", "Archive", "inactive")
        case "unarchive": (key, fallback, colors) = ("ChatList.Swiping.Unarchive", "Unarchive", "inactive")
        case "unread": (key, fallback, colors) = ("ChatList.Swiping.Unread", "Unread", "accent")
        case "read": (key, fallback, colors) = ("ChatList.Swiping.Read", "Read", "inactive")
        default: (key, fallback, colors) = ("ChatList.RevealAction.Collapse", "Collapse", "inactive")
        }
        let foreground = id == "read" ? "neutral1" : colors
        return .record([
            "id": .string(id), "title": .string(strings(key, fallback: fallback)),
            "color": .string(palette["revealAction_\(colors)_background"].hex),
            "iconColor": .string(palette["revealAction_\(foreground)_foreground"].hex),
            "textColor": .string(palette["grayText"].hex),
            "destructive": .bool(id == "delete"), "fill": .bool(id == "archive" || id == "unarchive"),
            "closeOnUpdate": .bool(id == "read" || id == "unread"), "animationGroup": .string(id),
        ])
    }

    /// The swipe records of a chat row in `list`.
    public func swipes(_ chatId: Int64, in list: ChatListKind) -> (leading: Value, trailing: Value) {
        guard let chat = describe(chatId, in: list, withFolders: false) else { return (.list([]), .list([])) }
        let ids = ChatListMenuModel.swipes(chat, allChats: list == .main || list == .archive)
        return (.list(ids.leading.map(swipeOption)), .list(ids.trailing.map(swipeOption)))
    }

    /// The Archived Chats row's swipe: Collapse (none once collapsed).
    public var archiveSwipes: (leading: Value, trailing: Value) {
        archiveCollapsed ? (.list([]), .list([])) : (.list([]), .list([swipeOption("collapse")]))
    }

    /// `chatListChrome.swipe(rowId, action)`.
    public func swipe(_ key: String, _ action: String, at point: CGPoint, in bounds: CGSize) {
        if key == ChatListLibrary.archiveKey { if action == "collapse" { setArchiveCollapsed(true) }; return }
        guard let chatId = ChatListLibrary.chatId(.string(key)) else { return }
        let list = self.list()
        switch action {
        case "pin", "unpin": setPinned(chatId, action == "pin", in: list)
        case "mute": chatMenu.setMute(chatId, seconds: Int(Int32.max))
        case "unmute": chatMenu.setMute(chatId, seconds: 0)
        case "read": markRead(chatId)
        case "unread": markUnread(chatId)
        case "archive", "unarchive": setArchived(chatId, action == "archive")
        case "delete":
            guard let chat = describe(chatId, in: list) else { return }
            pick(ChatListMenuModel.items(chat).contains { $0.id == "leave" } ? "leave" : "delete", chat: chat, chatId: chatId, list: list, at: point, in: bounds)
        default: break
        }
    }
}

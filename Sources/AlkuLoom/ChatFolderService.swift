import AlkuCore
import Foundation
import TDClient

/// The user's chat folders' definitions and every change to them: TDLib's getChatFolder for reading, and
/// createChatFolder / editChatFolder / deleteChatFolder / reorderChatFolders / readChatList for changes. With
/// `loadsFromServer` off (demo mode) nothing is sent: the definitions live here, and each change comes back
/// through the account as the updates TDLib would send (updateChatFolders and the chats' folder positions).
public final class ChatFolderService {
    let account: Account
    /// Whether changes go to TDLib (off in demo mode).
    public var loadsFromServer = true
    /// Where failures (and, in demo mode, what would have been sent) are reported.
    public var log: (String) -> Void = { FileHandle.standardError.write(Data("alkugram: \($0)\n".utf8)) }
    /// How requests reach TDLib (tests replace it).
    var send: (TDObject) async throws -> TDObject
    /// Definitions read so far (and, in demo mode, the only copy).
    public private(set) var rules: [Int64: ChatFolderRules] = [:]
    /// Demo mode: the next new folder's id.
    private var nextDemoId: Int64 = 100

    public init(account: Account) {
        self.account = account
        let client = account.client
        send = { try await client.request($0) }
    }

    /// The account's limits (`chat_folder_chosen_chat_count_max`; Premium raises it).
    public var chatLimit: Int {
        let store = account.store
        let premium = store.myId.flatMap { store.users[$0]?.isPremium } ?? false
        if let value = store.options["chat_folder_chosen_chat_count_max"] as? Int64 { return Int(value) }
        return premium ? 200 : 100
    }

    public var folderLimit: Int {
        let store = account.store
        let premium = store.myId.flatMap { store.users[$0]?.isPremium } ?? false
        return Int((store.options["chat_folder_count_max"] as? Int64) ?? (premium ? 30 : 10))
    }

    // MARK: Facts

    /// What the folder rules see of a chat, from the store.
    public func facts(_ chatId: Int64) -> ChatFolderFacts {
        let store = account.store
        guard let chat = store.chats[chatId] else { return ChatFolderFacts(kind: .nonContact) }
        let type = chat.raw.object("type")
        let kind: ChatFolderFacts.Kind
        switch type?.type {
        case "chatTypeBasicGroup": kind = .group
        case "chatTypeSupergroup": kind = type?.bool("is_channel") == true ? .channel : .group
        default:
            let user = (type?.int("user_id") ?? chat.userId).flatMap { store.users[$0] }
            if user?.type == "userTypeBot" { kind = .bot }
            else if user?.raw.bool("is_contact") == true || chatId == store.myId { kind = .contact }
            else { kind = .nonContact }
        }
        let unread = chat.unreadCount > 0 || chat.unreadMentionCount > 0 || chat.raw.bool("is_marked_as_unread")
        let archived = store.list(.archive).contains(chatId)
        return ChatFolderFacts(kind: kind, muted: chat.muted, unread: unread, archived: archived)
    }

    // MARK: Reading

    /// The folder's definition: getChatFolder (a read), or the demo copy.
    @MainActor public func folder(_ id: Int64) async -> ChatFolderRules? {
        guard loadsFromServer else { return demoRules(id) }
        if ProcessInfo.processInfo.environment["ALKUGRAM_DEBUG_FOLDERS"] != nil { log("getChatFolder \(id)…") }
        do {
            let folder = try await send(TDObject("getChatFolder", ["chat_folder_id": id]))
            let parsed = ChatFolderRules(folder)
            rules[id] = parsed
            return parsed
        } catch {
            log("getChatFolder \(id): \(error)")
            return rules[id]
        }
    }

    /// Demo mode's definitions start from the invented folders: their chats included by id.
    func demoRules(_ id: Int64) -> ChatFolderRules? {
        if let known = rules[id] { return known }
        guard let info = account.store.folders.first(where: { $0.id == id }) else { return nil }
        var made = ChatFolderRules(title: info.title, icon: info.icon)
        made.included = account.store.list(.folder(id)).reversed()
        made.pinned = made.included.filter { account.store.isPinned($0, in: .folder(id)) }
        made.included.removeAll { made.pinned.contains($0) }
        rules[id] = made
        return made
    }

    // MARK: Changes

    /// Saves a folder: editChatFolder for `id`, createChatFolder without one. Returns the folder's id.
    @discardableResult
    @MainActor public func save(_ folder: ChatFolderRules, id: Int64?) async throws -> Int64 {
        guard loadsFromServer else {
            let folderId: Int64
            if let id { folderId = id } else { folderId = nextDemoId; nextDemoId += 1 }
            for known in account.store.folders.map(\.id) where rules[known] == nil { _ = demoRules(known) }
            rules[folderId] = folder
            var order = account.store.folders.map(\.id)
            if !order.contains(folderId) { order.append(folderId) }
            demoPublish(order: order)
            log("folders: \(id == nil ? "createChatFolder" : "editChatFolder \(folderId)") \"\(folder.title)\" (demo: nothing sent)")
            return folderId
        }
        if let id {
            _ = try await send(TDObject("editChatFolder", ["chat_folder_id": id, "folder": folder.td]))
            rules[id] = folder
            return id
        }
        let info = try await send(TDObject("createChatFolder", ["folder": folder.td]))
        let newId = info.int("id") ?? 0
        rules[newId] = folder
        return newId
    }

    /// Whether the chat list shows the folders' colour tags, and turning that on or off (Premium).
    public var showsTags: Bool { account.store.latest["updateChatFolders"]?.bool("are_tags_enabled") ?? false }
    public func setTags(_ on: Bool) {
        guard loadsFromServer else {
            demoTags = on
            demoPublish(order: account.store.folders.map(\.id))
            return
        }
        perform(TDObject("toggleChatFolderTags", ["are_tags_enabled": on]))
    }
    private var demoTags: Bool?

    /// The number of a folder's colour tag, nil without one.
    public func color(_ id: Int64) -> Int? {
        account.store.latest["updateChatFolders"]?.objects("chat_folders").first { $0.int("id") == id }?.int("color_id").flatMap { $0 < 0 ? nil : Int($0) }
    }
    public func isShared(_ id: Int64) -> Bool {
        account.store.latest["updateChatFolders"]?.objects("chat_folders").first { $0.int("id") == id }?.bool("is_shareable") ?? false
    }

    /// Demo mode: a folder became shared (its first link).
    public func demoShared(_ id: Int64) {
        guard !loadsFromServer, var folder = demoRules(id) else { return }
        folder.isShareable = true
        rules[id] = folder
        demoPublish(order: account.store.folders.map(\.id))
    }

    /// Deletes a folder, leaving these of a shared folder's chats (deleteChatFolder).
    public func delete(_ id: Int64, leaving chats: [Int64] = []) {
        guard loadsFromServer else {
            for known in account.store.folders.map(\.id) where rules[known] == nil { _ = demoRules(known) }
            rules[id] = nil
            demoPublish(order: account.store.folders.map(\.id).filter { $0 != id }, removed: [id])
            log("folders: deleteChatFolder \(id) (demo: nothing sent)")
            return
        }
        perform(TDObject("deleteChatFolder", ["chat_folder_id": id, "leave_chat_ids": chats])) { [weak self] in self?.rules[id] = nil }
    }

    /// Puts the folders in this order, with All Chats at `mainPosition` (reorderChatFolders).
    public func reorder(_ ids: [Int64], mainPosition: Int) {
        guard loadsFromServer else {
            demoPublish(order: ids, mainPosition: mainPosition)
            log("folders: reorderChatFolders \(ids) main at \(mainPosition) (demo: nothing sent)")
            return
        }
        perform(TDObject("reorderChatFolders", ["chat_folder_ids": ids, "main_chat_list_position": mainPosition]))
    }

    /// Moves the item at `from` to `to` in the folders' order as the strip and the column show it (All Chats among
    /// them at `mainListPosition`).
    public func move(from: Int, to: Int) {
        let store = account.store
        var order: [Int64?] = store.folders.map(\.id)
        order.insert(nil, at: min(max(0, store.mainListPosition), order.count))
        guard order.indices.contains(from), order.indices.contains(to), from != to else { return }
        let item = order.remove(at: from)
        order.insert(item, at: to)
        // Without Premium All Chats stays first (TDLib refuses another main_chat_list_position).
        let premium = store.myId.flatMap { store.users[$0]?.isPremium } ?? false
        let main = premium ? (order.firstIndex(where: { $0 == nil }) ?? 0) : 0
        reorder(order.compactMap { $0 }, mainPosition: main)
    }

    public enum ChangeResult: Equatable { case done, includeLimitReached, excludeLimitReached, wouldBeEmpty, failed }

    /// Edits folder `id` with `change` (read first, then editChatFolder).
    public func change(_ id: Int64, _ change: @escaping (ChatFolderRules) -> ChatFolderRules.ToggleResult,
                       done: ((ChangeResult) -> Void)? = nil) {
        Task { @MainActor [weak self] in
            guard let self, let current = await self.folder(id) else { done?(.failed); return }
            switch change(current) {
            case let .updated(updated):
                do { try await self.save(updated, id: id); done?(.done) } catch { self.log("editChatFolder \(id): \(error)"); self.account.client.tell(error); done?(.failed) }
            case .includeLimitReached: done?(.includeLimitReached)
            case .excludeLimitReached: done?(.excludeLimitReached)
            case .wouldBeEmpty: done?(.wouldBeEmpty)
            }
        }
    }

    /// "Add to folder ▸ folder" for a chat.
    public func toggle(_ chatId: Int64, in folderId: Int64, done: ((ChangeResult) -> Void)? = nil) {
        let facts = self.facts(chatId), limit = chatLimit
        change(folderId, { $0.toggling(chatId, facts, limit: limit) }, done: done)
    }

    /// "Remove from folder" in an open folder.
    public func remove(_ chatId: Int64, from folderId: Int64, done: ((ChangeResult) -> Void)? = nil) {
        let limit = chatLimit
        change(folderId, { $0.removing(chatId, limit: limit) }, done: done)
    }

    /// Adds chats to a folder (the folder menu's Add Chats).
    public func add(_ chatIds: [Int64], to folderId: Int64, done: ((ChangeResult) -> Void)? = nil) {
        let limit = chatLimit
        change(folderId, { current in
            var rules = current
            for id in chatIds where !rules.included.contains(id) && !rules.pinned.contains(id) {
                guard rules.included.count + rules.pinned.count < limit else { return .includeLimitReached }
                rules.excluded.removeAll { $0 == id }
                rules.included.append(id)
            }
            return .updated(rules)
        }, done: done)
    }

    /// Marks every chat of a list read (readChatList).
    public func markRead(_ list: ChatListKind) {
        guard loadsFromServer else {
            for id in account.store.list(list) { demoRead(id) }
            log("folders: readChatList (demo: nothing sent)")
            return
        }
        perform(TDObject("readChatList", ["chat_list": list.td]))
    }

    /// Mutes or unmutes every chat the folder includes by id (the folder menu's Mute All).
    public func muteAll(_ folderId: Int64, muted: Bool, setMute: @escaping (Int64, Int) -> Void) {
        Task { @MainActor [weak self] in
            guard let self, let folder = await self.folder(folderId) else { return }
            for id in folder.pinned + folder.included { setMute(id, muted ? Int(Int32.max) : 0) }
        }
    }

    func perform(_ request: TDObject, then done: (() -> Void)? = nil) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await self.send(request)
                done?()
            } catch {
                self.log("\(request.type): \(error)")
                self.account.client.tell(error)
            }
        }
    }

    // MARK: Demo mode

    /// Demo mode: what TDLib would send after a folder change, through the account like any update.
    func demoPublish(order: [Int64], mainPosition: Int? = nil, removed: [Int64] = []) {
        let store = account.store
        for id in order { _ = demoRules(id) } // from the chats it has now, before they are counted again
        let infos = order.compactMap { id -> [String: Any]? in
            if let known = rules[id] { return known.info(id: id) }
            return store.folders.first { $0.id == id }.map { ChatFolderRules(title: $0.title, icon: $0.icon).info(id: id) }
        }
        account.client.onUpdate?(TDObject("updateChatFolders", ["chat_folders": infos, "main_chat_list_position": mainPosition ?? store.mainListPosition,
                                                              "are_tags_enabled": demoTags ?? showsTags]))
        let main = store.list(.main), archive = store.list(.archive)
        for id in order + removed {
            let folder = rules[id]
            for chatId in Set(main + archive + store.list(.folder(id))) {
                let shown = folder?.contains(chatId, facts(chatId)) ?? false
                let order = shown ? Int64(1_000_000 - (main.firstIndex(of: chatId) ?? archive.firstIndex(of: chatId).map { $0 + 500 } ?? 999)) : 0
                let pinned = folder?.pinned.contains(chatId) ?? false
                let current = store.list(.folder(id)).contains(chatId)
                guard shown != current || pinned != store.isPinned(chatId, in: .folder(id)) else { continue }
                account.client.onUpdate?(TDObject("updateChatPosition", ["chat_id": chatId, "position": [
                    "@type": "chatPosition", "list": ["@type": "chatListFolder", "chat_folder_id": id],
                    "order": String(pinned ? order + 2_000_000 : order), "is_pinned": pinned]]))
            }
        }
        demoCounts()
    }

    /// Demo mode: the lists' unread counts as TDLib would count them.
    func demoCounts() {
        let store = account.store
        var lists: [ChatListKind] = [.main, .archive]
        lists += store.folders.map { .folder($0.id) }
        for list in lists {
            let ids = store.list(list)
            let unread = ids.filter { id in store.chats[id].map { $0.unreadCount > 0 || $0.raw.bool("is_marked_as_unread") } ?? false }
            let unmuted = unread.filter { !(store.chats[$0]?.muted ?? false) }
            account.client.onUpdate?(TDObject("updateUnreadChatCount", ["chat_list": list.td, "total_count": ids.count,
                                                                       "unread_count": unread.count, "unread_unmuted_count": unmuted.count]))
        }
    }

    /// Demo mode: a chat read up to its last message.
    func demoRead(_ chatId: Int64) {
        guard let chat = account.store.chats[chatId] else { return }
        let last = chat.lastMessage?.int("id") ?? chat.lastReadInboxId
        if chat.unreadCount > 0 {
            account.client.onUpdate?(TDObject("updateChatReadInbox", ["chat_id": chatId, "last_read_inbox_message_id": last, "unread_count": 0]))
        }
        if chat.unreadMentionCount > 0 {
            account.client.onUpdate?(TDObject("updateChatUnreadMentionCount", ["chat_id": chatId, "unread_mention_count": 0]))
        }
        if chat.raw.bool("is_marked_as_unread") {
            account.client.onUpdate?(TDObject("updateChatIsMarkedAsUnread", ["chat_id": chatId, "is_marked_as_unread": false]))
        }
    }
}

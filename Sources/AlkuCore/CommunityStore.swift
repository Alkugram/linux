import Foundation
import TDClient

/// Communities: groups, channels and bots gathered under one name (TDLib's updateCommunity, updateCommunityFullInfo and
/// the communities methods). Fed with every update by the host.
public final class CommunityStore {
    public struct Request: Equatable {
        public var chatId: Int64
        public var isHidden: Bool
        public var from: Int64
    }

    let account: Account
    public private(set) var communities: [Int64: TDObject] = [:]
    public private(set) var full: [Int64: TDObject] = [:]
    /// The community of a group or channel, by supergroup id, and of a bot, by user id.
    public private(set) var ofSupergroup: [Int64: Int64] = [:]
    public private(set) var ofUser: [Int64: Int64] = [:]
    public private(set) var requests: [Int64: [Request]] = [:]
    private var next: [Int64: String] = [:]
    public private(set) var admins: [Int64: [Admin]] = [:]
    public private(set) var banned: [Int64: [Banned]] = [:]
    private var bannedCount: [Int64: Int] = [:]

    public struct Rights: Equatable {
        public var changeInfo: Bool, editChats: Bool, promote: Bool, ban: Bool
        public init(changeInfo: Bool, editChats: Bool, promote: Bool, ban: Bool) {
            self.changeInfo = changeInfo
            self.editChats = editChats
            self.promote = promote
            self.ban = ban
        }
        /// What a new administrator starts with (the Mac's allCommunity, without choosing other administrators).
        public static let all = Rights(changeInfo: true, editChats: true, promote: false, ban: true)
    }
    public struct Admin: Equatable {
        public var user: Int64, isCreator: Bool, canBeEdited: Bool, rights: Rights
    }
    public struct Banned: Equatable { public var member: Int64, by: Int64 }
    public var onChange: (() -> Void)?

    public init(account: Account) { self.account = account }

    public func apply(_ update: TDObject) {
        switch update.type {
        case "updateCommunity":
            guard let community = update.object("community"), let id = community.int("id") else { return }
            communities[id] = community
            // Its chats, to put them into one row.
            if isFolded(id), full[id] == nil, asked.insert(id).inserted { Task { @MainActor [weak self] in try? await self?.load(id) } }
        case "updateCommunityFullInfo":
            guard let id = update.int("community_id") else { return }
            full[id] = update.object("community_full_info")
        case "updateSupergroupFullInfo":
            guard let id = update.int("supergroup_id") else { return }
            ofSupergroup[id] = update.object("supergroup_full_info")?.int("community_id") ?? 0
        case "updateUserFullInfo":
            guard let id = update.int("user_id") else { return }
            ofUser[id] = update.object("user_full_info")?.int("community_id") ?? 0
        case "updateChatLastMessage", "updateChatReadInbox", "updateChatNotificationSettings", "updateSupergroup":
            guard !full.isEmpty else { return }
        default: return
        }
        onChange?()
    }

    private var asked: Set<Int64> = []

    /// Whether a community's chats stand in one row of the chat list.
    public func isFolded(_ id: Int64) -> Bool {
        guard let community = communities[id], community.bool("are_chats_collapsed"), community.bool("have_access") else { return false }
        return !["communityMemberStatusLeft", "communityMemberStatusBanned"].contains(community.object("status")?.type)
    }

    /// The communities in one row each, with their chats.
    public var folded: [Int64: Set<Int64>] {
        communities.keys.reduce(into: [:]) { result, id in
            let chats = isFolded(id) ? Set(self.chats(id).map(\.chatId)) : []
            if !chats.isEmpty { result[id] = chats }
        }
    }

    /// Asks which communities there are: updateCommunity tells about each.
    @MainActor public func loadJoined() async -> [Int64] {
        ((try? await account.client.request(TDObject("getJoinedCommunities")))?.ids("community_ids") ?? [])
    }

    /// A chat's community, once its full info is known (`learn`).
    public func community(of chatId: Int64) -> Int64? {
        guard let type = account.store.chats[chatId]?.raw.object("type") else { return nil }
        let id = type.int("supergroup_id").flatMap { ofSupergroup[$0] } ?? type.int("user_id").flatMap { ofUser[$0] } ?? full.keys.first { chats($0).contains { $0.chatId == chatId } }
        return id == 0 ? nil : id
    }

    /// Whether it is known that a group or channel belongs to a community or to none.
    public func isKnown(_ chatId: Int64) -> Bool {
        account.store.chats[chatId]?.raw.object("type")?.int("supergroup_id").map { ofSupergroup[$0] != nil } ?? false
    }

    /// Asks a chat's full info, a read, unless it is known.
    @MainActor public func learn(_ chatId: Int64) async {
        guard let type = account.store.chats[chatId]?.raw.object("type") else { return }
        if let id = type.int("supergroup_id"), ofSupergroup[id] == nil, let info = await account.fullInfo(chatId) {
            ofSupergroup[id] = info.int("community_id") ?? 0
        } else if let id = type.int("user_id"), account.store.users[id]?.type == "userTypeBot", ofUser[id] == nil, let info = await account.fullInfo(chatId) {
            ofUser[id] = info.int("community_id") ?? 0
        }
    }

    // MARK: Rights

    private func right(_ id: Int64, _ name: String) -> Bool {
        guard let status = communities[id]?.object("status") else { return false }
        return status.type == "communityMemberStatusCreator" || (status.type == "communityMemberStatusAdministrator" && status.object("rights")?.bool(name) == true)
    }

    public func isCreator(_ id: Int64) -> Bool { communities[id]?.object("status")?.type == "communityMemberStatusCreator" }
    public func isAdmin(_ id: Int64) -> Bool { isCreator(id) || communities[id]?.object("status")?.type == "communityMemberStatusAdministrator" }
    public func canPromote(_ id: Int64) -> Bool { right(id, "can_promote_members") }
    public func canBan(_ id: Int64) -> Bool { right(id, "can_ban_members") }
    public func canEditChats(_ id: Int64) -> Bool { right(id, "can_edit_chat_list") }
    public func canRename(_ id: Int64) -> Bool { right(id, "can_change_info") }
    /// Members may add their chats at once, or propose them.
    public func canAdd(_ id: Int64) -> Bool { canEditChats(id) || communities[id]?.object("permissions")?.bool("can_edit_chat_list") == true }

    public struct Link: Equatable {
        public var chatId: Int64
        public var canViewHistory: Bool
        public var isHidden: Bool
    }

    public func chats(_ id: Int64) -> [Link] {
        (full[id]?.objects("chats") ?? []).map { Link(chatId: $0.int("chat_id") ?? 0, canViewHistory: $0.bool("can_view_history"), isHidden: $0.bool("is_hidden")) }
    }

    // MARK: Requests to TDLib

    @MainActor public func load(_ id: Int64) async throws {
        full[id] = try await account.client.request(TDObject("getCommunityFullInfo", ["community_id": id]))
        onChange?()
    }

    @MainActor private func send(_ type: String, _ fields: [String: Any]) async throws { _ = try await account.client.request(TDObject(type, fields)) }

    @MainActor public func setCollapsed(_ id: Int64, _ on: Bool) async throws { try await send("toggleCommunityAreChatsCollapsed", ["community_id": id, "are_chats_collapsed": on]) }
    @MainActor public func rename(_ id: Int64, _ name: String) async throws { try await send("setCommunityName", ["community_id": id, "name": name]) }

    /// Adds a chat, or changes whether only administrators see it. An error "COMMUNITY_REQUEST_CREATED" means that the
    /// administrators were asked.
    @MainActor public func add(_ id: Int64, chat: Int64, hidden: Bool) async throws {
        try await send("addCommunityChat", ["community_id": id, "chat_id": chat, "is_hidden": hidden])
        try? await load(id)
    }

    @MainActor public func remove(_ id: Int64, chat: Int64) async throws {
        try await send("removeCommunityChat", ["community_id": id, "chat_id": chat])
        try? await load(id)
    }

    @MainActor public func create(_ name: String, chat: Int64, hidden: Bool) async throws -> Int64 {
        let id = try await account.client.request(TDObject("createCommunity", ["name": name, "chat_id": chat, "is_chat_hidden": hidden])).int("id") ?? 0
        if let group = account.store.chats[chat]?.raw.object("type")?.int("supergroup_id") { ofSupergroup[group] = id }
        return id
    }

    // MARK: Settings, administrators, bans

    @MainActor public func setPhoto(_ id: Int64, _ path: String) async throws { try await send("setCommunityPhoto", ["community_id": id, "photo": Account.chatPhoto(path)]) }
    /// Whether only administrators may add chats at once.
    @MainActor public func setAdminsOnly(_ id: Int64, _ on: Bool) async throws {
        try await send("setCommunityPermissions", ["community_id": id, "permissions": ["@type": "communityPermissions", "can_edit_chat_list": !on] as [String: Any]])
    }
    @MainActor public func delete(_ id: Int64) async throws { try await send("deleteCommunity", ["community_id": id]) }

    @MainActor public func loadAdmins(_ id: Int64) async throws {
        let list = try await account.client.request(TDObject("getCommunityAdministrators", ["community_id": id])).objects("administrators")
        admins[id] = list.map { admin in
            let status = admin.object("status"), isCreator = status?.type == "communityMemberStatusCreator", rights = status?.object("rights")
            func has(_ name: String) -> Bool { isCreator || rights?.bool(name) == true }
            return Admin(user: admin.int("user_id") ?? 0, isCreator: isCreator, canBeEdited: status?.bool("can_be_edited") == true,
                         rights: Rights(changeInfo: has("can_change_info"), editChats: has("can_edit_chat_list"), promote: has("can_promote_members"), ban: has("can_ban_members")))
        }
        onChange?()
    }

    /// nil takes the rights away.
    @MainActor public func setRights(_ id: Int64, _ user: Int64, _ rights: Rights?) async throws {
        try await send("setCommunityMemberAdministratorRights", ["community_id": id, "user_id": user, "rights": [
            "@type": "communityAdministratorRights", "can_manage_community": rights != nil, "can_change_info": rights?.changeInfo == true, "can_edit_chat_list": rights?.editChats == true,
            "can_promote_members": rights?.promote == true, "can_ban_members": rights?.ban == true,
        ] as [String: Any]])
        try? await loadAdmins(id)
        try? await load(id)
    }

    @MainActor public func loadBanned(_ id: Int64, more: Bool = false) async throws {
        let known = more ? banned[id] ?? [] : []
        if more, known.count >= bannedCount[id] ?? 0 { return }
        let page = try await account.client.request(TDObject("getCommunityBannedMembers", ["community_id": id, "query": "", "offset": known.count, "limit": 100]))
        bannedCount[id] = Int(page.int("total_count") ?? 0)
        let new = page.objects("members").map { Banned(member: $0.object("member_id")?.int("user_id") ?? $0.object("member_id")?.int("chat_id") ?? 0, by: $0.int("banned_by_user_id") ?? 0) }
        await account.loadUsers(new.flatMap { [$0.member, $0.by] }.filter { $0 > 0 && account.store.users[$0] == nil })
        banned[id] = known + new.filter { !known.contains($0) }
        onChange?()
    }

    @MainActor public func setBanned(_ id: Int64, _ member: Int64, _ on: Bool) async throws {
        try await send("toggleCommunityMemberIsBanned", ["community_id": id, "member_id": Account.sender(member), "is_banned": on])
        try? await loadBanned(id)
        try? await load(id)
    }

    @MainActor public func loadRequests(_ id: Int64, more: Bool = false) async throws {
        let offset = more ? next[id] ?? "" : ""
        if more, offset.isEmpty { return }
        let page = try await account.client.request(TDObject("getCommunityAddChatRequests", ["community_id": id, "offset": offset, "limit": 50]))
        next[id] = page.string("next_offset") ?? ""
        let known = more ? requests[id] ?? [] : []
        requests[id] = known + page.objects("requests").map { Request(chatId: $0.int("chat_id") ?? 0, isHidden: $0.bool("is_hidden"), from: $0.int("sender_user_id") ?? 0) }
            .filter { new in !known.contains { $0.chatId == new.chatId } }
        onChange?()
    }

    @MainActor public func answer(_ id: Int64, chat: Int64, approve: Bool) async throws {
        try await send("processCommunityAddChatRequest", ["community_id": id, "chat_id": chat, "approve": approve])
        requests[id]?.removeAll { $0.chatId == chat }
        try? await load(id)
    }

    @MainActor public func answerAll(_ id: Int64, approve: Bool) async throws {
        try await send("processCommunityAddChatRequests", ["community_id": id, "approve": approve])
        requests[id] = []
        try? await load(id)
    }
}

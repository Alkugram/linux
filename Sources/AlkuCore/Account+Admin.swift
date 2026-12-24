import Foundation
import TDClient

/// What the group and channel administration pages ask TDLib. One request each, so every page sends the same; they
/// throw TDLib's error for the page to show. Nothing here asks the user: the pages do, before calling.
extension Account {
    @MainActor private func ask(_ type: String, _ fields: [String: Any]) async throws -> TDObject { try await client.request(TDObject(type, fields)) }

    public func chatRights(_ chatId: Int64) -> ChatRights? { ChatRights(chatId, store) }

    /// Makes sure the store knows the group itself (its member status): TDLib sends it with the chat, a demo or a
    /// chat found by id may lack it.
    @MainActor public func loadGroup(_ chatId: Int64) async {
        guard let type = store.chats[chatId]?.raw.object("type"), chatRights(chatId) == nil else { return }
        if let id = type.int("supergroup_id"), type.type == "chatTypeSupergroup", let group = try? await ask("getSupergroup", ["supergroup_id": id]) {
            store.apply(TDObject("updateSupergroup", ["supergroup": group.fields]))
        } else if let id = type.int("basic_group_id"), type.type == "chatTypeBasicGroup", let group = try? await ask("getBasicGroup", ["basic_group_id": id]) {
            store.apply(TDObject("updateBasicGroup", ["basic_group": group.fields]))
        }
    }

    // MARK: The chat

    @MainActor public func setChatTitle(_ chatId: Int64, _ title: String) async throws { _ = try await ask("setChatTitle", ["chat_id": chatId, "title": title]) }
    @MainActor public func setChatDescription(_ chatId: Int64, _ text: String) async throws { _ = try await ask("setChatDescription", ["chat_id": chatId, "description": text]) }
    /// An `InputChatPhoto`, or nil to remove the photo.
    @MainActor public func setChatPhoto(_ chatId: Int64, _ photo: [String: Any]?) async throws {
        var fields: [String: Any] = ["chat_id": chatId]
        if let photo { fields["photo"] = photo }
        _ = try await ask("setChatPhoto", fields)
    }
    /// Deletes the group or channel for everyone.
    @MainActor public func deleteChatForAll(_ chatId: Int64) async throws { _ = try await ask("deleteChat", ["chat_id": chatId]) }

    /// The chat to change as a supergroup: a basic group becomes one first (`upgradeBasicGroupChatToSupergroupChat`),
    /// with a new chat id.
    @MainActor public func supergroupChat(_ chatId: Int64) async throws -> Int64 {
        guard store.chats[chatId]?.raw.object("type")?.type == "chatTypeBasicGroup" else { return chatId }
        let chat = try await ask("upgradeBasicGroupChatToSupergroupChat", ["chat_id": chatId])
        guard let id = chat.int("id") else { throw TDError(code: 500, message: "no chat") }
        if store.chats[id] == nil { store.apply(TDObject("updateNewChat", ["chat": chat.fields])) }
        await loadGroup(id)
        return id
    }
    private func supergroupId(_ chatId: Int64) -> Int64 { store.chats[chatId]?.raw.object("type")?.int("supergroup_id") ?? 0 }
    @MainActor private func toggle(_ type: String, _ chatId: Int64, _ fields: [String: Any]) async throws {
        _ = try await ask(type, fields.merging(["supergroup_id": supergroupId(chatId)]) { $1 })
    }

    // MARK: Permissions

    @MainActor public func setPermissions(_ chatId: Int64, _ permissions: Set<String>) async throws {
        _ = try await ask("setChatPermissions", ["chat_id": chatId, "permissions": ChatRights.td(permissions: permissions)])
    }
    @MainActor public func setSlowMode(_ chatId: Int64, _ seconds: Int) async throws { _ = try await ask("setChatSlowModeDelay", ["chat_id": chatId, "slow_mode_delay": seconds]) }
    @MainActor public func setBoostsToWrite(_ chatId: Int64, _ count: Int) async throws { try await toggle("setSupergroupUnrestrictBoostCount", chatId, ["unrestrict_boost_count": count]) }
    @MainActor public func setPaidMessages(_ chatId: Int64, stars: Int) async throws { _ = try await ask("setChatPaidMessageStarCount", ["chat_id": chatId, "paid_message_star_count": stars]) }

    // MARK: Members

    /// One page of members by filter ("Recent", "Contacts", "Administrators", "Restricted", "Banned", "Search", "Bots").
    @MainActor public func members(_ chatId: Int64, _ filter: String, query: String = "", offset: Int = 0, limit: Int = 100) async throws -> (members: [TDObject], total: Int) {
        guard let rights = chatRights(chatId) else { return ([], 0) }
        if rights.kind == .basicGroup {
            var list = (try await ask("getBasicGroupFullInfo", ["basic_group_id": rights.groupId])).objects("members")
            let status = ["Administrators": ["chatMemberStatusCreator", "chatMemberStatusAdministrator"], "Restricted": ["chatMemberStatusRestricted"], "Banned": ["chatMemberStatusBanned"]][filter]
            if let status { list = list.filter { status.contains($0.object("status")?.type ?? "") } }
            return (offset == 0 ? list : [], list.count)
        }
        var td: [String: Any] = ["@type": "supergroupMembersFilter" + filter]
        if ["Contacts", "Restricted", "Banned", "Search"].contains(filter) { td["query"] = query }
        let page = try await ask("getSupergroupMembers", ["supergroup_id": rights.groupId, "filter": td, "offset": offset, "limit": limit])
        return (page.objects("members"), Int(page.int("total_count") ?? 0))
    }
    @MainActor public func member(_ chatId: Int64, _ peer: Int64) async throws -> TDObject { try await ask("getChatMember", ["chat_id": chatId, "member_id": Self.sender(peer)]) }

    @MainActor private func setStatus(_ chatId: Int64, _ peer: Int64, _ status: [String: Any]) async throws {
        _ = try await ask("setChatMemberStatus", ["chat_id": chatId, "member_id": Self.sender(peer), "status": status])
    }
    /// Removes a member for good: they are on the list of removed users until taken off it.
    @MainActor public func ban(_ chatId: Int64, _ peer: Int64, until: Int = 0, deleteMessages: Bool = false) async throws {
        _ = try await ask("banChatMember", ["chat_id": chatId, "member_id": Self.sender(peer), "banned_until_date": until, "revoke_messages": deleteMessages])
    }
    /// Everything someone wrote in a supergroup.
    @MainActor public func deleteMessages(_ chatId: Int64, of peer: Int64) async throws { _ = try await ask("deleteChatMessagesBySender", ["chat_id": chatId, "sender_id": Self.sender(peer)]) }
    /// Someone's latest reactions in a group, on every message.
    @MainActor public func deleteReactions(_ chatId: Int64, of peer: Int64) async throws { _ = try await ask("deleteAllRecentMessageReactionsFromSender", ["chat_id": chatId, "sender_id": Self.sender(peer)]) }
    /// Someone's reactions on one message.
    @MainActor public func deleteReactions(_ chatId: Int64, message: Int64, of peer: Int64) async throws {
        _ = try await ask("deleteMessageReactionsFromSender", ["chat_id": chatId, "message_id": message, "sender_id": Self.sender(peer)])
    }
    @MainActor public func reportSpam(_ chatId: Int64, _ messages: [Int64]) async throws { try await toggle("reportSupergroupSpam", chatId, ["message_ids": messages]) }
    /// A group whose members only read: it has no limit of members, and cannot be turned back.
    @MainActor public func convertToBroadcastGroup(_ chatId: Int64) async throws { try await toggle("toggleSupergroupIsBroadcastGroup", chatId, [:]) }
    /// Takes someone off the list of removed users, or lifts their restrictions: they are not a member unless they still were.
    @MainActor public func unban(_ chatId: Int64, _ peer: Int64, isMember: Bool = false) async throws {
        try await setStatus(chatId, peer, ["@type": isMember ? "chatMemberStatusMember" : "chatMemberStatusLeft"])
    }
    /// What a member may do, until a date (0: for good). All of the group's own permissions lift the restriction.
    @MainActor public func restrict(_ chatId: Int64, _ peer: Int64, _ permissions: Set<String>, until: Int, isMember: Bool = true) async throws {
        try await setStatus(chatId, peer, ["@type": "chatMemberStatusRestricted", "is_member": isMember, "restricted_until_date": until, "permissions": ChatRights.td(permissions: permissions)])
    }
    @MainActor public func promote(_ chatId: Int64, _ user: Int64, _ rights: Set<String>) async throws {
        try await setStatus(chatId, user, ["@type": "chatMemberStatusAdministrator", "can_be_edited": true, "rights": ChatRights.td(rights: rights)])
    }
    @MainActor public func demote(_ chatId: Int64, _ user: Int64) async throws { try await setStatus(chatId, user, ["@type": "chatMemberStatusMember"]) }
    /// The words by a member's name: an administrator's custom title, a member's tag.
    @MainActor public func setTag(_ chatId: Int64, _ user: Int64, _ tag: String) async throws { _ = try await ask("setChatMemberTag", ["chat_id": chatId, "user_id": user, "tag": tag]) }
    @MainActor public func setHiddenMembers(_ chatId: Int64, _ hidden: Bool) async throws { try await toggle("toggleSupergroupHasHiddenMembers", chatId, ["has_hidden_members": hidden]) }
    @MainActor public func setAntiSpam(_ chatId: Int64, _ on: Bool) async throws { try await toggle("toggleSupergroupHasAggressiveAntiSpamEnabled", chatId, ["has_aggressive_anti_spam_enabled": on]) }
    @MainActor public func setSignatures(_ chatId: Int64, _ sign: Bool, profiles: Bool) async throws {
        try await toggle("toggleSupergroupSignMessages", chatId, ["sign_messages": sign, "show_message_sender": sign && profiles])
    }

    // MARK: The owner

    public enum TransferCheck: Equatable { case ok, noPassword, passwordTooFresh, sessionTooFresh }
    @MainActor public func canTransferOwnership() async throws -> TransferCheck {
        switch try await ask("canTransferOwnership", [:]).type {
        case "canTransferOwnershipResultOk": return .ok
        case "canTransferOwnershipResultPasswordTooFresh": return .passwordTooFresh
        case "canTransferOwnershipResultSessionTooFresh": return .sessionTooFresh
        default: return .noPassword
        }
    }
    /// Gives the group or channel to someone else, with the account's two-step password (a secret field: never printed).
    @MainActor public func transferOwnership(_ chatId: Int64, to user: Int64, password: String) async throws {
        _ = try await ask("transferChatOwnership", ["chat_id": chatId, "user_id": user, "password": password])
    }

    // MARK: Type, link, history

    @MainActor public func setProtectedContent(_ chatId: Int64, _ on: Bool) async throws { _ = try await ask("toggleChatHasProtectedContent", ["chat_id": chatId, "has_protected_content": on]) }
    @MainActor public func setJoinToSend(_ chatId: Int64, _ on: Bool) async throws { try await toggle("toggleSupergroupJoinToSendMessages", chatId, ["join_to_send_messages": on]) }
    @MainActor public func setJoinByRequest(_ chatId: Int64, _ on: Bool, guardBot: Int64 = 0) async throws {
        try await toggle("toggleSupergroupJoinByRequest", chatId, ["join_by_request": on, "guard_bot_user_id": guardBot, "apply_to_invite_links": false])
    }
    @MainActor public func setAllHistory(_ chatId: Int64, _ visible: Bool) async throws { try await toggle("toggleSupergroupIsAllHistoryAvailable", chatId, ["is_all_history_available": visible]) }
    /// `mode`: "tabs", "sidebar" or "list".
    @MainActor public func setForum(_ chatId: Int64, _ on: Bool, mode: String) async throws {
        try await toggle("toggleSupergroupIsForum", chatId, ["is_forum": on, "has_forum_tabs": on && mode == "tabs", "has_forum_sidebar": on && mode == "sidebar"])
    }
    @MainActor public func setUsernameActive(_ chatId: Int64, _ name: String, _ on: Bool) async throws { try await toggle("toggleSupergroupUsernameIsActive", chatId, ["username": name, "is_active": on]) }
    @MainActor public func reorderUsernames(_ chatId: Int64, _ names: [String]) async throws { try await toggle("reorderSupergroupActiveUsernames", chatId, ["usernames": names]) }
    /// The account holds as many public links as it may; the limits without and with Premium.
    @MainActor public func publicLinksFull() async -> Bool {
        do { _ = try await ask("checkCreatedPublicChatsLimit", ["type": ["@type": "publicChatTypeHasUsername"]]); return false } catch { return true }
    }
    @MainActor public func publicLinksLimit() async -> (free: Int, premium: Int)? {
        guard let limit = try? await ask("getPremiumLimit", ["limit_type": ["@type": "premiumLimitTypeCreatedPublicChatCount"]]) else { return nil }
        return (Int(limit.int("default_value") ?? 0), Int(limit.int("premium_value") ?? 0))
    }
    /// The groups and channels that hold the account's public links.
    @MainActor public func createdPublicChats() async throws -> [Int64] {
        let ids = try await ask("getCreatedPublicChats", ["type": ["@type": "publicChatTypeHasUsername"]]).ids("chat_ids")
        await loadChats(ids)
        return ids
    }

    // MARK: Invite links

    @MainActor public func inviteLinks(_ chatId: Int64, creator: Int64, revoked: Bool, after: TDObject? = nil, limit: Int = 50) async throws -> (links: [TDObject], total: Int) {
        let page = try await ask("getChatInviteLinks", ["chat_id": chatId, "creator_user_id": creator, "is_revoked": revoked, "offset_date": after?.int("date") ?? 0,
                                                        "offset_invite_link": after?.string("invite_link") ?? "", "limit": limit])
        return (page.objects("invite_links"), Int(page.int("total_count") ?? 0))
    }
    @MainActor public func inviteLinkCounts(_ chatId: Int64) async throws -> [TDObject] { try await ask("getChatInviteLinkCounts", ["chat_id": chatId]).objects("invite_link_counts") }
    @MainActor public func inviteLink(_ chatId: Int64, _ link: String) async throws -> TDObject { try await ask("getChatInviteLink", ["chat_id": chatId, "invite_link": link]) }
    /// A new link, or changes to one; `stars` a month for a paid one. 0 means no limit and no expiry.
    @MainActor public func saveInviteLink(_ chatId: Int64, link: String? = nil, name: String, expires: Int, limit: Int, byRequest: Bool, stars: Int? = nil) async throws -> TDObject {
        var fields: [String: Any] = ["chat_id": chatId, "name": name]
        if let link { fields["invite_link"] = link }
        if let stars {
            if link != nil { return try await ask("editChatSubscriptionInviteLink", fields) }
            fields["subscription_pricing"] = ["@type": "starSubscriptionPricing", "period": 2_592_000, "star_count": stars] as [String: Any]
            return try await ask("createChatSubscriptionInviteLink", fields)
        }
        fields["expiration_date"] = expires
        fields["member_limit"] = byRequest ? 0 : limit
        fields["creates_join_request"] = byRequest
        return try await ask(link == nil ? "createChatInviteLink" : "editChatInviteLink", fields)
    }
    @MainActor public func revokeInviteLink(_ chatId: Int64, _ link: String) async throws { _ = try await ask("revokeChatInviteLink", ["chat_id": chatId, "invite_link": link]) }
    /// A new primary link; the old one stops working.
    @MainActor public func replacePrimaryLink(_ chatId: Int64) async throws -> TDObject { try await ask("replacePrimaryChatInviteLink", ["chat_id": chatId]) }
    @MainActor public func deleteRevokedLink(_ chatId: Int64, _ link: String) async throws { _ = try await ask("deleteRevokedChatInviteLink", ["chat_id": chatId, "invite_link": link]) }
    @MainActor public func deleteAllRevokedLinks(_ chatId: Int64, creator: Int64) async throws { _ = try await ask("deleteAllRevokedChatInviteLinks", ["chat_id": chatId, "creator_user_id": creator]) }
    @MainActor public func inviteLinkMembers(_ chatId: Int64, _ link: String, after: TDObject? = nil, limit: Int = 50) async throws -> (members: [TDObject], total: Int) {
        var fields: [String: Any] = ["chat_id": chatId, "invite_link": link, "only_with_expired_subscription": false, "limit": limit]
        if let after { fields["offset_member"] = after.fields }
        let page = try await ask("getChatInviteLinkMembers", fields)
        return (page.objects("members"), Int(page.int("total_count") ?? 0))
    }

    // MARK: Join requests

    @MainActor public func joinRequests(_ chatId: Int64, link: String = "", query: String = "", after: TDObject? = nil, limit: Int = 50) async throws -> (requests: [TDObject], total: Int) {
        var fields: [String: Any] = ["chat_id": chatId, "invite_link": link, "query": query, "limit": limit]
        if let after { fields["offset_request"] = after.fields }
        let page = try await ask("getChatJoinRequests", fields)
        return (page.objects("requests"), Int(page.int("total_count") ?? 0))
    }
    @MainActor public func answerJoinRequest(_ chatId: Int64, _ user: Int64, approve: Bool) async throws { _ = try await ask("processChatJoinRequest", ["chat_id": chatId, "user_id": user, "approve": approve]) }
    @MainActor public func answerAllJoinRequests(_ chatId: Int64, approve: Bool) async throws { _ = try await ask("processChatJoinRequests", ["chat_id": chatId, "invite_link": "", "approve": approve]) }
}

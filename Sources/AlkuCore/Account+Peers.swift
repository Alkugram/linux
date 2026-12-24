import Foundation
import TDClient

/// What the profile, the contacts list, the strangers' bar and the blocked-users page ask TDLib about people, groups
/// and channels. Every change to the server is a single request here, so that all of those screens send the same one;
/// they throw TDLib's error for the caller to show.
extension Account {
    public static func sender(_ peer: Int64) -> [String: Any] {
        peer > 0 ? ["@type": "messageSenderUser", "user_id": peer] : ["@type": "messageSenderChat", "chat_id": peer]
    }

    /// Whether a user's or chat's full info says it is blocked (`blockListMain`).
    public static func isBlocked(_ fullInfo: TDObject?) -> Bool { fullInfo?.object("block_list")?.type == "blockListMain" }

    /// Blocks a user (their id) or a chat (its id), or unblocks them: `setMessageSenderBlockList`.
    @MainActor public func setBlocked(_ peer: Int64, _ blocked: Bool) async throws {
        _ = try await client.request(Self.blockRequest(peer, blocked))
    }
    public static func blockRequest(_ peer: Int64, _ blocked: Bool) -> TDObject {
        var fields: [String: Any] = ["sender_id": sender(peer)]
        // Without a list TDLib unblocks.
        if blocked { fields["block_list"] = ["@type": "blockListMain"] }
        return TDObject("setMessageSenderBlockList", fields)
    }

    /// Adds a user to the contacts, or renames a contact (`addContact` does both).
    @MainActor public func addContact(_ userId: Int64, firstName: String, lastName: String, phone: String = "", note: String? = nil, sharePhone: Bool) async throws {
        _ = try await client.request(TDObject("addContact", [
            "user_id": userId, "contact": Self.contact(phone, firstName, lastName, note), "share_phone_number": sharePhone,
        ]))
    }

    /// Adds someone by their phone number: their user id, or nil when nobody has Telegram with it.
    @MainActor public func importContact(phone: String, firstName: String, lastName: String, note: String? = nil) async throws -> Int64? {
        let result = try await client.request(TDObject("importContacts", ["contacts": [Self.contact(phone, firstName, lastName, note)]]))
        let id = (result["user_ids"] as? [Any])?.first.flatMap { ($0 as? NSNumber)?.int64Value ?? $0 as? Int64 } ?? 0
        return id == 0 ? nil : id
    }

    static func contact(_ phone: String, _ first: String, _ last: String, _ note: String?) -> [String: Any] {
        var fields: [String: Any] = ["@type": "importedContact", "phone_number": phone, "first_name": first, "last_name": last]
        if let note { fields["note"] = ["@type": "formattedText", "text": note, "entities": [Any]()] as [String: Any] }
        return fields
    }

    @MainActor public func removeContacts(_ userIds: [Int64]) async throws {
        _ = try await client.request(TDObject("removeContacts", ["user_ids": userIds]))
    }

    @MainActor public func setNote(_ userId: Int64, _ note: String) async throws {
        _ = try await client.request(TDObject("setUserNote", [
            "user_id": userId, "note": ["@type": "formattedText", "text": note, "entities": [Any]()] as [String: Any],
        ]))
    }

    /// `guarded`: a bot's page decides (`getGuardBotWebAppUrl`).
    public enum JoinResult: Equatable { case joined, requested, declined, guarded(bot: Int64, query: Int64) }

    /// Joins a public group or channel; a chat that approves its members gets a request instead.
    @MainActor public func join(_ chatId: Int64) async throws -> JoinResult {
        let result = try await client.request(TDObject("joinChat", ["chat_id": chatId]))
        switch result.type {
        case "chatJoinResultRequestSent": return .requested
        case "chatJoinResultDeclined": return .declined
        case "chatJoinResultGuardBotApprovalRequired": return .guarded(bot: result.int("bot_user_id") ?? 0, query: result.int("query_id") ?? 0)
        default: return .joined
        }
    }

    /// Gives a mutual contact the account's phone number (`chatActionBarSharePhoneNumber`).
    @MainActor public func sharePhone(_ userId: Int64) async throws {
        _ = try await client.request(TDObject("sharePhoneNumber", ["user_id": userId]))
    }

    /// Takes a chat that archived itself back to the main list, with its notifications as the account's defaults.
    @MainActor public func unarchive(_ chatId: Int64) async throws {
        _ = try await client.request(TDObject("addChatToList", ["chat_id": chatId, "chat_list": ["@type": "chatListMain"]]))
        var settings: [String: Any] = ["@type": "chatNotificationSettings", "mute_for": 0]
        for key in ["mute_for", "sound", "show_preview", "mute_stories", "story_sound", "show_story_poster", "disable_pinned_message_notifications",
                    "disable_mention_notifications"] { settings["use_default_" + key] = true }
        _ = try await client.request(TDObject("setChatNotificationSettings", ["chat_id": chatId, "notification_settings": settings]))
    }

    /// Takes a chat out of the lists: leaves a group or channel, clears a private chat for this account only.
    @MainActor public func removeChat(_ chatId: Int64) async throws {
        let type = store.chats[chatId]?.raw.object("type")?.type
        if type == "chatTypeSupergroup" || type == "chatTypeBasicGroup" { _ = try await client.request(TDObject("leaveChat", ["chat_id": chatId])) }
        if type != "chatTypeSupergroup" {
            _ = try await client.request(TDObject("deleteChatHistory", ["chat_id": chatId, "remove_from_chat_list": true, "revoke": false]))
        }
    }

    /// The private chat with a user, made known to this client when it is not yet (nothing is sent).
    @MainActor
    public func privateChat(_ userId: Int64) async -> Int64? {
        if store.chats[userId] != nil { return userId }
        guard let chat = try? await client.request(TDObject("createPrivateChat", ["user_id": userId, "force": false])), let id = chat.int("id") else { return nil }
        if store.chats[id] == nil { store.apply(TDObject("updateNewChat", ["chat": chat.fields])) }
        return id
    }

    /// `reportChat`: an empty option asks for the list of reasons; the answer says what TDLib wants next.
    @MainActor public func report(_ chatId: Int64, option: String = "", text: String = "", messages: [Int64] = []) async throws -> TDObject {
        try await client.request(TDObject("reportChat", ["chat_id": chatId, "option_id": option, "message_ids": messages, "text": text]))
    }

    /// Puts away the bar a stranger's chat shows (`chatActionBar`).
    @MainActor public func removeActionBar(_ chatId: Int64) async throws {
        _ = try await client.request(TDObject("removeChatActionBar", ["chat_id": chatId]))
    }

    /// Makes sure the store knows these users (search answers name them by id only).
    @MainActor
    public func loadUsers(_ ids: [Int64]) async {
        for user in await all("getUser", "user_id", ids.filter { $0 > 0 && store.users[$0] == nil }) where user.type == "user" {
            store.apply(TDObject("updateUser", ["user": user.fields]))
        }
    }

    /// Makes sure the store knows these chats.
    @MainActor
    public func loadChats(_ ids: [Int64]) async {
        for chat in await all("getChat", "chat_id", ids.filter { store.chats[$0] == nil }) where chat.type == "chat" {
            store.apply(TDObject("updateNewChat", ["chat": chat.fields]))
        }
    }

    /// The same request for many ids, all at once (one after another, a page of members took a second).
    @MainActor
    private func all(_ request: String, _ key: String, _ ids: [Int64]) async -> [TDObject] {
        await withCheckedContinuation { done in
            var left = ids.count, found: [Int: TDObject] = [:]
            guard left > 0 else { done.resume(returning: []); return }
            for (index, id) in ids.enumerated() {
                client.send(TDObject(request, [key: id])) { answer in
                    found[index] = answer
                    left -= 1
                    if left == 0 { done.resume(returning: found.sorted { $0.key < $1.key }.map(\.value)) }
                }
            }
        }
    }
}

extension TDObject {
    /// A vector of ids (`user_ids`, `chat_ids`).
    public func ids(_ key: String) -> [Int64] {
        (self[key] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.int64Value ?? $0 as? Int64 ?? ($0 as? Int).map(Int64.init) ?? ($0 as? String).flatMap(Int64.init) }
    }
}

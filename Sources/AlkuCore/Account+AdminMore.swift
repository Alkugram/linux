import Foundation
import TDClient

/// The rest of the administration's requests: reactions, the discussion group, the group's stickers, recent actions,
/// statistics and boosts.
extension Account {
    @MainActor private func ask(_ type: String, _ fields: [String: Any]) async throws -> TDObject { try await client.request(TDObject(type, fields)) }

    // MARK: Reactions

    /// What members may react with: everything, or only these reactions (none turns them off), and how many kinds a
    /// message may have.
    @MainActor public func setReactions(_ chatId: Int64, _ reactions: [[String: Any]]?, limit: Int) async throws {
        let available: [String: Any] = reactions.map { ["@type": "chatAvailableReactionsSome", "reactions": $0, "max_reaction_count": limit] } ?? ["@type": "chatAvailableReactionsAll", "max_reaction_count": limit]
        _ = try await ask("setChatAvailableReactions", ["chat_id": chatId, "available_reactions": available])
    }
    @MainActor public func setPaidReactions(_ chatId: Int64, _ on: Bool) async throws {
        guard let id = chatRights(chatId)?.groupId else { return }
        _ = try await ask("toggleSupergroupHasPaidReactions", ["supergroup_id": id, "has_paid_reactions": on])
    }

    // MARK: The discussion group

    /// The groups a channel can take for its comments.
    @MainActor public func discussionCandidates() async throws -> [Int64] {
        let ids = try await ask("getSuitableDiscussionChats", [:]).ids("chat_ids")
        await loadChats(ids)
        return ids
    }
    /// `group` 0 takes the group away. TDLib links from either side: a group's own page passes 0 as the channel's group.
    @MainActor public func setDiscussion(channel: Int64, group: Int64) async throws { _ = try await ask("setChatDiscussionGroup", ["chat_id": channel, "discussion_chat_id": group]) }

    // MARK: Stickers

    @MainActor public func setGroupStickers(_ chatId: Int64, _ set: Int64) async throws {
        guard let id = chatRights(chatId)?.groupId else { return }
        _ = try await ask("setSupergroupStickerSet", ["supergroup_id": id, "sticker_set_id": set])
    }
    @MainActor public func stickerSet(_ id: Int64) async throws -> TDObject { try await ask("getStickerSet", ["set_id": id]) }
    @MainActor public func stickerSet(named name: String) async throws -> TDObject { try await ask("searchStickerSet", ["name": name, "ignore_cache": false]) }
    @MainActor public func installedStickerSets(type: String = "stickerTypeRegular") async throws -> [TDObject] { try await ask("getInstalledStickerSets", ["sticker_type": ["@type": type]]).objects("sets") }

    // MARK: Recent actions

    /// Events older than `from` (0: the newest), newest first. `filters` are chatEventLogFilters' fields; nil is all.
    @MainActor public func eventLog(_ chatId: Int64, query: String, from: Int64 = 0, limit: Int = 50, filters: Set<String>?, users: [Int64]) async throws -> [TDObject] {
        var fields: [String: Any] = ["chat_id": chatId, "query": query, "from_event_id": from, "limit": limit, "user_ids": users]
        if let filters {
            var td: [String: Any] = ["@type": "chatEventLogFilters"]
            for name in Self.eventFilters { td[name] = filters.contains(name) }
            fields["filters"] = td
        }
        return try await ask("getChatEventLog", fields).objects("events")
    }
    public static let eventFilters = ["message_edits", "message_deletions", "message_pins", "member_joins", "member_leaves", "member_invites", "member_promotions", "member_restrictions",
                                      "member_tag_changes", "info_changes", "setting_changes", "invite_link_changes", "video_chat_changes", "forum_changes", "subscription_extensions"]

    // MARK: Statistics

    @MainActor public func statistics(_ chatId: Int64, dark: Bool) async throws -> TDObject { try await ask("getChatStatistics", ["chat_id": chatId, "is_dark": dark]) }
    /// A graph TDLib gave a token for; `x` (milliseconds) zooms into one of its days.
    @MainActor public func statisticsGraph(_ chatId: Int64, token: String, x: Int64 = 0) async throws -> TDObject { try await ask("getStatisticalGraph", ["chat_id": chatId, "token": token, "x": x]) }
    @MainActor public func messageStatistics(_ chatId: Int64, _ message: Int64, dark: Bool) async throws -> TDObject { try await ask("getMessageStatistics", ["chat_id": chatId, "message_id": message, "is_dark": dark]) }

    // MARK: Boosts

    /// Shows a channel's posts translated to those who read another language; needs boosts.
    @MainActor public func setAutomaticTranslation(_ chatId: Int64, _ on: Bool) async throws {
        guard let group = chatRights(chatId)?.groupId else { return }
        _ = try await ask("toggleSupergroupHasAutomaticTranslation", ["supergroup_id": group, "has_automatic_translation": on])
    }

    @MainActor public func boostStatus(_ chatId: Int64) async throws -> TDObject { try await ask("getChatBoostStatus", ["chat_id": chatId]) }
    @MainActor public func boosts(_ chatId: Int64, offset: String = "", limit: Int = 20) async throws -> (boosts: [TDObject], total: Int, next: String) {
        let page = try await ask("getChatBoosts", ["chat_id": chatId, "only_gift_codes": false, "offset": offset, "limit": limit])
        return (page.objects("boosts"), Int(page.int("total_count") ?? 0), page.string("next_offset") ?? "")
    }
    /// What each level opens, and the levels single features need.
    @MainActor public func boostFeatures(isChannel: Bool) async throws -> TDObject { try await ask("getChatBoostFeatures", ["is_channel": isChannel]) }
    @MainActor public func boostSlots() async throws -> [TDObject] { try await ask("getAvailableChatBoostSlots", [:]).objects("slots") }
    @MainActor public func boost(_ chatId: Int64, slots: [Int64]) async throws -> [TDObject] { try await ask("boostChat", ["chat_id": chatId, "slot_ids": slots]).objects("slots") }
}

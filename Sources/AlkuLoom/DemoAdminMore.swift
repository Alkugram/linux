import AlkuCore
import Foundation
import TDClient

/// Demo mode's statistics, boosts, recent actions, reactions, discussion groups and group stickers.
extension DemoAdmin {
    static let day = 86_400

    /// Telegram's chart JSON: days ending today, made of steady waves so that every shot is the same.
    static func graph(_ series: [(name: String, color: String, base: Double, wave: Double)], type: String = "line", points: Int = 90, step: Int = day, percent: Bool = false, stacked: Bool = false, twoAxis: Bool = false) -> String {
        let end = Int(Date().timeIntervalSince1970) / day * day
        var columns: [[Any]] = [["x"] + (0..<points).map { (step == 1 ? $0 : (end - (points - 1 - $0) * step)) * (step == 1 ? 1 : 1000) as Any }]
        var types = ["x": "x"], names: [String: String] = [:], colors: [String: String] = [:]
        for (i, line) in series.enumerated() {
            let id = "y\(i)"
            columns.append([id] + (0..<points).map { Int(line.base + line.wave * (sin(Double($0 + i * 5) / 4.3) + sin(Double($0 * (i + 2)) / 9) * 0.6 + Double($0) / Double(points))) as Any })
            types[id] = type
            names[id] = line.name
            colors[id] = line.color
        }
        var object: [String: Any] = ["columns": columns, "types": types, "names": names, "colors": colors]
        if percent { object["percentage"] = true }
        if stacked { object["stacked"] = true }
        if twoAxis { object["y_scaled"] = true }
        return (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
    private func data(_ json: String, zoom: String = "") -> [String: Any] { ["@type": "statisticalGraphData", "json_data": json, "zoom_token": zoom] }
    private func value(_ now: Double, _ before: Double) -> [String: Any] { ["@type": "statisticalValue", "value": now, "previous_value": before, "growth_rate_percentage": before > 0 ? (now - before) / before * 100 : 0] }

    private func statistics(_ chat: Int64) -> TDObject {
        let now = Int(Date().timeIntervalSince1970)
        let period: [String: Any] = ["@type": "dateRange", "start_date": now - 7 * Self.day, "end_date": now]
        let green = "GREEN#34C759", red = "RED#FF3B30", blue = "BLUE#3497ED", golden = "GOLDEN#F5BD25", purple = "PURPLE#9F79E8", none: [String: Any] = ["@type": "statisticalGraphError", "error_message": ""]
        let growth = data(Self.graph([("Total", blue, 180, 34)])), joins = data(Self.graph([("Joined", green, 9, 5), ("Left", red, 4, 2)]))
        let sources = data(Self.graph([("Groups", blue, 6, 3), ("Links", green, 5, 3), ("Search", golden, 4, 2)], type: "bar", stacked: true))
        let languages = data(Self.graph([("Russian", blue, 60, 9), ("English", green, 40, 7), ("German", golden, 12, 4)], type: "area", percent: true, stacked: true))
        let hours = data(Self.graph([("Last week", blue, 30, 14), ("The week before", purple, 25, 12)], points: 24, step: 1))
        if chat == 3001 {
            return TDObject("chatStatisticsSupergroup", [
                "period": period, "member_count": value(246, 231), "message_count": value(1840, 2010), "viewer_count": value(198, 176), "sender_count": value(41, 41), "member_count_graph": growth, "join_graph": joins,
                "join_by_source_graph": sources, "language_graph": languages, "message_content_graph": data(Self.graph([("Text", blue, 160, 40), ("Photos", green, 40, 15)], type: "bar", stacked: true)),
                "action_graph": ["@type": "statisticalGraphAsync", "token": "actions"], "day_graph": hours, "week_graph": languages,
                "top_senders": [(2002, 412, 63), (2001, 260, 41), (2003, 118, 20)].map { ["@type": "chatStatisticsMessageSenderInfo", "user_id": Int64($0.0), "sent_message_count": $0.1, "average_character_count": $0.2] as [String: Any] },
                "top_administrators": [["@type": "chatStatisticsAdministratorActionsInfo", "user_id": 2002 as Int64, "deleted_message_count": 14, "banned_user_count": 3, "restricted_user_count": 2] as [String: Any]],
                "top_inviters": [["@type": "chatStatisticsInviterInfo", "user_id": 2005 as Int64, "added_member_count": 9] as [String: Any]],
            ])
        }
        let messages = account.history.messages(chat).suffix(3)
        return TDObject("chatStatisticsChannel", [
            "period": period, "member_count": value(1240, 1198), "mean_message_view_count": value(860, 910), "mean_message_share_count": value(12, 9), "mean_message_reaction_count": value(34, 34),
            "mean_story_view_count": value(0, 0), "mean_story_share_count": value(0, 0), "mean_story_reaction_count": value(0, 0), "enabled_notifications_percentage": 41.7, "member_count_graph": growth, "join_graph": joins,
            "mute_graph": data(Self.graph([("Muted", red, 8, 4), ("Unmuted", green, 5, 3)])), "view_count_by_hour_graph": hours, "view_count_by_source_graph": sources, "join_by_source_graph": sources, "language_graph": languages,
            "message_interaction_graph": data(Self.graph([("Views", blue, 800, 240), ("Shares", golden, 12, 5)], type: "step", twoAxis: true), zoom: "interactions"),
            "message_reaction_graph": ["@type": "statisticalGraphAsync", "token": "reactions"], "story_interaction_graph": none, "story_reaction_graph": none, "instant_view_interaction_graph": none,
            "recent_interactions": messages.enumerated().map { i, message in
                ["@type": "chatStatisticsInteractionInfo", "object_type": ["@type": "chatStatisticsObjectTypeMessage", "message_id": message.id] as [String: Any], "view_count": 900 - i * 130, "forward_count": 12 - i * 5, "reaction_count": 30 + i] as [String: Any]
            },
        ])
    }

    // MARK: Recent actions

    private func events() -> [TDObject] {
        let now = Int(Date().timeIntervalSince1970), me = account.store.myId ?? 0
        func member(_ status: [String: Any], _ old: [String: Any], _ user: Int64) -> [String: Any] { ["@type": "chatEventMemberPromoted", "user_id": user, "old_status": old, "new_status": status] }
        func message(_ id: Int64, _ from: Int64, _ text: String) -> [String: Any] {
            ["@type": "message", "id": id << 20, "chat_id": 3001 as Int64, "sender_id": Account.sender(from), "date": now - 90_000, "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": text, "entities": [Any]()] as [String: Any]] as [String: Any]]
        }
        let plain: [String: Any] = ["@type": "chatMemberStatusMember"]
        func link(_ name: String) -> [String: Any] { ["@type": "chatInviteLink", "invite_link": "https://t.me/+Demo\(name)", "name": name, "creator_user_id": me] }
        let list: [(Int64, [String: Any])] = [
            (me, ["@type": "chatEventTitleChanged", "old_title": "Linux Port", "new_title": "Linux Porting"]),
            (2001, ["@type": "chatEventMemberJoined"]),
            (7003, ["@type": "chatEventMemberJoinedByInviteLink", "invite_link": link("Conference"), "via_chat_folder_invite_link": false]),
            (me, member(admin(["deleteMessages", "inviteUsers", "pinMessages"]), plain, 2003)),
            (me, member(admin(["deleteMessages", "inviteUsers"]), admin(["deleteMessages", "inviteUsers", "pinMessages"]), 2003)),
            (2002, ["@type": "chatEventMemberRestricted", "member_id": Account.sender(7051), "old_status": plain, "new_status": ["@type": "chatMemberStatusRestricted", "is_member": true, "restricted_until_date": now + 6 * Self.day, "permissions": ChatRights.td(permissions: ["text", "photos", "reactions"])] as [String: Any]]),
            (2002, ["@type": "chatEventMessageDeleted", "message": message(901, 7061, "Cheap followers, write to me!"), "can_report_anti_spam_false_positive": false]),
            (2002, ["@type": "chatEventMessageDeleted", "message": message(902, 7061, "Only today!"), "can_report_anti_spam_false_positive": false]),
            (2002, ["@type": "chatEventMessageDeleted", "message": message(903, 7062, "+1"), "can_report_anti_spam_false_positive": false]),
            (2002, ["@type": "chatEventMemberRestricted", "member_id": Account.sender(7061), "old_status": plain, "new_status": ["@type": "chatMemberStatusBanned", "banned_until_date": 0] as [String: Any]]),
            (2001, ["@type": "chatEventMessageEdited", "old_message": message(904, 2001, "The build works on Debain"), "new_message": message(904, 2001, "The build works on Debian")]),
            (2003, ["@type": "chatEventMessagePinned", "message": message(905, 2002, "Build notes: run scripts/linux/build.sh")]),
            (me, ["@type": "chatEventSlowModeDelayChanged", "old_slow_mode_delay": 0, "new_slow_mode_delay": 30]),
            (me, ["@type": "chatEventPermissionsChanged", "old_permissions": ChatRights.td(permissions: ["text", "photos", "pinMessages"]), "new_permissions": ChatRights.td(permissions: ["text", "photos", "polls"])]),
            (me, ["@type": "chatEventInviteLinkRevoked", "invite_link": link("Old forum")]),
        ]
        return list.enumerated().map { i, entry in TDObject("chatEvent", ["id": Int64(1000 + i), "date": now - (list.count - i) * 1700, "member_id": Account.sender(entry.0), "action": entry.1]) }
    }
    private static let filters = ["chatEventMemberJoined": "member_joins", "chatEventMemberJoinedByInviteLink": "member_joins", "chatEventMemberPromoted": "member_promotions", "chatEventMemberRestricted": "member_restrictions",
                                  "chatEventMessageDeleted": "message_deletions", "chatEventMessageEdited": "message_edits", "chatEventMessagePinned": "message_pins", "chatEventTitleChanged": "info_changes",
                                  "chatEventSlowModeDelayChanged": "setting_changes", "chatEventPermissionsChanged": "setting_changes", "chatEventInviteLinkRevoked": "invite_link_changes"]

    func installMore() {
        installAffiliates()
        installOwnBot()
        installEarnings()
        installModeration()
        func on(_ type: String, _ answer: @escaping (TDObject, Int64) -> TDObject?) {
            server.on(type, when: { [3001, 4001].contains($0.int("chat_id") ?? 0) }) { answer($0, $0.int("chat_id") ?? 0) ?? TDObject("ok") }
        }
        on("getChatEventLog") { [unowned self] request, _ in
            let from = request.int("from_event_id") ?? 0, query = request.string("query") ?? "", users = request.ids("user_ids")
            let found = events().reversed().filter { event in
                let action = event.object("action")
                return (from == 0 || (event.int("id") ?? 0) < from) && (users.isEmpty || users.contains(ChatEventLog.peer(event.object("member_id"))))
                    && (request.object("filters").map { $0.bool(Self.filters[action?.type ?? ""] ?? "") } ?? true)
                    && (query.isEmpty || (action?.object("message")?.object("content")?.object("text")?.string("text") ?? "").localizedCaseInsensitiveContains(query))
            }
            return TDObject("chatEvents", ["events": found.prefix(Int(request.int("limit") ?? 50)).map(\.fields)])
        }

        func post(_ request: TDObject) -> TDObject? {
            guard request.int("chat_id") == 4001, let known = account.history.messages(4001).first(where: { $0.id == request.int("message_id") }) else { return nil }
            return TDObject("message", ["id": known.id, "chat_id": 4001 as Int64, "sender_id": Account.sender(4001), "date": known.date, "is_channel_post": true,
                                        "interaction_info": ["@type": "messageInteractionInfo", "view_count": 900, "forward_count": 12] as [String: Any],
                                        "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": known.text.isEmpty ? "A photo" : known.text, "entities": [Any]()] as [String: Any]] as [String: Any]])
        }
        server.on("getMessage", when: { post($0) != nil }) { post($0) ?? TDObject("error", ["code": 404, "message": "Not Found"]) }
        on("getChatStatistics") { [unowned self] _, chat in statistics(chat) }
        on("getStatisticalGraph") { [unowned self] request, _ in
            let zoomed = (request.int("x") ?? 0) != 0
            return TDObject(data(Self.graph([("Views", "BLUE#3497ED", 40, 20), ("Shares", "GOLDEN#F5BD25", 6, 3)], type: request.string("token") == "actions" ? "line" : zoomed ? "step" : "bar", points: zoomed ? 24 : 60, step: zoomed ? 3600 : Self.day,
                                            stacked: request.string("token") == "reactions", twoAxis: zoomed)))
        }
        on("getMessageStatistics") { [unowned self] _, _ in
            TDObject("messageStatistics", ["message_interaction_graph": data(Self.graph([("Views", "BLUE#3497ED", 60, 24), ("Shares", "GOLDEN#F5BD25", 5, 2)], type: "step", points: 48, step: 3600, twoAxis: true)),
                                           "message_reaction_graph": data(Self.graph([("👍", "BLUE#3497ED", 6, 3), ("❤", "RED#FF3B30", 5, 2)], type: "bar", points: 48, step: 3600, stacked: true))])
        }
        on("getMessagePublicForwards") { _, _ in TDObject("publicForwards", ["total_count": 0, "forwards": [Any](), "next_offset": ""]) }

        var applied: [Int32] = []
        on("getChatBoostStatus") { [unowned self] _, chat in
            TDObject("chatBoostStatus", ["boost_url": "https://t.me/boost/" + (chat == 4001 ? "alkugram_demo" : "linux_porting_demo"), "applied_slot_ids": applied, "level": boostLevel, "gift_code_boost_count": 1, "boost_count": 14 + applied.count, "current_level_boost_count": 10,
                                         "next_level_boost_count": 20, "premium_member_count": 38, "premium_member_percentage": 15.4,
                                         "prepaid_giveaways": chat == 4001 ? [["@type": "prepaidGiveaway", "id": 5501 as Int64, "winner_count": 5, "prize": ["@type": "giveawayPrizePremium", "month_count": 3] as [String: Any], "boost_count": 20, "payment_date": Int(Date().timeIntervalSince1970) - Self.day] as [String: Any]] : []])
        }
        on("getChatBoosts") { request, _ in
            let now = Int(Date().timeIntervalSince1970), start = Int(request.string("offset") ?? "") ?? 0, all: [Int64] = [2002, 2001] + Array(7001...7012)
            let page = all.dropFirst(start).prefix(Int(request.int("limit") ?? 20)), end = start + page.count
            return TDObject("foundChatBoosts", ["total_count": all.count, "next_offset": end < all.count ? "\(end)" : "", "boosts": page.map { id in
                ["@type": "chatBoost", "id": "b\(id)", "count": id == 2002 ? 3 : 1, "source": ["@type": "chatBoostSourcePremium", "user_id": id] as [String: Any], "start_date": now - 5 * Self.day, "expiration_date": now + 25 * Self.day] as [String: Any]
            }])
        }
        server.on("getChatBoostFeatures") { request in
            func level(_ n: Int) -> [String: Any] {
                ["@type": "chatBoostLevelFeatures", "level": n, "story_per_day_count": n, "custom_emoji_reaction_count": n, "title_color_count": min(n * 2, 7), "profile_accent_color_count": n >= 3 ? 8 : 0, "can_set_profile_background_custom_emoji": n >= 5,
                 "accent_color_count": min(n * 3, 21), "can_set_background_custom_emoji": n >= 4, "can_set_emoji_status": n >= 8, "chat_theme_background_count": n >= 9 ? 8 : 0, "can_set_custom_background": n >= 10, "can_set_custom_emoji_sticker_set": n >= 4,
                 "can_enable_automatic_translation": n >= 3, "can_recognize_speech": n >= 6, "can_disable_sponsored_messages": n >= 10]
            }
            return TDObject("chatBoostFeatures", ["features": (1...10).map(level), "min_profile_background_custom_emoji_boost_level": 5, "min_background_custom_emoji_boost_level": 4, "min_emoji_status_boost_level": 8, "min_chat_theme_background_boost_level": 9,
                                                  "min_custom_background_boost_level": 10, "min_custom_emoji_sticker_set_boost_level": 4, "min_automatic_translation_boost_level": 3, "min_speech_recognition_boost_level": 6, "min_sponsored_message_disable_boost_level": 10])
        }
        func slots() -> TDObject {
            let now = Int(Date().timeIntervalSince1970)
            return TDObject("chatBoostSlots", ["slots": [1, 2].map { (id: Int32) -> [String: Any] in
                ["@type": "chatBoostSlot", "slot_id": id, "currently_boosted_chat_id": applied.contains(id) ? 3001 : 0 as Int64, "start_date": now - Self.day, "expiration_date": now + 29 * Self.day, "cooldown_until_date": applied.contains(id) ? now + 3600 : 0]
            }])
        }
        server.on("getAvailableChatBoostSlots") { _ in slots() }
        on("boostChat") { request, _ in applied += request.ids("slot_ids").map { Int32($0) }; return slots() }

        // Welcome messages: a list of the chat's own, told back whole after every change.
        var welcomes: [Int64: [[String: Any]]] = [:], nextWelcome = 1
        func tell(_ chat: Int64) {
            let list = welcomes[chat] ?? []
            server.push(TDObject("updateChatWelcomeMessages", ["chat_id": chat, "messages": list]))
            server.push(TDObject("updateChatHasWelcomeMessages", ["chat_id": chat, "has_welcome_messages": !list.isEmpty]))
        }
        func content(_ request: TDObject) -> [String: Any] {
            let input = request.object("input_message_content")
            if input?.type == "inputMessageText" { return ["@type": "messageText", "text": input?.object("text")?.fields ?? [:]] }
            return ["@type": "messageText", "text": ["@type": "formattedText", "text": input?.type ?? "", "entities": [Any]()] as [String: Any]]
        }
        on("loadChatWelcomeMessages") { _, chat in tell(chat); return nil }
        on("addChatWelcomeMessage") { request, chat in
            welcomes[chat, default: []].append(["@type": "welcomeMessage", "id": nextWelcome, "content": content(request)])
            nextWelcome += 1
            tell(chat)
            return nil
        }
        on("editChatWelcomeMessage") { request, chat in
            if let i = welcomes[chat]?.firstIndex(where: { $0["id"] as? Int == Int(request.int("welcome_message_id") ?? 0) }) { welcomes[chat]?[i]["content"] = content(request) }
            tell(chat)
            return nil
        }
        on("deleteChatWelcomeMessage") { request, chat in welcomes[chat]?.removeAll { $0["id"] as? Int == Int(request.int("welcome_message_id") ?? 0) }; tell(chat); return nil }
        on("deleteAllChatWelcomeMessages") { _, chat in welcomes[chat] = []; tell(chat); return nil }

        // Appearance: the chat's own colours, status and wallpaper come back as TDLib's updates. `boostLevel` opens them.
        on("setChatAccentColor") { [unowned self] request, chat in
            server.push(TDObject("updateChatAccentColors", ["chat_id": chat, "accent_color_id": request.int("accent_color_id") ?? 0, "background_custom_emoji_id": request.string("background_custom_emoji_id") ?? "0",
                                                            "profile_accent_color_id": account.store.chats[chat]?.raw.int("profile_accent_color_id") ?? -1,
                                                            "profile_background_custom_emoji_id": String(account.store.chats[chat]?.raw.int("profile_background_custom_emoji_id") ?? 0)]))
            return nil
        }
        on("setChatProfileAccentColor") { [unowned self] request, chat in
            server.push(TDObject("updateChatAccentColors", ["chat_id": chat, "accent_color_id": account.store.chats[chat]?.raw.int("accent_color_id") ?? 0,
                                                            "background_custom_emoji_id": String(account.store.chats[chat]?.raw.int("background_custom_emoji_id") ?? 0),
                                                            "profile_accent_color_id": request.int("profile_accent_color_id") ?? -1, "profile_background_custom_emoji_id": request.string("profile_background_custom_emoji_id") ?? "0"]))
            return nil
        }
        on("setChatEmojiStatus") { [unowned self] request, chat in
            server.push(TDObject("updateChatEmojiStatus", ["chat_id": chat].merging(request.object("emoji_status").map { ["emoji_status": $0.fields] } ?? [:]) { $1 }))
            return nil
        }
        on("setChatBackground") { [unowned self] request, chat in
            let type = request.object("type")?.fields ?? [:]
            server.push(TDObject("updateChatBackground", ["chat_id": chat, "background": ["@type": "chatBackground", "background": ["@type": "background", "id": "77", "name": "", "type": type] as [String: Any],
                                                                                         "dark_theme_dimming": 0] as [String: Any]]))
            return TDObject("message", ["id": 0, "chat_id": chat])
        }
        on("deleteChatBackground") { [unowned self] _, chat in server.push(TDObject("updateChatBackground", ["chat_id": chat])); return nil }

        on("setChatAvailableReactions") { [unowned self] request, chat in
            server.push(TDObject("updateChatAvailableReactions", ["chat_id": chat, "available_reactions": request.object("available_reactions")?.fields ?? [:]]))
            return nil
        }
        server.on("toggleSupergroupHasPaidReactions") { [unowned self] request in
            set(request.int("supergroup_id") == 2 ? 4001 : 3001, full: ["has_paid_reactions": request.bool("has_paid_reactions")])
            return TDObject("ok")
        }
        server.on("getSuitableDiscussionChats") { _ in TDObject("chats", ["total_count": 1, "chat_ids": [3001] as [Int64]]) }
        on("setChatDiscussionGroup") { [unowned self] request, chat in
            let group = request.int("discussion_chat_id") ?? 0
            let old = full[2]?["linked_chat_id"] as? Int64 ?? 0
            set(4001, full: ["linked_chat_id": group])
            for id in Set([old, group]) where id == 3001 { set(id, full: ["linked_chat_id": id == group ? 4001 : 0 as Int64]) }
            return nil
        }
    }
}

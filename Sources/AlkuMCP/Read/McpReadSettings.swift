import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// Notifications, looks of chats, storage and Telegram Business, as they are set.
enum McpReadSettings {
    static let group = McpToolGroup(["notification_settings", "notification_exceptions", "chat_themes", "wallpapers", "storage_usage", "auto_download", "quick_replies", "business_settings", "business_links"]) { context, arguments in
        let reader = context.reader
        switch context.tool.name {
        case "notification_settings": return try await reader.notificationSettings()
        case "notification_exceptions": return try await reader.notificationExceptions()
        case "chat_themes": return try await reader.chatThemes(arguments)
        case "wallpapers": return try await reader.wallpapers()
        case "storage_usage": return try await reader.storageUsage(arguments)
        case "auto_download": return reader.autoDownload()
        case "quick_replies": return try await reader.quickReplies()
        case "business_settings": return try await reader.businessSettings()
        case "business_links": return try await reader.businessLinks()
        default: throw McpError("There is no tool “\(context.tool.name)”.")
        }
    }

    /// The page Data and Storage's kinds of files, and "misc".
    static let categories: [String: [String]] = [
        "photos": ["Photo", "SelfDestructingPhoto"], "videos": ["Video", "VideoNote", "Animation", "LivePhotoVideo", "SelfDestructingVideo", "SelfDestructingVideoNote", "SelfDestructingLivePhotoVideo"],
        "files": ["Document"], "music": ["Audio"], "stickers": ["Sticker"], "avatars": ["ProfilePhoto"], "stories": ["PhotoStory", "VideoStory"],
    ]

    static func size(_ bytes: Int64) -> String {
        let units = ["bytes", "KB", "MB", "GB", "TB"]
        var value = Double(bytes), unit = 0
        while value >= 1000, unit < units.count - 1 { value /= 1000; unit += 1 }
        return String(format: unit < 2 || value == value.rounded() ? "%.0f %@" : "%.1f %@", value, units[unit])
    }

    static func period(_ seconds: Double?) -> String {
        guard let seconds, seconds < Double(Int32.max) else { return "forever" }
        return seconds <= 86400 ? "day" : seconds <= 7 * 86400 ? "week" : seconds <= 31 * 86400 ? "month" : "forever"
    }

    static let days = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]

    /// "mon 09:00-18:00", or "open 24/7".
    static func hours(_ intervals: [TDObject]) -> [String] {
        let list = intervals.map { (Int($0.int("start_minute") ?? 0), Int($0.int("end_minute") ?? 0)) }
        if list.count == 1, list[0].0 == 0, list[0].1 >= 7 * 1440 { return ["open 24/7"] }
        func clock(_ minute: Int) -> String { String(format: "%02d:%02d", minute % 1440 / 60, minute % 60) }
        return list.map { start, end in
            let spans = end / 1440 != start / 1440 && end % 1440 != 0
            return "\(days[start / 1440 % 7]) \(clock(start))-\(spans ? days[end / 1440 % 7] + " " : "")\(end % 1440 == 0 ? "24:00" : clock(end))"
        }
    }

    static func recipients(_ object: TDObject?) -> [String: Any] {
        let categories = [("select_existing_chats", "existing_chats"), ("select_new_chats", "new_chats"), ("select_contacts", "contacts"), ("select_non_contacts", "non_contacts")].filter { object?.bool($0.0) == true }.map(\.1)
        var result: [String: Any] = [:]
        if object?.bool("exclude_selected") == true {
            result["chats"] = categories.isEmpty ? "all private chats" : "all private chats except " + categories.joined(separator: ", ")
            if let count = object?.ints("chat_ids").count, count > 0 { result["excluded_people"] = count }
        } else {
            result["chats"] = categories
            if let count = object?.ints("chat_ids").count, count > 0 { result["selected_people"] = count }
            if let count = object?.ints("excluded_chat_ids").count, count > 0 { result["excluded_people"] = count }
        }
        return result
    }
}

private extension McpReader {
    // MARK: Notifications

    static var scopes: [(key: String, type: String)] { [("private", "notificationSettingsScopePrivateChats"), ("groups", "notificationSettingsScopeGroupChats"), ("channels", "notificationSettingsScopeChannelChats")] }

    func notificationSettings() async throws -> Any {
        var result: [String: Any] = [:]
        for scope in Self.scopes {
            let settings = try await request("getScopeNotificationSettings", ["scope": ["@type": scope.type]])
            result[scope.key] = ["enabled": (settings.int("mute_for") ?? 0) == 0, "previews": settings.bool("show_preview")]
        }
        result["contacts_joined"] = !(store.options["disable_contact_registered_notifications"] as? Bool ?? false)
        func source(_ object: TDObject?) -> String { ["reactionNotificationSourceNone": "nobody", "reactionNotificationSourceContacts": "contacts"][object?.type ?? "reactionNotificationSourceNone"] ?? "everyone" }
        if let reactions = store.latest["updateReactionNotificationSettings"]?.object("notification_settings") {
            result["reactions"] = ["messages": source(reactions.object("message_reaction_source")), "stories": source(reactions.object("story_reaction_source")), "show_sender": reactions.bool("show_preview")] as [String: Any]
        }
        result["note"] = "Chats with settings of their own: notification_exceptions."
        return result
    }

    func notificationExceptions() async throws -> Any {
        var items: [[String: Any]] = [], seen: Set<Int64> = []
        for scope in Self.scopes {
            for id in try await request("getChatNotificationSettingsExceptions", ["scope": ["@type": scope.type], "compare_sound": true]).ints("chat_ids") {
                guard seen.insert(id).inserted, let id = await known(id), let settings = store.chats[id]?.raw.object("notification_settings") else { continue }
                let time = settings.int("mute_for") ?? 0, isDefault = settings.bool("use_default_mute_for")
                var item: [String: Any] = ["chat": json(id), "mute": isDefault ? "default" : time > 0 ? "muted" : "unmuted", "previews": settings.bool("use_default_show_preview") ? "default" : settings.bool("show_preview") ? "show" : "hide", "custom_sound": !settings.bool("use_default_sound")]
                if !isDefault, time > 0, time <= 365 * 86400 { item["muted_until"] = McpDates.text(Int64(Date().timeIntervalSince1970) + time) }
                items.append(item)
            }
        }
        return ["exceptions": items, "note": "“default” follows notification_settings. mute_chat and chat_settings change one chat."]
    }

    // MARK: Looks

    static func theme(_ chat: TDObject?) -> Any {
        guard let theme = chat?.object("theme") else { return NSNull() }
        if theme.type == "chatThemeGift" { return "gift \(theme.object("gift_theme")?.object("gift")?.string("name") ?? "")" }
        return theme.string("name") ?? NSNull()
    }

    static func wallpaper(_ background: TDObject?) -> [String: Any]? {
        guard let background else { return nil }
        let type = background.object("type"), slug = background.string("name") ?? ""
        var item: [String: Any] = ["dark": background.bool("is_dark"), "pattern": type?.type == "backgroundTypePattern"]
        // A background of colors alone has them for a name.
        if type?.type == "backgroundTypeChatTheme" { item["theme"] = type?.string("theme_name") ?? "" } else if !slug.isEmpty { item["slug"] = slug; item["link"] = "https://t.me/bg/\(slug)" }
        return item
    }

    func chatThemes(_ arguments: McpArguments) async throws -> Any {
        var result: [String: Any] = ["themes": store.latest["updateEmojiChatThemes"]?.objects("chat_themes").compactMap { $0.string("name") } ?? []]
        if arguments.has("chat") {
            let id = try await chat(arguments), raw = store.chats[id]?.raw
            result["chat"] = json(id)
            result["current_theme"] = Self.theme(raw)
            result["current_wallpaper"] = Self.wallpaper(raw?.object("background")?.object("background")) ?? NSNull()
        }
        return result
    }

    func wallpapers() async throws -> Any {
        var seen: Set<String> = [], list: [[String: Any]] = []
        for isDark in [false, true] {
            for background in try await request("getInstalledBackgrounds", ["for_dark_theme": isDark]).objects("backgrounds") {
                guard let item = Self.wallpaper(background), let slug = item["slug"] as? String, seen.insert(slug).inserted else { continue }
                list.append(item)
            }
        }
        return ["wallpapers": list, "count": list.count]
    }

    // MARK: Data and storage

    func storageUsage(_ arguments: McpArguments) async throws -> Any {
        let only = arguments.has("chat") ? try await chat(arguments) : nil
        let stats = try await request("getStorageStatistics", ["chat_limit": 1000])
        var bytes: [String: Int64] = [:], total: Int64 = 0
        for entry in stats.objects("by_chat") where only == nil || entry.int("chat_id") == only {
            for type in entry.objects("by_file_type") {
                let name = type.object("file_type")?.type.replacingOccurrences(of: "fileType", with: "") ?? "", size = type.int("size") ?? 0
                bytes[McpReadSettings.categories.first { $0.value.contains(name) }?.key ?? "misc", default: 0] += size
                total += size
            }
        }
        var result: [String: Any] = ["total": McpReadSettings.size(total), "total_bytes": total, "categories": bytes.filter { $0.value > 0 }.mapValues { ["bytes": $0, "size": McpReadSettings.size($0)] as [String: Any] },
                                     "note": "Clearing the cache keeps the messages: media loads again from Telegram when it is opened."]
        if let only { result["chat"] = json(only); return result }
        let free = (try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        result["free_disk_space"] = McpReadSettings.size(free)
        let chats = stats.objects("by_chat").filter { ($0.int("size") ?? 0) > 0 && ($0.int("chat_id") ?? 0) != 0 }.sorted { ($0.int("size") ?? 0) > ($1.int("size") ?? 0) }
        var shown: [[String: Any]] = []
        for entry in chats where shown.count < arguments.number("top", 10) {
            guard let id = await known(entry.int("chat_id") ?? 0) else { continue }
            let size = entry.int("size") ?? 0
            shown.append(json(id).merging(["cache": McpReadSettings.size(size), "cache_bytes": size]) { $1 })
        }
        result["chats"] = shown
        let settings = service.settings.settings
        result["keep_media"] = Dictionary(uniqueKeysWithValues: [("private", "privateChats"), ("groups", "groups"), ("channels", "channels"), ("stories", "stories")].map { ($0.0, McpReadSettings.period(settings.number("storage.keep." + $0.1))) })
        result["max_cache_gb"] = settings.number("storage.limit").flatMap { $0 < Double(Int32.max) ? Int($0) : nil } ?? "no limit"
        return result
    }

    func autoDownload() -> Any {
        let settings = service.settings.settings
        func rule(_ kind: AutoDownload.Kind) -> [String: Any] {
            let rule = AutoDownload.rule(kind, settings)
            var item: [String: Any] = ["private": rule.privateChats, "groups": rule.groups, "channels": rule.channels]
            if kind != .photo, let size = rule.size { item["max_mb"] = size >> 20 }
            return item
        }
        return ["enabled": settings.bool("data.autoDownload"), "photos": rule(.photo), "videos": rule(.video), "files": rule(.file)]
    }

    // MARK: Telegram Business

    func loadReplies() async {
        let replies = account.replies
        guard !replies.isLoaded, (try? await request("loadQuickReplyShortcuts")) != nil else { return }
        // The list itself comes with updates.
        for _ in 0..<20 where !replies.isLoaded && replies.shortcuts.isEmpty { try? await Task.sleep(nanoseconds: 50_000_000) }
    }

    func quickReplies() async throws -> Any {
        await loadReplies()
        return ["quick_replies": account.replies.shortcuts.map { reply -> [String: Any] in
            ["shortcut": "/" + reply.name, "preview": String(reply.first.map(McpFilter.text) ?? ""), "messages": reply.count]
        }, "note": "send_quick_reply sends one to a chat with a person; create_quick_reply makes one."]
    }

    func businessSettings() async throws -> Any {
        await loadReplies()
        let info = try await request("getUserFullInfo", ["user_id": store.myId ?? 0]).object("business_info")
        func reply(_ settings: TDObject) -> String { let id = settings.int("shortcut_id") ?? 0; return account.replies.shortcut(id).map { "/" + $0.name } ?? "#\(id)" }
        var result: [String: Any] = ["hours": "off", "location": "off", "greeting": "off", "away": "off", "intro": "off", "chatbot": "none"]
        if let hours = info?.object("opening_hours") { result["hours"] = ["timezone": hours.string("time_zone_id") ?? "", "open": McpReadSettings.hours(hours.objects("opening_hours"))] as [String: Any] }
        if let location = info?.object("location") {
            var item: [String: Any] = ["address": location.string("address") ?? ""]
            if let place = location.object("location") { item["latitude"] = place.double("latitude") ?? 0; item["longitude"] = place.double("longitude") ?? 0 }
            result["location"] = item
        }
        if let greeting = info?.object("greeting_message_settings") {
            result["greeting"] = ["quick_reply": reply(greeting), "inactivity_days": greeting.int("inactivity_days") ?? 0, "recipients": McpReadSettings.recipients(greeting.object("recipients"))] as [String: Any]
        }
        if let away = info?.object("away_message_settings") {
            let schedule = away.object("schedule"), times: Any
            switch schedule?.type {
            case "businessAwayMessageScheduleAlways": times = "always"
            case "businessAwayMessageScheduleOutsideOfOpeningHours": times = "outside_hours"
            default: times = ["from": McpDates.text(schedule?.int("start_date") ?? 0), "to": McpDates.text(schedule?.int("end_date") ?? 0)]
            }
            result["away"] = ["quick_reply": reply(away), "schedule": times, "only_when_offline": away.bool("offline_only"), "recipients": McpReadSettings.recipients(away.object("recipients"))] as [String: Any]
        }
        if let intro = info?.object("start_page"), intro.string("title")?.isEmpty == false || intro.string("message")?.isEmpty == false { result["intro"] = ["title": intro.string("title") ?? "", "text": intro.string("message") ?? ""] }
        // An error is "no bot".
        if let bot = (try? await request("getBusinessConnectedBot"))?.object("bot") {
            result["chatbot"] = ["bot": called(bot.int("bot_user_id")), "can_reply": bot.object("rights")?.bool("can_reply") ?? false, "recipients": McpReadSettings.recipients(bot.object("recipients"))] as [String: Any]
        }
        result["note"] = "set_business_hours, set_business_location, set_greeting_message, set_away_message and set_business_intro change these; quick replies hold the greeting and away texts."
        return result
    }

    func businessLinks() async throws -> Any {
        let links = try await request("getBusinessChatLinks").objects("links")
        return ["links": links.map { ["link": $0.string("link") ?? "", "text": $0.object("text")?.string("text") ?? "", "title": $0.string("title") ?? "", "views": $0.int("view_count") ?? 0] as [String: Any] }]
    }
}

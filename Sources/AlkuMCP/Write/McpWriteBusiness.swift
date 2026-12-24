import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// Telegram Business: hours, address, intro, automatic messages, quick replies and links to chat.
@MainActor
enum McpWriteBusiness {
    nonisolated static let group = McpToolGroup(changes: [
        "set_business_hours": hours, "set_business_location": location, "set_business_intro": intro, "set_greeting_message": { try await automatic($0, isGreeting: true) },
        "set_away_message": { try await automatic($0, isGreeting: false) }, "create_quick_reply": createReply, "delete_quick_reply": deleteReply,
        "create_business_link": createLink, "edit_business_link": editLink, "delete_business_link": deleteLink, "disconnect_business_bot": disconnectBot,
    ])

    // MARK: Quick replies

    private static func replies(_ change: McpChange) async throws -> QuickReplies {
        let replies = change.service.account.replies
        if !replies.isLoaded {
            _ = try await change.read("loadQuickReplyShortcuts")
            // The list itself comes with updates.
            for _ in 0..<20 where replies.shortcuts.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
        }
        return replies
    }

    private static func name(_ text: String) -> String { text.hasPrefix("/") ? String(text.dropFirst()) : text }

    static func reply(_ change: McpChange, _ argument: String) async throws -> QuickReplies.Shortcut {
        guard let asked = change.arguments.text(argument).map(name) else { throw McpError("\(argument) is required, as listed by quick_replies.") }
        let all = try await replies(change).shortcuts
        guard let found = all.first(where: { $0.name.lowercased() == asked.lowercased() }) else {
            throw McpError("There is no quick reply /\(McpText.line(asked, limit: 40)); the user has \(all.isEmpty ? "none" : all.map { "/" + $0.name }.joined(separator: ", ")).")
        }
        return found
    }

    static func words(_ reply: QuickReplies.Shortcut) -> String { reply.first.map(McpFilter.text) ?? "" }

    /// Saves a text as a new quick reply; the server gives it its number.
    private static func save(_ change: McpChange, _ approved: McpApproved, _ name: String, _ text: String) async throws -> QuickReplies.Shortcut {
        try await approved.send("addQuickReplyShortcutMessage", ["shortcut_name": name, "reply_to_message_id": 0, "input_message_content": ["@type": "inputMessageText", "text": McpWriteMessages.plain(text)] as [String: Any]])
        let replies = change.service.account.replies
        for _ in 0..<200 {
            if let found = replies.shortcuts.first(where: { $0.name == name && $0.isOnServer }) { return found }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw McpError("Telegram has not confirmed /\(name) yet. Look at quick_replies before trying again.")
    }

    static func createReply(_ change: McpChange) async throws -> Any {
        let name = name(try change.text("shortcut", limit: 64) ?? ""), text = try change.text("text", limit: McpWriter.textLimit) ?? ""
        guard !name.isEmpty, name.count <= 32, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { throw McpError("A shortcut is up to 32 letters, digits or _.") }
        guard try await !replies(change).shortcuts.contains(where: { $0.name.lowercased() == name.lowercased() }) else { throw McpError("/\(name) already exists: delete_quick_reply it first or pick another name.") }
        let approved = try await change.confirm(alkuL("Создать быстрый ответ?", "Create a Quick Reply?"), alkuL("Создать", "Create"), chats: [], [McpChange.fact("Команда", "Shortcut", "/" + name)], text: text)
        let reply = try await save(change, approved, name, text)
        return ["created": "/" + reply.name, "preview": words(reply)]
    }

    static func deleteReply(_ change: McpChange) async throws -> Any {
        let reply = try await reply(change, "shortcut")
        let approved = try await change.confirm(alkuL("Удалить быстрый ответ?", "Delete the Quick Reply?"), alkuL("Удалить", "Delete"), chats: [], [McpChange.fact("Команда", "Shortcut", "/" + reply.name), McpChange.fact("Сообщений", "Messages", String(reply.count))], text: words(reply), header: alkuL("Первое сообщение", "The first message"))
        try await approved.send("deleteQuickReplyShortcut", ["shortcut_id": reply.id])
        return ["deleted": "/" + reply.name]
    }

    // MARK: Hours

    static let days = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
    private static let day = 24 * 60, week = 7 * 24 * 60

    private static func dayRange(_ text: String) -> [Int]? {
        switch text {
        case "daily", "everyday", "every-day": return Array(0..<7)
        case "weekdays": return Array(0..<5)
        case "weekends": return [5, 6]
        default: break
        }
        let ends = text.split(separator: "-").map { days.firstIndex(of: String($0.prefix(3))) }
        guard let first = ends.first ?? nil else { return nil }
        if ends.count == 1 { return [first] }
        guard ends.count == 2, let last = ends[1] else { return nil }
        return last >= first ? Array(first...last) : Array(first..<7) + Array(0...last)
    }

    private static func minutes(_ text: String) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...2).contains(parts.count), let hour = parts[0], let minute = parts.count == 2 ? parts[1] : 0, (0...24).contains(hour), (0..<60).contains(minute), hour * 60 + minute <= day else { return nil }
        return hour * 60 + minute
    }

    /// "mon-fri 09:00-18:00, sat 10:00-14:00" in minutes of the week, Monday first.
    static func intervals(_ text: String) throws -> [(start: Int, end: Int)] {
        let text = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if ["always", "24/7", "open 24/7", "all day"].contains(text) { return [(0, week)] }
        var all: [(start: Int, end: Int)] = []
        for part in text.split(whereSeparator: { ",;\n".contains($0) }) {
            let words = part.split(separator: " ").map(String.init)
            guard words.count == 2 else { throw McpError("Write hours like “mon-fri 09:00-18:00, sat 10:00-14:00”, or “always”.") }
            guard let days = dayRange(words[0]) else { throw McpError("Unknown days “\(McpText.line(words[0], limit: 40))”: use mon, tue, wed, thu, fri, sat, sun or a range like mon-fri.") }
            let times = words[1].split(separator: "-").map(String.init)
            guard times.count == 2, let start = minutes(times[0]), let end = minutes(times[1]) else { throw McpError("Unknown time “\(McpText.line(words[1], limit: 40))”: use 24-hour times like 09:00-18:00.") }
            for index in days { all.append((index * day + start, index * day + end + (end <= start ? day : 0))) }
        }
        guard !all.isEmpty else { throw McpError("hours are required, e.g. “mon-fri 09:00-18:00”.") }
        var merged: [(start: Int, end: Int)] = []
        for next in all.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, next.start <= last.end { merged[merged.count - 1].end = max(last.end, next.end) } else { merged.append(next) }
        }
        return merged
    }

    static func readable(_ intervals: [(start: Int, end: Int)]) -> [String] {
        if intervals.count == 1, intervals[0].start == 0, intervals[0].end >= week { return ["open 24/7"] }
        func clock(_ minute: Int) -> String { String(format: "%02d:%02d", minute % day / 60, minute % 60) }
        return intervals.map { start, end in
            let spans = end / day != start / day && end % day != 0
            return "\(days[start / day % 7]) \(clock(start))-\(spans ? days[end / day % 7] + " " : "")\(end % day == 0 ? "24:00" : clock(end))"
        }
    }

    static func hours(_ change: McpChange) async throws -> Any {
        let arguments = change.arguments, text = arguments.text("hours")
        if arguments.flag("off") || text?.lowercased() == "off" {
            let approved = try await change.confirm(alkuL("Убрать часы работы?", "Remove the Opening Hours?"), alkuL("Убрать", "Remove"), chats: [])
            try await approved.send("setBusinessOpeningHours")
            return ["hours": "off"]
        }
        guard let text else { throw McpError("hours are required, e.g. “mon-fri 09:00-18:00, sat 10:00-14:00”, or off: true.") }
        let zone = arguments.text("timezone") ?? TimeZone.current.identifier, intervals = try intervals(text)
        guard TimeZone(identifier: zone) != nil else { throw McpError("timezone is an IANA name such as Europe/Berlin.") }
        let shown = readable(intervals)
        let approved = try await change.confirm(alkuL("Изменить часы работы?", "Change the Opening Hours?"), alkuL("Изменить", "Change"), chats: [], [McpChange.fact("Часы", "Hours", shown.joined(separator: "\n")), McpChange.fact("Часовой пояс", "Time zone", zone)], note: alkuL("Часы видны в вашем профиле всем.", "Everyone sees the hours in your profile."))
        try await approved.send("setBusinessOpeningHours", ["opening_hours": ["@type": "businessOpeningHours", "time_zone_id": zone, "opening_hours": intervals.map { ["@type": "businessOpeningHoursInterval", "start_minute": $0.start, "end_minute": $0.end] as [String: Any] }] as [String: Any]])
        return ["hours": shown, "timezone": zone]
    }

    static func location(_ change: McpChange) async throws -> Any {
        let arguments = change.arguments
        if arguments.flag("off") {
            let approved = try await change.confirm(alkuL("Убрать адрес бизнеса?", "Remove the Business Address?"), alkuL("Убрать", "Remove"), chats: [])
            try await approved.send("setBusinessLocation")
            return ["location": "off"]
        }
        guard let address = try change.text("address", limit: 96, required: false) else { throw McpError("address is required, or off: true to remove the location.") }
        guard arguments.has("latitude") == arguments.has("longitude") else { throw McpError("Give both latitude and longitude, or neither.") }
        var business: [String: Any] = ["@type": "businessLocation", "address": address], facts = [McpChange.fact("Адрес", "Address", address)]
        if arguments.has("latitude") {
            let point = try McpWriteMessages.point(arguments)
            business["location"] = ["@type": "location", "latitude": point.latitude, "longitude": point.longitude, "horizontal_accuracy": 0] as [String: Any]
            facts.append(McpChange.fact("Координаты", "Coordinates", "\(point.latitude), \(point.longitude)"))
        }
        let approved = try await change.confirm(alkuL("Показать адрес бизнеса в профиле?", "Show the Business Address in Your Profile?"), alkuL("Показать", "Show"), chats: [], facts, note: alkuL("Адрес увидят все.", "Everyone will see the address."))
        try await approved.send("setBusinessLocation", ["location": business])
        return ["location": address]
    }

    static func intro(_ change: McpChange) async throws -> Any {
        if change.arguments.flag("off") {
            let approved = try await change.confirm(alkuL("Убрать приветствие в пустом чате?", "Remove the Intro of Empty Chats?"), alkuL("Убрать", "Remove"), chats: [])
            try await approved.send("setBusinessStartPage")
            return ["intro": "off"]
        }
        let title = try change.text("title", limit: 32, required: false), text = try change.text("text", limit: 70, required: false)
        guard title != nil || text != nil else { throw McpError("title or text is required, or off: true.") }
        let approved = try await change.confirm(alkuL("Изменить приветствие в пустом чате?", "Change the Intro of Empty Chats?"), alkuL("Изменить", "Change"), chats: [], [McpChange.fact("Заголовок", "Title", title ?? "—"), McpChange.fact("Текст", "Text", text ?? "—")])
        try await approved.send("setBusinessStartPage", ["start_page": ["@type": "inputBusinessStartPage", "title": title ?? "", "message": text ?? ""]])
        return ["intro": ["title": title ?? "", "text": text ?? ""]]
    }

    // MARK: Automatic messages

    static func automatic(_ change: McpChange, isGreeting: Bool) async throws -> Any {
        let arguments = change.arguments, key = isGreeting ? "greeting" : "away", usual = isGreeting ? "hello" : "away"
        let type = isGreeting ? "setBusinessGreetingMessageSettings" : "setBusinessAwayMessageSettings"
        if arguments.flag("off") {
            let approved = try await change.confirm(isGreeting ? alkuL("Выключить приветствие?", "Turn Off the Greeting?") : alkuL("Выключить автоответ?", "Turn Off the Away Message?"), alkuL("Выключить", "Turn Off"), chats: [])
            try await approved.send(type)
            return [key: "off"]
        }
        let text = try change.text("text", limit: McpWriter.textLimit, required: false)
        guard (text == nil) == arguments.has("quick_reply") else { throw McpError("Give either text (saved as the /\(usual) quick reply) or quick_reply (an existing /shortcut).") }
        let old: QuickReplies.Shortcut?, all = try await replies(change).shortcuts
        if text == nil { old = try await reply(change, "quick_reply") } else { old = all.first { $0.name == usual } }

        let categories: [(name: String, field: String, title: String)] = [
            ("existing_chats", "select_existing_chats", alkuL("существующие чаты", "existing chats")), ("new_chats", "select_new_chats", alkuL("новые чаты", "new chats")),
            ("contacts", "select_contacts", alkuL("контакты", "contacts")), ("non_contacts", "select_non_contacts", alkuL("не контакты", "non-contacts")),
        ]
        let asked = arguments.texts("recipients").map { $0.lowercased() }.filter { $0 != "all" }
        guard asked.allSatisfy({ name in categories.contains { $0.name == name } }) else { throw McpError("recipients is all or any of \(categories.map(\.name).joined(separator: ", ")).") }
        var recipients: [String: Any] = ["@type": "businessRecipients", "chat_ids": [Int64](), "excluded_chat_ids": [Int64](), "exclude_selected": asked.isEmpty]
        for category in categories { recipients[category.field] = asked.contains(category.name) }

        var facts = [McpChange.fact("Кому", "To", asked.isEmpty ? alkuL("все личные чаты", "all private chats") : categories.filter { asked.contains($0.name) }.map(\.title).joined(separator: ", "))]
        var settings: [String: Any] = ["recipients": recipients], result: [String: Any] = ["recipients": asked.isEmpty ? ["all"] : asked]
        if isGreeting {
            let wanted = min(max(arguments.number("inactivity_days", 7), 1), 365), days = [7, 14, 21, 28].min { abs($0 - wanted) < abs($1 - wanted) } ?? 7
            settings["@type"] = "businessGreetingMessageSettings"
            settings["inactivity_days"] = days
            result["inactivity_days"] = days
            facts.append(McpChange.fact("Когда", "When", alkuL("человек пишет впервые или после \(days) дн. молчания", "someone writes for the first time or after \(days) days of silence")))
        } else {
            let offline = arguments.flag("only_when_offline")
            var schedule: [String: Any] = ["@type": "businessAwayMessageScheduleAlways"], when = alkuL("всегда", "always")
            switch arguments.text("schedule") ?? "always" {
            case "outside_hours":
                schedule["@type"] = "businessAwayMessageScheduleOutsideOfOpeningHours"
                when = alkuL("вне часов работы", "outside the opening hours")
            case "custom":
                func instant(_ name: String) -> Date? { arguments.text(name).flatMap { McpDates.date($0, zone: .current)?.date } }
                guard let from = instant("from"), let to = instant("to"), to > from, to.timeIntervalSince1970 < Double(Int32.max) else { throw McpError("A custom schedule needs from and to as ISO 8601 times, to after from.") }
                schedule = ["@type": "businessAwayMessageScheduleCustom", "start_date": Int(from.timeIntervalSince1970), "end_date": Int(to.timeIntervalSince1970)]
                when = McpDates.text(Int64(from.timeIntervalSince1970)) + " – " + McpDates.text(Int64(to.timeIntervalSince1970))
            default: break
            }
            settings["@type"] = "businessAwayMessageSettings"
            settings["schedule"] = schedule
            settings["offline_only"] = offline
            result["only_when_offline"] = offline
            facts.append(McpChange.fact("Когда", "When", when + (offline ? alkuL(", пока вы не в сети", ", while you are offline") : "")))
        }
        let replaced = text == nil ? nil : old
        if text == nil, let old { facts.append(McpChange.fact("Быстрый ответ", "Quick reply", "/\(old.name) · " + alkuL("сообщений: \(old.count)", "messages: \(old.count)"))) }
        if let replaced { facts.append(McpChange.fact("Заменит", "Replaces", "/\(replaced.name) · " + alkuL("сообщений: \(replaced.count)", "messages: \(replaced.count)"))) }
        let approved = try await change.confirm(isGreeting ? alkuL("Включить приветствие от вашего имени?", "Turn On a Greeting Sent as You?") : alkuL("Включить автоответ от вашего имени?", "Turn On an Away Message Sent as You?"), alkuL("Включить", "Turn On"),
                                                isDestructive: replaced != nil, chats: [], facts, text: text ?? old.map(words) ?? "", note: alkuL("Telegram будет отправлять это сообщение сам.", "Telegram will send this message by itself."))
        let shortcut: QuickReplies.Shortcut
        if let text {
            if let replaced { try await approved.send("deleteQuickReplyShortcut", ["shortcut_id": replaced.id]); for _ in 0..<50 where change.service.account.replies.shortcuts.contains(where: { $0.id == replaced.id }) { try await Task.sleep(nanoseconds: 100_000_000) } }
            shortcut = try await save(change, approved, usual, text)
        } else if let old { shortcut = old } else { throw McpError("There is no such quick reply.") }
        settings["shortcut_id"] = shortcut.id
        try await approved.send(type, [isGreeting ? "greeting_message_settings" : "away_message_settings": settings])
        result["quick_reply"] = "/" + shortcut.name
        return [key: result]
    }

    // MARK: Links to chat

    private static func json(_ link: TDObject) -> [String: Any] {
        var object: [String: Any] = ["link": link.string("link") ?? "", "text": link.object("text")?.string("text") ?? "", "views": link.int("view_count") ?? 0]
        if let title = link.string("title"), !title.isEmpty { object["title"] = title }
        return object
    }

    private static func slug(_ text: String) -> String {
        let text = text.trimmingCharacters(in: CharacterSet(charactersIn: " /")).lowercased()
        return text.split(separator: "/").last.map(String.init) ?? text
    }

    private static func link(_ change: McpChange) async throws -> TDObject {
        guard let asked = change.arguments.text("link") else { throw McpError("link is required, as listed by business_links.") }
        let links = try await change.read("getBusinessChatLinks").objects("links")
        guard let link = links.first(where: { slug($0.string("link") ?? "") == slug(asked) || $0.string("title")?.lowercased() == asked.lowercased() }) else { throw McpError("There is no chat link \(McpText.line(asked, limit: 80)): business_links lists them.") }
        return link
    }

    private static func info(_ change: McpChange) throws -> (text: String, title: String, td: [String: Any]) {
        let text = try change.text("text", limit: 4096) ?? "", title = try change.text("title", limit: 32, required: false) ?? ""
        return (text, title, ["@type": "inputBusinessChatLink", "text": ["@type": "formattedText", "text": text], "title": title])
    }

    static func createLink(_ change: McpChange) async throws -> Any {
        let info = try info(change)
        let approved = try await change.confirm(alkuL("Создать ссылку на чат с вами?", "Create a Link to a Chat with You?"), alkuL("Создать", "Create"), chats: [], info.title.isEmpty ? [] : [McpChange.fact("Название", "Name", info.title)], text: info.text, header: alkuL("Готовый текст в поле ввода", "The text ready in the message box"))
        return json(try await approved.send("createBusinessChatLink", ["link_info": info.td]))
    }

    static func editLink(_ change: McpChange) async throws -> Any {
        let link = try await link(change), info = try info(change), url = link.string("link") ?? ""
        let approved = try await change.confirm(alkuL("Изменить ссылку на чат?", "Change the Chat Link?"), alkuL("Изменить", "Change"), chats: [], [McpChange.fact("Ссылка", "Link", url), McpChange.fact("Название", "Name", info.title.isEmpty ? "—" : info.title)], text: info.text, header: alkuL("Новый готовый текст", "The new prepared text"))
        return json(try await approved.send("editBusinessChatLink", ["link": url, "link_info": info.td]))
    }

    static func deleteLink(_ change: McpChange) async throws -> Any {
        let link = try await link(change), url = link.string("link") ?? ""
        let approved = try await change.confirm(alkuL("Удалить ссылку на чат?", "Delete the Chat Link?"), alkuL("Удалить", "Delete"), chats: [], [McpChange.fact("Ссылка", "Link", url)], note: alkuL("Она перестанет работать у всех.", "It stops working for everyone."))
        try await approved.send("deleteBusinessChatLink", ["link": url])
        return ["deleted": url]
    }

    static func disconnectBot(_ change: McpChange) async throws -> Any {
        guard let bot = try? await change.read("getBusinessConnectedBot").int("bot_user_id"), bot != 0 else { throw McpError("No bot is connected to the account.") }
        let approved = try await change.confirm(alkuL("Отключить бота от аккаунта?", "Disconnect the Bot from Your Account?"), alkuL("Отключить", "Disconnect"), chats: [bot], [McpChange.fact("Бот", "Bot", change.described(bot))])
        try await approved.send("deleteBusinessConnectedBot", ["bot_user_id": bot])
        return ["chatbot": "disconnected"]
    }
}

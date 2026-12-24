import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// The chat list and one chat: read, muted, archived, cleared, its theme and settings.
@MainActor
enum McpWriteChats {
    nonisolated static let group = McpToolGroup(changes: [
        "mark_read": markRead, "mark_unread": markUnread, "mark_all_read": markAllRead, "mute_chat": mute, "archive_chat": archive, "pin_chat": pin,
        "clear_history": clearHistory, "auto_delete": autoDelete, "default_auto_delete": defaultAutoDelete, "delete_chat": deleteChat,
        "set_chat_theme": setTheme, "set_chat_wallpaper": setWallpaper, "dismiss_chat_bar": dismissBar, "import_chat": importChat,
        "clear_recent_searches": clearSearches, "clear_call_history": clearCalls, "name_saved_tag": nameTag, "chat_settings": settings,
        "archive_settings": archiveSettings, "frequent_contacts": frequent, "chat_business_bot": businessBot,
    ])

    // MARK: Read and unread

    private static func unread(_ chat: TDObject?) -> Int { Int(chat?.int("unread_count") ?? 0) }
    private static func hasNews(_ chat: TDObject?) -> Bool {
        guard let chat else { return false }
        return chat.bool("is_marked_as_unread") || ["unread_count", "unread_mention_count", "unread_reaction_count"].contains { (chat.int($0) ?? 0) > 0 }
    }

    private static func read(_ approved: McpApproved, _ chat: Int64, _ raw: TDObject?) async throws {
        if raw?.bool("is_marked_as_unread") == true { try await approved.send("toggleChatIsMarkedAsUnread", ["chat_id": chat, "is_marked_as_unread": false]) }
        if unread(raw) > 0, let last = raw?.object("last_message")?.int("id") {
            try await approved.send("viewMessages", ["chat_id": chat, "message_ids": [last], "source": ["@type": "messageSourceChatList"], "force_read": true])
        }
        if (raw?.int("unread_mention_count") ?? 0) > 0 { try await approved.send("readAllChatMentions", ["chat_id": chat]) }
        if (raw?.int("unread_reaction_count") ?? 0) > 0 { try await approved.send("readAllChatReactions", ["chat_id": chat]) }
    }

    static func markRead(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), raw = change.store.chats[chat]?.raw, answer: [String: Any] = ["read": true, "chat": change.reader.json(chat)]
        guard hasNews(raw) else { return answer }
        let approved = try await change.confirm(alkuL("Отметить чат прочитанным?", "Mark the Chat as Read?"), alkuL("Прочитано", "Mark as Read"), chats: [chat],
                                                [change.place(chat), McpChange.fact("Непрочитанных", "Unread", String(unread(raw)))], note: alkuL("Собеседники увидят, что вы прочли сообщения.", "The others see that you read the messages."))
        try await read(approved, chat, raw)
        return answer
    }

    static func markUnread(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat()
        if change.store.chats[chat]?.raw.bool("is_marked_as_unread") != true {
            let approved = try await change.confirm(alkuL("Отметить чат непрочитанным?", "Mark the Chat as Unread?"), alkuL("Не прочитано", "Mark as Unread"), chats: [chat], [change.place(chat)])
            try await approved.send("toggleChatIsMarkedAsUnread", ["chat_id": chat, "is_marked_as_unread": true])
        }
        return ["unread": true, "chat": change.reader.json(chat)]
    }

    static func markAllRead(_ change: McpChange) async throws -> Any {
        let folder = try change.arguments.text("folder").map { try change.reader.folder($0) }
        await change.reader.loadAll()
        let all = folder.map { change.reader.visible(.folder($0.id)) } ?? change.reader.visible(.main) + change.reader.visible(.archive)
        var seen = Set<Int64>()
        let chats = all.filter { seen.insert($0).inserted && hasNews(change.store.chats[$0]?.raw) }, name = folder?.title ?? "all"
        guard !chats.isEmpty else { return ["read": true, "folder": name] }
        let approved = try await change.confirm(alkuL("Отметить прочитанными чаты: \(chats.count)?", "Mark \(McpChange.many(chats.count, "Chat")) as Read?"), alkuL("Прочитано", "Mark as Read"), chats: chats,
                                                (folder.map { [McpChange.fact("Папка", "Folder", McpText.line($0.title))] } ?? []) + [McpChange.fact("Чаты", "Chats", change.list(chats))], note: alkuL("Собеседники увидят, что вы прочли сообщения.", "The others see that you read the messages."))
        for chat in chats { try await read(approved, chat, change.store.chats[chat]?.raw) }
        return ["read": true, "folder": name]
    }

    // MARK: The list

    /// A chat's own notification settings with some of them changed; the rest stays as the server has it.
    static func notifications(_ change: McpChange, _ chat: Int64, _ new: [String: Any]) async throws -> [String: Any] {
        let raw = try await change.read("getChat", ["chat_id": chat])
        guard var settings = raw.object("notification_settings")?.fields else { throw McpError("AlkuGram doesn't know this chat's notification settings yet. Try again.") }
        settings["@type"] = "chatNotificationSettings"
        settings.merge(new) { $1 }
        return ["chat_id": chat, "notification_settings": settings]
    }

    static func mute(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), unmute = change.arguments.flag("unmute"), minutes = change.arguments.number("minutes")
        guard !(unmute && minutes != nil) else { throw McpError("Pass either minutes or unmute.") }
        let seconds = unmute ? 0 : minutes.map { $0 * 60 } ?? Int(Int32.max)
        let approved = try await change.confirm(unmute ? alkuL("Включить уведомления чата?", "Unmute the Chat?") : alkuL("Выключить уведомления чата?", "Mute the Chat?"), unmute ? alkuL("Включить", "Unmute") : alkuL("Выключить", "Mute"), chats: [chat],
                                                [change.place(chat)] + (unmute ? [] : [McpChange.fact("На сколько", "For", minutes == nil ? alkuL("навсегда", "forever") : McpChange.span(seconds))]))
        try await approved.send("setChatNotificationSettings", notifications(change, chat, ["use_default_mute_for": false, "mute_for": seconds]))
        return ["muted": !unmute, "minutes": unmute ? -1 : minutes ?? -1, "chat": change.reader.json(chat)]
    }

    static func archive(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), back = change.arguments.flag("unarchive")
        let approved = try await change.confirm(back ? alkuL("Вернуть чат из архива?", "Unarchive the Chat?") : alkuL("Убрать чат в архив?", "Archive the Chat?"), back ? alkuL("Вернуть", "Unarchive") : alkuL("В архив", "Archive"), isDestructive: false, chats: [chat], [change.place(chat)])
        try await approved.send("addChatToList", ["chat_id": chat, "chat_list": ["@type": back ? "chatListMain" : "chatListArchive"]])
        return ["archived": !back, "chat": change.reader.json(chat)]
    }

    static func pin(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), pinned = !change.arguments.flag("unpin")
        let approved = try await change.confirm(pinned ? alkuL("Закрепить чат?", "Pin the Chat?") : alkuL("Открепить чат?", "Unpin the Chat?"), pinned ? alkuL("Закрепить", "Pin") : alkuL("Открепить", "Unpin"), chats: [chat], [change.place(chat)])
        try await approved.send("toggleChatIsPinned", ["chat_list": ["@type": "chatListMain"], "chat_id": chat, "is_pinned": pinned])
        return ["pinned": pinned, "chat": change.reader.json(chat)]
    }

    // MARK: What cannot be brought back

    static func clearHistory(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), forAll = change.arguments.flag("for_everyone"), raw = try await change.read("getChat", ["chat_id": chat])
        if forAll, !raw.bool("can_be_deleted_for_all_users") { throw McpError("Telegram doesn't let the user clear “\(change.reader.title(chat))” for everyone.") }
        if !forAll, !raw.bool("can_be_deleted_only_for_self") { throw McpError("The history of “\(change.reader.title(chat))” can't be cleared only for the user.") }
        let approved = try await change.confirm(alkuL("Очистить историю чата?", "Clear the Chat's History?"), alkuL("Очистить", "Clear"), chats: [chat], [change.place(chat), McpWriteMessages.forWhom(forAll)], note: alkuL("Все сообщения чата удалятся без возможности вернуть.", "All the chat's messages are deleted and can't be brought back."))
        try await approved.send("deleteChatHistory", ["chat_id": chat, "remove_from_chat_list": false, "revoke": forAll])
        return ["cleared": change.reader.json(chat), "for_everyone": forAll]
    }

    static func deleteChat(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), forAll = change.arguments.flag("for_everyone"), json = change.reader.json(chat), kind = change.reader.kind(chat), isGroup = ["group", "channel"].contains(kind)
        guard kind != "saved" else { throw McpError("Saved Messages can't be deleted from here; clear_history empties it.") }
        if forAll {
            guard isGroup, try await change.group().rights.canDelete else { throw McpError("Only the owner of a group or channel can delete it for everyone.") }
            let approved = try await change.confirm(alkuL("Удалить чат для всех?", "Delete the Chat for Everyone?"), alkuL("Удалить для всех", "Delete for Everyone"), chats: [chat], [change.place(chat), McpWriteMessages.forWhom(true)], note: alkuL("Чат и все его сообщения пропадут у всех участников навсегда.", "The chat and all its messages are gone for every member, for good."))
            try await approved.send("deleteChat", ["chat_id": chat])
        } else {
            let approved = try await change.confirm(isGroup ? alkuL("Покинуть и удалить чат?", "Leave and Delete the Chat?") : alkuL("Удалить чат?", "Delete the Chat?"), isGroup ? alkuL("Покинуть", "Leave") : alkuL("Удалить", "Delete"), chats: [chat], [change.place(chat), McpWriteMessages.forWhom(false)],
                                                    note: isGroup ? alkuL("Вы выйдете из чата, у остальных он останется.", "You leave the chat; the others keep it.") : alkuL("Чат и его сообщения пропадут из вашего списка.", "The chat and its messages are gone from your list."))
            try await approved.account.removeChat(chat)
        }
        return ["deleted": json, "for_everyone": forAll]
    }

    static func autoDelete(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), seconds = change.arguments.number("seconds", 0)
        let approved = try await change.confirm(seconds == 0 ? alkuL("Выключить автоудаление?", "Turn Auto-Delete Off?") : alkuL("Включить автоудаление?", "Turn Auto-Delete On?"), seconds == 0 ? alkuL("Выключить", "Turn Off") : alkuL("Включить", "Turn On"), isDestructive: seconds != 0, chats: [chat],
                                                [change.place(chat), McpChange.fact("Удалять через", "Delete after", McpChange.span(seconds))], note: seconds == 0 ? "" : alkuL("Новые сообщения будут удаляться у всех в этом чате.", "New messages delete themselves for everyone in the chat."))
        try await approved.send("setChatMessageAutoDeleteTime", ["chat_id": chat, "message_auto_delete_time": seconds])
        return ["chat": change.reader.json(chat), "auto_delete_seconds": seconds]
    }

    static func defaultAutoDelete(_ change: McpChange) async throws -> Any {
        let current = Int(try await change.read("getDefaultMessageAutoDeleteTime").int("time") ?? 0)
        guard let seconds = change.arguments.number("seconds") else { return ["seconds": current, "note": "The timer of chats started from now on; 0 is off."] }
        guard seconds != current else { return ["seconds": seconds, "changed": false] }
        let approved = try await change.confirm(alkuL("Изменить автоудаление в новых чатах?", "Change Auto-Delete in New Chats?"), alkuL("Изменить", "Change"), isDestructive: seconds != 0, chats: [], [McpChange.fact("Удалять через", "Delete after", McpChange.span(seconds)), McpChange.fact("Сейчас", "Now", McpChange.span(current))])
        try await approved.send("setDefaultMessageAutoDeleteTime", ["message_auto_delete_time": ["@type": "messageAutoDeleteTime", "time": seconds] as [String: Any]])
        return ["seconds": seconds, "changed": true]
    }

    static func clearSearches(_ change: McpChange) async throws -> Any {
        let approved = try await change.confirm(alkuL("Очистить недавние в поиске?", "Clear Recent Searches?"), alkuL("Очистить", "Clear"), isDestructive: true, chats: [])
        try await approved.send("clearRecentlyFoundChats")
        return ["cleared": true]
    }

    /// Call by call and not with deleteAllCallMessages: calls in closed chats stay.
    static func clearCalls(_ change: McpChange) async throws -> Any {
        let forAll = change.arguments.flag("for_everyone")
        var calls: [Int64: [Int64]] = [:], order: [Int64] = [], offset = "", count = 0
        for _ in 0..<50 {
            let page = try await change.read("searchCallMessages", ["offset": offset, "limit": 100, "only_missed": false])
            for message in page.objects("messages") where !change.access.isClosed(message) {
                guard let chat = message.int("chat_id"), let id = message.int("id") else { continue }
                if calls[chat] == nil { order.append(chat) }
                calls[chat, default: []].append(id)
                count += 1
            }
            offset = page.string("next_offset") ?? ""
            if offset.isEmpty { break }
        }
        guard count > 0 else { return ["cleared": true, "for_everyone": forAll] }
        let approved = try await change.confirm(alkuL("Удалить историю звонков?", "Delete the Call History?"), alkuL("Удалить", "Delete"), chats: order, [McpChange.fact("Звонков", "Calls", String(count)), McpChange.fact("Чаты", "Chats", change.list(order)), McpWriteMessages.forWhom(forAll)])
        for chat in order {
            let ids = calls[chat] ?? []
            for start in stride(from: 0, to: ids.count, by: 100) { try await approved.send("deleteMessages", ["chat_id": chat, "message_ids": Array(ids[start..<min(ids.count, start + 100)]), "revoke": forAll]) }
        }
        return ["cleared": true, "for_everyone": forAll]
    }

    // MARK: Looks

    static func setTheme(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), clear = change.arguments.flag("clear"), emoji = change.arguments.text("emoji")
        guard clear != (emoji != nil) else { throw McpError("Pass emoji or clear: true.") }
        if let emoji {
            let known = change.store.latest["updateEmojiChatThemes"]?.objects("chat_themes").compactMap { $0.string("name") } ?? []
            guard known.isEmpty || known.contains(emoji) else { throw McpError("There is no such theme. Themes: \(known.joined(separator: " ")).") }
        }
        let approved = try await change.confirm(clear ? alkuL("Убрать тему чата?", "Remove the Chat's Theme?") : alkuL("Сменить тему чата?", "Change the Chat's Theme?"), clear ? alkuL("Убрать", "Remove") : alkuL("Сменить", "Change"), chats: [chat], [change.place(chat)] + (emoji.map { [McpChange.fact("Тема", "Theme", $0)] } ?? []), note: alkuL("Собеседник тоже увидит её.", "The other person sees it too."))
        var fields: [String: Any] = ["chat_id": chat]
        if let emoji { fields["theme"] = ["@type": "inputChatThemeEmoji", "name": emoji] }
        try await approved.send("setChatTheme", fields)
        return ["chat": change.reader.json(chat), "theme": emoji as Any? ?? NSNull()]
    }

    static func hex(_ text: String) throws -> Int {
        let digits = text.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard digits.count == 6, let color = Int(digits, radix: 16) else { throw McpError("“\(McpText.line(text, limit: 20))” isn't a color such as #1E88E5.") }
        return color
    }

    static func setWallpaper(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), both = change.arguments.flag("for_both"), kind = change.reader.kind(chat)
        guard [change.arguments.flag("clear"), change.arguments.has("slug"), change.arguments.has("colors")].filter({ $0 }).count == 1 else { throw McpError("Pass one of slug, colors or clear.") }
        if both, kind != "user" { throw McpError("for_both works in a one-to-one chat with a person.") }
        if ["group", "channel"].contains(kind) { let (id, rights) = try await change.group(); try change.require(rights.has("changeInfo"), "change the wallpaper", in: id) }
        var fields: [String: Any] = ["chat_id": chat, "dark_theme_dimming": 0, "only_for_self": kind == "user" && !both]
        let shown: String
        if change.arguments.flag("clear") {
            let approved = try await change.confirm(alkuL("Убрать обои чата?", "Remove the Chat's Wallpaper?"), alkuL("Убрать", "Remove"), chats: [chat], [change.place(chat)])
            try await approved.send("deleteChatBackground", ["chat_id": chat, "restore_previous": false])
            return ["chat": change.reader.json(chat), "wallpaper": "none"]
        }
        if let given = change.arguments.text("slug") {
            let slug = given.split(separator: "/").last.map { String($0.prefix { $0 != "?" }) } ?? ""
            let found = try await change.read("searchBackground", ["name": slug])
            fields["background"] = ["@type": "inputBackgroundRemote", "background_id": found.string("id") ?? String(found.int("id") ?? 0)]
            if let type = found.object("type") { fields["type"] = type.fields }
            shown = slug
        } else {
            let colors = try (change.arguments.text("colors") ?? "").split(separator: ",").map { try hex(String($0)) }
            guard (1...4).contains(colors.count) else { throw McpError("colors is one to four colors.") }
            let fill: [String: Any] = colors.count == 1 ? ["@type": "backgroundFillSolid", "color": colors[0]]
                : colors.count == 2 ? ["@type": "backgroundFillGradient", "top_color": colors[0], "bottom_color": colors[1], "rotation_angle": 0] : ["@type": "backgroundFillFreeformGradient", "colors": colors]
            fields["type"] = ["@type": "backgroundTypeFill", "fill": fill] as [String: Any]
            shown = colors.map { String(format: "#%06X", $0) }.joined(separator: ",")
        }
        let approved = try await change.confirm(alkuL("Сменить обои чата?", "Change the Chat's Wallpaper?"), alkuL("Сменить", "Change"), chats: [chat], [change.place(chat), McpChange.fact("Обои", "Wallpaper", shown), McpChange.fact("Кто увидит", "Who sees it", fields["only_for_self"] as? Bool == true ? alkuL("только вы", "only you") : alkuL("все в чате", "everyone in the chat"))])
        try await approved.send("setChatBackground", fields)
        return ["chat": change.reader.json(chat), "wallpaper": shown]
    }

    static func dismissBar(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat()
        guard change.store.chats[chat]?.raw.object("action_bar") != nil else { throw McpError("“\(change.reader.title(chat))” has no bar at its top.") }
        let approved = try await change.confirm(alkuL("Закрыть плашку чата?", "Close the Chat's Bar?"), alkuL("Закрыть", "Close"), chats: [chat], [change.place(chat)])
        try await approved.account.removeActionBar(chat)
        return ["chat": change.reader.json(chat), "bar": "closed"]
    }

    static func importChat(_ change: McpChange) async throws -> Any {
        var chat = try await change.chat()
        let file = try change.file(types: ["txt"]), kind = change.reader.kind(chat)
        guard ["user", "group"].contains(kind) else { throw McpError("Messages are imported into a chat with a person or a group.") }
        if kind == "group" { let (id, rights) = try await change.group(); try change.require(rights.isAdmin && rights.canChangeInfo, "import messages", in: id) }
        let warning = try await change.read("getMessageImportConfirmationText", ["chat_id": chat]).string("text") ?? ""
        let approved = try await change.confirm(alkuL("Импортировать переписку?", "Import the Chat?"), alkuL("Импортировать", "Import"), isDestructive: true, chats: [chat], [change.to(chat)] + change.about(file), note: [McpText.line(warning, limit: 400), alkuL("Файл уйдёт в Telegram, и его сообщения появятся у всех в чате.", "The file goes to Telegram and its messages appear for everyone in the chat.")].filter { !$0.isEmpty }.joined(separator: "\n"))
        let path = try await mcpInBackground { try file.copy() }
        let head = try await mcpInBackground { () -> String in
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            return String(decoding: try handle.read(upToCount: 16 << 10) ?? Data(), as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).prefix(100).joined(separator: "\n")
        }
        guard try await approved.send("getMessageFileType", ["message_file_head": head]).type != "messageFileTypeUnknown" else { throw McpError("Telegram doesn't know this kind of export.") }
        if kind == "group" { chat = try await approved.account.supergroupChat(chat) }
        try await approved.send("importMessages", ["chat_id": chat, "message_file": ["@type": "inputFileLocal", "path": path], "attached_files": [Any]()])
        return ["chat": change.reader.json(chat), "imported": true, "note": "Telegram adds the messages over the next minutes; media files aren't imported."]
    }

    static func nameTag(_ change: McpChange) async throws -> Any {
        let emoji = change.arguments.text("emoji") ?? "", title = try change.text("title", limit: 12, required: false)
        guard let tag = try await change.read("getSavedMessagesTags", ["saved_messages_topic_id": 0]).objects("tags").first(where: { $0.object("tag").flatMap(MessageReactions.key)?.replacingOccurrences(of: "\u{FE0F}", with: "") == emoji.replacingOccurrences(of: "\u{FE0F}", with: "") })?.object("tag") else {
            throw McpError("Saved Messages has no tag \(McpText.line(emoji, limit: 20)): saved_tags has them.")
        }
        let approved = try await change.confirm(title == nil ? alkuL("Убрать имя метки?", "Remove the Tag's Name?") : alkuL("Назвать метку?", "Name the Tag?"), title == nil ? alkuL("Убрать", "Remove") : alkuL("Назвать", "Name It"), chats: [], [McpChange.fact("Метка", "Tag", emoji)] + (title.map { [McpChange.fact("Имя", "Name", $0)] } ?? []))
        try await approved.send("setSavedMessagesTagLabel", ["tag": tag.fields, "label": title ?? ""])
        return ["emoji": emoji, "title": title as Any? ?? NSNull()]
    }

    // MARK: One chat's settings

    private static let settingTitles: KeyValuePairs = [
        "notify_previews": ("Текст в уведомлениях", "Message previews"), "notify_sound": ("Звук уведомлений", "Notification sound"), "story_alerts": ("Уведомления об историях", "Story alerts"),
        "protect_content": ("Запрет копирования", "Restrict saving and forwarding"), "auto_translate": ("Автоперевод для подписчиков", "Automatic translation"), "join_to_send": ("Писать могут только участники", "Only members can send"),
        "join_requests": ("Заявки на вступление", "Admins approve new members"), "anti_spam": ("Агрессивный антиспам", "Aggressive anti-spam"), "reactions": ("Реакции", "Allowed reactions"), "discussion_group": ("Группа обсуждения", "Discussion group"),
    ]
    private static let settingChoices = ["notify_previews": ["show", "hide", "default"], "notify_sound": ["default", "none"], "story_alerts": ["on", "off", "default"]]

    private static func current(_ change: McpChange, _ chat: Int64) async throws -> [String: Any] {
        let raw = try await change.read("getChat", ["chat_id": chat]), own = raw.object("notification_settings"), kind = change.reader.kind(chat)
        var result: [String: Any] = [
            "notify_previews": own?.bool("use_default_show_preview") != false ? "default" : own?.bool("show_preview") == true ? "show" : "hide",
            "notify_sound": own?.bool("use_default_sound") == false && String(describing: own?["sound_id"] ?? "") == "0" ? "none" : "default",
        ]
        if ["user", "channel"].contains(kind) { result["story_alerts"] = own?.bool("use_default_mute_stories") != false ? "default" : own?.bool("mute_stories") == true ? "off" : "on" }
        if kind == "user" { result["protect_content"] = raw.bool("has_protected_content") }
        guard ["group", "channel"].contains(kind) else { return result }
        let (_, rights) = try await change.group()
        if rights.kind == .basicGroup { if rights.isCreator { result["protect_content"] = raw.bool("has_protected_content") }; return result }
        guard rights.has("changeInfo"), let group = change.reader.supergroup(chat) else { return result }
        let full = try await change.read("getSupergroupFullInfo", ["supergroup_id": rights.groupId]), reactions = raw.object("available_reactions")
        result["protect_content"] = raw.bool("has_protected_content")
        let list = reactions?.objects("reactions").compactMap { $0.string("emoji") } ?? []
        result["reactions"] = reactions?.type == "chatAvailableReactionsAll" ? "all" as Any : reactions?.objects("reactions").isEmpty != false ? "none" : list
        if rights.isChannel {
            result["auto_translate"] = group.bool("has_automatic_translation")
            let linked = full.int("linked_chat_id") ?? 0
            result["discussion_group"] = linked == 0 ? "none" : change.access.isClosed(linked) ? "closed to AI tools" : String(linked)
        } else {
            result["join_to_send"] = group.bool("join_to_send_messages")
            result["join_requests"] = group.bool("join_by_request")
            if rights.canRestrict { result["anti_spam"] = full.bool("has_aggressive_anti_spam_enabled") }
        }
        return result
    }

    private static func shown(_ value: Any?) -> String {
        if let flag = value as? Bool { return flag ? "on" : "off" }
        return (value as? [String])?.joined(separator: " ") ?? value.map { "\($0)" } ?? ""
    }

    private static func setting(_ change: McpChange, _ key: String, _ raw: Any) async throws -> Any {
        if let choices = settingChoices[key] {
            guard let text = (raw as? String)?.lowercased(), choices.contains(text) else { throw McpError("\(key) is \(choices.joined(separator: ", ")).") }
            return text
        }
        switch key {
        case "reactions":
            if let list = raw as? [Any] {
                let emoji = list.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }
                guard !emoji.isEmpty, emoji.count == list.count, emoji.count <= 100, emoji.allSatisfy({ $0.count == 1 }) else { throw McpError("reactions is all, none, or a list of emoji.") }
                return emoji
            }
            guard let text = (raw as? String)?.lowercased(), ["all", "none"].contains(text) else { throw McpError("reactions is all, none, or a list of emoji.") }
            return text
        case "discussion_group":
            guard let text = (raw as? String) ?? (raw as? NSNumber).map({ $0.stringValue }) else { throw McpError("discussion_group is a group or none.") }
            if text.lowercased() == "none" { return "none" }
            let group = try await change.peer(called: text)
            guard change.reader.kind(group) == "group" else { throw McpError("“\(change.reader.title(group))” is not a group.") }
            return String(group)
        default:
            if let flag = raw as? Bool { return flag }
            switch (raw as? String)?.lowercased() {
            case "true", "on": return true
            case "false", "off": return false
            default: throw McpError("\(key) is true or false.")
            }
        }
    }

    static func settings(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), now = try await current(change, chat)
        var given = change.arguments.object("settings") ?? [:]
        for (key, _) in settingTitles { if let value = change.arguments.any(key) { given[key] = value } }
        guard !given.isEmpty else { return ["chat": change.reader.json(chat), "settings": now, "note": "Pass a key from settings with a new value to change it; keys missing there aren't available in this chat or need admin rights."] }
        if let unknown = given.keys.first(where: { now[$0] == nil }) { throw McpError("\(McpText.line(unknown, limit: 40)) isn't available in this chat. It has: \(now.keys.sorted().joined(separator: ", ")).") }
        var wanted: [(key: String, value: Any)] = [], facts = [change.place(chat)], touched = [chat]
        for (key, title) in settingTitles {
            guard let raw = given[key] else { continue }
            let value = try await setting(change, key, raw)
            if shown(value) == shown(now[key]) { continue }
            wanted.append((key, value))
            let group = key == "discussion_group" ? (value as? String).flatMap { Int64($0) } : nil
            if let group { touched.append(group) }
            facts.append(McpChange.fact(title.0, title.1, group.map(change.described) ?? shown(value)))
        }
        guard !wanted.isEmpty else { return ["chat": change.reader.json(chat), "settings": now, "changed": false] }
        let approved = try await change.confirm(alkuL("Изменить настройки чата?", "Change the Chat's Settings?"), alkuL("Изменить", "Change"), chats: touched, facts), account = approved.account
        for (key, value) in wanted {
            let text = value as? String ?? "", isOn = value as? Bool ?? false, group = change.reader.supergroup(chat)?.int("id") ?? 0
            switch key {
            case "notify_previews": try await approved.send("setChatNotificationSettings", notifications(change, chat, ["use_default_show_preview": text == "default", "show_preview": text != "hide"]))
            case "notify_sound": try await approved.send("setChatNotificationSettings", notifications(change, chat, ["use_default_sound": text == "default", "sound_id": "0"]))
            case "story_alerts": try await approved.send("setChatNotificationSettings", notifications(change, chat, ["use_default_mute_stories": text == "default", "mute_stories": text == "off"]))
            case "protect_content": try await account.setProtectedContent(chat, isOn)
            case "auto_translate": try await approved.send("toggleSupergroupHasAutomaticTranslation", ["supergroup_id": group, "has_automatic_translation": isOn])
            case "join_to_send": try await account.setJoinToSend(chat, isOn)
            case "join_requests": try await account.setJoinByRequest(chat, isOn)
            case "anti_spam": try await account.setAntiSpam(chat, isOn)
            case "reactions":
                let limit = max(1, Int(change.store.chats[chat]?.raw.object("available_reactions")?.int("max_reaction_count") ?? 11))
                try await account.setReactions(chat, text == "all" ? nil : (value as? [String] ?? []).map { ["@type": "reactionTypeEmoji", "emoji": $0] }, limit: limit)
            default: try await account.setDiscussion(channel: chat, group: Int64(text) ?? 0)
            }
        }
        var after = now
        for (key, value) in wanted { after[key] = value }
        return ["chat": change.reader.json(chat), "settings": after, "changed": true]
    }

    static func archiveSettings(_ change: McpChange) async throws -> Any {
        let keys = [("auto_archive_non_contacts", "archive_and_mute_new_chats_from_unknown_users", alkuL("Архивировать чаты от незнакомых", "Archive chats from non-contacts")), ("keep_unmuted", "keep_unmuted_chats_archived", alkuL("Оставлять в архиве чаты со звуком", "Keep unmuted chats archived")), ("keep_folders", "keep_chats_from_folders_archived", alkuL("Оставлять в архиве чаты из папок", "Keep chats in folders archived"))]
        let now = try await change.read("getArchiveChatListSettings")
        var fields: [String: Any] = ["@type": "archiveChatListSettings"], json: [String: Any] = [:], facts: [McpChange.Fact] = []
        for (name, field, title) in keys {
            let value = change.arguments.optionalFlag(name) ?? now.bool(field)
            fields[field] = value
            json[name] = value
            if value != now.bool(field) { facts.append(.init(title: title, value: McpChange.onOff(value))) }
        }
        guard !facts.isEmpty else { return json.merging(["note": "Pass auto_archive_non_contacts, keep_unmuted or keep_folders to change them."]) { $1 } }
        let approved = try await change.confirm(alkuL("Изменить настройки архива?", "Change the Archive Settings?"), alkuL("Изменить", "Change"), chats: [], facts)
        try await approved.send("setArchiveChatListSettings", ["settings": fields])
        return json
    }

    static func frequent(_ change: McpChange) async throws -> Any {
        let category: [String: Any] = ["@type": "topChatCategoryUsers"], isOff = change.store.options["disable_top_chats"] as? Bool == true
        if let enabled = change.arguments.optionalFlag("enabled") {
            guard enabled == isOff else { return ["enabled": enabled] }
            let approved = try await change.confirm(enabled ? alkuL("Включить частые контакты?", "Turn Frequent Contacts On?") : alkuL("Выключить частые контакты?", "Turn Frequent Contacts Off?"), enabled ? alkuL("Включить", "Turn On") : alkuL("Выключить", "Turn Off"), isDestructive: !enabled, chats: [], note: enabled ? "" : alkuL("Их список очистится.", "Their list is cleared."))
            try await approved.send("setOption", ["name": "disable_top_chats", "value": ["@type": "optionValueBoolean", "value": !enabled] as [String: Any]])
            return ["enabled": enabled]
        }
        if isOff { return ["enabled": false, "note": "Frequent contacts are off. Pass enabled: true to turn them on."] }
        guard change.arguments.has("remove") else {
            let people = try await change.read("getTopChats", ["category": category, "limit": 30]).ids("chat_ids").filter { !change.access.isClosed($0) }
            return ["enabled": true, "count": people.count, "people": people.map(change.reader.json)]
        }
        let chat = try await change.chat("remove")
        let approved = try await change.confirm(alkuL("Убрать из частых контактов?", "Remove from Frequent Contacts?"), alkuL("Убрать", "Remove"), isDestructive: true, chats: [chat], [change.place(chat)])
        try await approved.send("removeTopChat", ["category": category, "chat_id": chat])
        return ["removed": change.reader.json(chat)]
    }

    static func businessBot(_ change: McpChange) async throws -> Any {
        let chat = try await change.personalChat(), bar = change.store.chats[chat]?.raw.object("business_bot_manage_bar"), action = change.arguments.text("action") ?? "status"
        guard let bar, let bot = bar.int("bot_user_id") else {
            if action == "status" { return ["chat": change.reader.json(chat), "bot": NSNull(), "note": "No business bot answers in this chat."] }
            throw McpError("No business bot answers in this chat.")
        }
        if action == "status" { return ["chat": change.reader.json(chat), "bot": change.reader.identity(bot), "paused": bar.bool("is_bot_paused"), "can_reply": bar.bool("can_bot_reply")] }
        let words = ["pause": (alkuL("Приостановить бота в чате?", "Pause the Bot in the Chat?"), alkuL("Приостановить", "Pause")), "resume": (alkuL("Продолжить работу бота в чате?", "Resume the Bot in the Chat?"), alkuL("Продолжить", "Resume")), "remove": (alkuL("Убрать бота из чата?", "Remove the Bot from the Chat?"), alkuL("Убрать", "Remove"))][action]!
        let approved = try await change.confirm(words.0, words.1, isDestructive: action == "remove", chats: [chat], [change.place(chat), McpChange.fact("Бот", "Bot", change.described(bot))])
        if action == "remove" { try await approved.send("removeBusinessConnectedBotFromChat", ["chat_id": chat]) } else { try await approved.send("toggleBusinessConnectedBotChatIsPaused", ["chat_id": chat, "is_paused": action == "pause"]) }
        return ["chat": change.reader.json(chat), "bot": change.reader.identity(bot), "done": action]
    }
}

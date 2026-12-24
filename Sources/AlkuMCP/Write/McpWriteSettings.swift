import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import TDClient

/// Notifications, looks, storage and the other settings. What is kept on this computer only is set by the window
/// (`McpHost.actions`, Sources/alkugram/McpWrite+Host.swift).
@MainActor
enum McpWriteSettings {
    nonisolated static let group = McpToolGroup(changes: [
        "set_notifications": notifications, "set_reaction_notifications": reactions, "notification_sounds": sounds, "set_app_appearance": appearance, "set_app_language": language,
        "set_app_settings": appSettings, "saved_messages_view": savedView, "clear_cache": clearCache, "set_keep_media": keepMedia, "set_auto_download": autoDownload,
        "network_usage": networkUsage, "chat_translation": translation, "do_not_translate": doNotTranslate,
    ])

    // MARK: Notifications

    static func notifications(_ change: McpChange) async throws -> Any {
        let arguments = change.arguments, enabled = arguments.optionalFlag("enabled"), previews = arguments.optionalFlag("previews"), joined = arguments.optionalFlag("contacts_joined")
        var facts: [McpChange.Fact] = [], scope: [String: Any]?, settings: [String: Any] = [:]
        if enabled != nil || previews != nil {
            let all = ["private": ("notificationSettingsScopePrivateChats", ("все личные чаты", "all private chats")), "groups": ("notificationSettingsScopeGroupChats", ("все группы", "all groups")), "channels": ("notificationSettingsScopeChannelChats", ("все каналы", "all channels"))]
            guard let wanted = arguments.text("scope").flatMap({ all[$0] }) else { throw McpError("enabled and previews need scope: private, groups or channels.") }
            scope = ["@type": wanted.0]
            settings = try await change.read("getScopeNotificationSettings", ["scope": scope!]).fields
            settings["@type"] = "scopeNotificationSettings"
            facts.append(McpChange.fact("Где", "Where", alkuL(wanted.1.0, wanted.1.1)))
            if let enabled { settings["mute_for"] = enabled ? 0 : Int(Int32.max); facts.append(McpChange.fact("Уведомления", "Notifications", McpChange.onOff(enabled))) }
            if let previews { settings["show_preview"] = previews; facts.append(McpChange.fact("Текст сообщений в уведомлениях", "Message previews", McpChange.onOff(previews))) }
        }
        if let joined { facts.append(McpChange.fact("Когда контакт появился в Telegram", "When a contact joins Telegram", McpChange.onOff(joined))) }
        guard !facts.isEmpty else { throw McpError("Pass scope with enabled or previews, or contacts_joined.") }
        let approved = try await change.confirm(alkuL("Изменить уведомления?", "Change Notifications?"), alkuL("Изменить", "Change"), chats: [], facts)
        if let scope { try await approved.send("setScopeNotificationSettings", ["scope": scope, "notification_settings": settings]) }
        if let joined { try await approved.send("setOption", ["name": "disable_contact_registered_notifications", "value": ["@type": "optionValueBoolean", "value": !joined] as [String: Any]]) }
        return ["changed": true]
    }

    static func reactions(_ change: McpChange) async throws -> Any {
        let arguments = change.arguments
        guard arguments.has("messages") || arguments.has("stories") else { throw McpError("Pass messages or stories.") }
        guard var settings = change.store.latest["updateReactionNotificationSettings"]?.object("notification_settings")?.fields else { throw McpError("AlkuGram doesn't know these settings yet. Try again.") }
        settings["@type"] = "reactionNotificationSettings"
        let sources = ["nobody": ("None", ("ничьи", "nobody's")), "contacts": ("Contacts", ("только контактов", "contacts' only")), "everyone": ("All", ("всех", "everyone's"))]
        var facts: [McpChange.Fact] = [], result: [String: Any] = ["changed": true]
        for (name, field, title) in [("messages", "message_reaction_source", alkuL("Реакции на сообщения", "Reactions to messages")), ("stories", "story_reaction_source", alkuL("Реакции на истории", "Reactions to stories"))] {
            guard let value = arguments.text(name), let source = sources[value] else { continue }
            settings[field] = ["@type": "reactionNotificationSource" + source.0]
            facts.append(.init(title: title, value: alkuL(source.1.0, source.1.1)))
            result[name] = value
        }
        let approved = try await change.confirm(alkuL("Изменить уведомления о реакциях?", "Change Reaction Notifications?"), alkuL("Изменить", "Change"), chats: [], facts)
        try await approved.send("setReactionNotificationSettings", ["notification_settings": settings])
        return result
    }

    static func sounds(_ change: McpChange) async throws -> Any {
        let arguments = change.arguments, action = arguments.text("action") ?? "list", all = try await change.read("getSavedNotificationSounds").objects("notification_sounds")
        func id(_ sound: TDObject) -> String { sound.string("id") ?? String(sound.int("id") ?? 0) }
        func json(_ sound: TDObject) -> [String: Any] {
            var item: [String: Any] = ["id": id(sound), "title": sound.string("title") ?? ""]
            if let seconds = sound.int("duration"), seconds > 0 { item["seconds"] = seconds }
            return item
        }
        func sound() throws -> TDObject {
            let asked = arguments.text("sound") ?? ""
            guard let found = all.first(where: { id($0) == asked }) ?? all.first(where: { $0.string("title")?.lowercased() == asked.lowercased() }) else { throw McpError("sound is an id or title of: \(all.isEmpty ? "none saved yet" : all.compactMap { $0.string("title") }.joined(separator: ", ")).") }
            return found
        }
        func fact(_ sound: TDObject) -> McpChange.Fact { McpChange.fact("Звук", "Sound", McpText.line(sound.string("title") ?? "") + " · " + id(sound)) }
        let limit = (change.store.options["notification_sound_size_max"] as? NSNumber)?.intValue ?? 307_200
        switch action {
        case "save":
            let (chat, _, _, message) = try await change.target()
            guard let content = message.object("content"), let audio = content.object("audio")?.object("audio") ?? content.object("voice_note")?.object("voice"), let file = audio.int("id") else { throw McpError("This message has no audio.") }
            guard (audio.int("size") ?? 0) <= limit else { throw McpError("A notification sound is at most \(limit / 1024) KB.") }
            let approved = try await change.confirm(alkuL("Сохранить звук уведомлений?", "Save a Notification Sound?"), alkuL("Сохранить", "Save"), isDestructive: false, chats: [chat], [change.place(chat), change.about(message)])
            try await approved.send("addSavedNotificationSound", ["sound": ["@type": "inputFileId", "id": file] as [String: Any]])
            return ["saved": true, "sounds": try await change.read("getSavedNotificationSounds").objects("notification_sounds").map(json)]
        case "upload":
            let file = try change.file(types: ["mp3", "ogg"], limit: 1 << 20)
            guard file.size <= limit else { throw McpError("A notification sound is at most \(limit / 1024) KB.") }
            let approved = try await change.confirm(alkuL("Добавить звук уведомлений?", "Add a Notification Sound?"), alkuL("Добавить", "Add"), isDestructive: false, chats: [], change.about(file))
            let path = try await mcpInBackground { try file.copy() }
            return ["sound": json(try await approved.send("addSavedNotificationSound", ["sound": ["@type": "inputFileLocal", "path": path]]))]
        case "delete":
            let found = try sound()
            let approved = try await change.confirm(alkuL("Удалить звук уведомлений?", "Delete the Notification Sound?"), alkuL("Удалить", "Delete"), chats: [], [fact(found)])
            try await approved.send("removeSavedNotificationSound", ["notification_sound_id": id(found)])
            return ["deleted": json(found)]
        case "use":
            let chat = try await change.chat(), found = try sound()
            let approved = try await change.confirm(alkuL("Изменить звук чата?", "Change the Chat's Sound?"), alkuL("Изменить", "Change"), isDestructive: false, chats: [chat], [change.place(chat), fact(found)])
            try await approved.send("setChatNotificationSettings", McpWriteChats.notifications(change, chat, ["use_default_sound": false, "sound_id": id(found)]))
            return ["chat": change.reader.json(chat), "sound": json(found)]
        default:
            return ["sounds": all.map(json), "note": "use sets one for a chat; chat_settings notify_sound sets default or none."]
        }
    }

    // MARK: This program

    private static let themes = ["dayClassic": "Classic", "day": "Day", "nightAccent": "Night", "monochrome": "Monochrome", "monochromeDark": "Monochrome Dark"]

    static func appearance(_ change: McpChange) async throws -> Any {
        let arguments = change.arguments, look = AppearanceSettings(change.service.settings.settings)
        var fields: [String: Any] = [:], facts: [McpChange.Fact] = []
        func theme(_ name: String) throws -> (id: String, title: String)? {
            guard let id = arguments.text(name) else { return nil }
            guard let palette = look.colors(id) else { throw McpError("\(name) is an id from app_appearance's themes; themes from links aren't on Linux.") }
            return (id, themes[id] ?? palette.name)
        }
        guard !arguments.has("theme") || !arguments.has("mode") else { throw McpError("theme already picks a day or night look; leave out mode.") }
        if let theme = try theme("theme") { fields["theme"] = theme.id; facts.append(McpChange.fact("Тема", "Theme", theme.title)) }
        if let mode = arguments.text("mode") {
            fields["mode"] = mode
            facts.append(McpChange.fact("Режим", "Mode", ["day": alkuL("дневной", "day"), "night": alkuL("ночной", "night"), "system": alkuL("как в системе", "follows the system")][mode] ?? mode))
        }
        if let size = arguments.number("font_size") { fields["font_size"] = size; facts.append(McpChange.fact("Размер текста", "Text size", String(size))) }
        if let bubbles = arguments.optionalFlag("bubbles") { fields["bubbles"] = bubbles; facts.append(McpChange.fact("Пузыри сообщений", "Message bubbles", McpChange.onOff(bubbles))) }
        func color(_ text: String) throws -> String {
            String(format: "#%06X", try McpWriteChats.hex(text))
        }
        guard !arguments.has("accent") || !arguments.has("accent_color") else { throw McpError("Pass accent (an index) or accent_color, not both.") }
        guard !arguments.has("bubble_colors") || arguments.has("accent_color") else { throw McpError("bubble_colors goes with accent_color.") }
        if let accent = arguments.number("accent") { fields["accent"] = accent; facts.append(McpChange.fact("Акцентный цвет", "Accent color", "№ \(accent)")) }
        if let accent = arguments.text("accent_color") {
            let hex = try color(accent), bubbles = try arguments.texts("bubble_colors").map(color)
            guard bubbles.count <= 4 else { throw McpError("bubble_colors is one to four colors.") }
            fields["accent_color"] = hex
            fields["bubble_colors"] = bubbles
            facts.append(McpChange.fact("Акцентный цвет", "Accent color", ([hex] + (bubbles.isEmpty ? [] : [alkuL("пузыри: ", "bubbles: ") + bubbles.joined(separator: " ")])).joined(separator: " · ")))
        }
        guard arguments.has("night_from") == arguments.has("night_to") else { throw McpError("Pass night_from and night_to together, as hours 0 to 23.") }
        if let from = arguments.number("night_from"), let to = arguments.number("night_to") {
            guard from != to else { throw McpError("night_from and night_to are different hours.") }
            guard !arguments.has("mode") else { throw McpError("night_from and night_to switch to the scheduled mode; leave out mode.") }
            fields["night_from"] = from
            fields["night_to"] = to
            facts.append(McpChange.fact("Ночная тема", "Night theme", "\(from):00–\(to):00"))
        }
        if arguments.text("night_theme") == "system" { fields["night_theme"] = "nightAccent"; facts.append(McpChange.fact("Тема ночью", "Theme at night", "Night")) }
        else if let theme = try theme("night_theme") {
            guard look.colors(theme.id)?.isDark == true else { throw McpError("night_theme is a dark theme.") }
            fields["night_theme"] = theme.id
            facts.append(McpChange.fact("Тема ночью", "Theme at night", theme.title))
        }
        guard !fields.isEmpty else { throw McpError("Pass theme, mode, font_size, bubbles, accent, accent_color, night_theme or night_from and night_to.") }
        let approved = try await change.confirm(alkuL("Изменить вид AlkuGram?", "Change How AlkuGram Looks?"), alkuL("Изменить", "Change"), chats: [], facts)
        try await approved.perform("setAppearance", fields)
        // As app_appearance tells it.
        var result = (try? await change.service.host.perform("appearance")) ?? [:]
        result["changed"] = true
        return result
    }

    static func language(_ change: McpChange) async throws -> Any {
        let code = change.arguments.text("language") ?? ""
        guard code.range(of: "^[A-Za-z]{2,8}([-_][A-Za-z0-9]{2,16})*$", options: .regularExpression) != nil else { throw McpError("language is a code from app_language, like en or ru.") }
        let now = try await change.service.host.perform("language"), all = now["available"] as? [[String: Any]] ?? []
        guard let pack = all.first(where: { ($0["code"] as? String)?.lowercased() == code.lowercased() }), let id = pack["code"] as? String else { throw McpError("There is no official language \(code): app_language lists them.") }
        guard now["language"] as? String != id else { return ["language": id, "changed": false] }
        let approved = try await change.confirm(alkuL("Сменить язык AlkuGram?", "Change AlkuGram's Language?"), alkuL("Сменить", "Change"), chats: [], [McpChange.fact("Язык", "Language", [pack["title"] as? String ?? "", pack["native"] as? String ?? "", id].filter { !$0.isEmpty }.joined(separator: " · "))])
        return try await approved.perform("setLanguage", ["language": id])
    }

    struct Setting {
        let key: String, title: (String, String)
        /// nil: a switch.
        var options: [String]?
    }
    /// What `set_app_settings` may change: only how this program looks and behaves. The passcode, access of AI tools, privacy modes of
    /// AlkuGram, proxies and folders of files are never here.
    static let appKeys: [Setting] = [
        .init(key: "power.enabled", title: ("Энергосбережение", "Power saving")), .init(key: "power.lowBattery", title: ("Энергосбережение ниже заряда, %", "Power saving below this battery, %"), options: (1...10).map { String($0 * 10) }),
        .init(key: "power.stickers", title: ("Анимация стикеров", "Sticker animations")), .init(key: "power.emoji", title: ("Анимация эмодзи", "Emoji animations")), .init(key: "power.emoji_effects", title: ("Эффекты эмодзи", "Emoji effects")),
        .init(key: "power.animations", title: ("Анимации интерфейса", "Interface animations")), .init(key: "power.blur", title: ("Размытие", "Blur")),
        .init(key: "stickers.suggest", title: ("Подсказывать стикеры по эмодзи", "Suggest stickers by emoji"), options: ["all", "installed", "none"]), .init(key: "stickers.dynamicOrder", title: ("Наборы стикеров по последнему использованию", "Sort sticker sets by last use")),
        .init(key: "stickers.loop", title: ("Повторять анимацию стикеров", "Loop animated stickers")), .init(key: "stickers.predictEmoji", title: ("Подсказывать эмодзи при наборе", "Suggest emoji while typing")),
        .init(key: "data.autoplayGifs", title: ("Автовоспроизведение GIF", "Autoplay GIFs")), .init(key: "data.autoplayVideos", title: ("Автовоспроизведение видео", "Autoplay videos")), .init(key: "data.preloadVideos", title: ("Предзагрузка видео", "Preload videos")),
        .init(key: "general.emojiReplacements", title: ("Заменять смайлики на эмодзи", "Replace text smileys with emoji")), .init(key: "general.bigEmoji", title: ("Крупные эмодзи", "Large emoji")),
        .init(key: "general.contactsTab", title: ("Вкладка контактов", "Contacts tab")), .init(key: "general.callsTab", title: ("Вкладка звонков", "Calls tab")), .init(key: "general.tray", title: ("Значок в трее", "Tray icon")),
        .init(key: "general.spellWhileTyping", title: ("Проверять правописание", "Check spelling while typing")), .init(key: "general.spellAuto", title: ("Исправлять ошибки", "Correct spelling automatically")),
        .init(key: "general.sendKey", title: ("Отправлять сообщения", "Send messages with"), options: ["enter", "cmdEnter"]), .init(key: "general.doubleClick", title: ("Двойной щелчок по сообщению", "Double click on a message"), options: ["edit", "reply", "forward", "react"]),
        .init(key: "sendLargePhotos", title: ("Отправлять фото в высоком качестве", "Send photos in high quality")), .init(key: "notifications.inAppSounds", title: ("Звуки в приложении", "In-app sounds")), .init(key: "translate.chats", title: ("Предлагать перевод чатов", "Offer to translate chats")),
    ]

    static func appSettings(_ change: McpChange) async throws -> Any {
        let arguments = change.arguments, local = change.service.settings.settings
        var wanted = arguments.object("settings") ?? [:]
        if let key = arguments.text("key") {
            guard let value = arguments.any("value") else { throw McpError("key needs value.") }
            wanted[key] = value
        }
        guard (1...30).contains(wanted.count) else { throw McpError("Pass key and value, or settings: {key: value} (up to 30).") }
        func now(_ setting: Setting) -> Any {
            if setting.options == nil { return setting.key == "translate.chats" ? local.value(setting.key) as? Bool ?? true : local.bool(setting.key) }
            if let number = local.number(setting.key) { return String(Int(number)) }
            return local.string(setting.key) ?? ["general.sendKey": "enter", "general.doubleClick": "reply"][setting.key] ?? ""
        }
        var values: [String: Any] = [:], facts: [McpChange.Fact] = [], shown: [[String: Any]] = []
        for (key, raw) in wanted.sorted(by: { $0.key < $1.key }) {
            guard let setting = appKeys.first(where: { $0.key == key }) else { throw McpError("AI tools can't change \(McpText.line(key, limit: 60)). They can change: \(appKeys.map(\.key).joined(separator: ", ")).") }
            // A JSON true comes as a number too.
            let text = setting.options == nil ? (raw as? Bool).map { $0 ? "true" : "false" } ?? "\(raw)".lowercased() : "\(raw)".trimmingCharacters(in: .whitespaces).lowercased(), title = alkuL(setting.title.0, setting.title.1)
            if let options = setting.options {
                guard let value = options.first(where: { $0.lowercased() == text }) else { throw McpError("\(key) is one of \(options.joined(separator: ", ")).") }
                guard value != now(setting) as? String else { continue }
                values[key] = setting.key == "power.lowBattery" ? Int(value) ?? 100 : value
                facts.append(.init(title: title, value: "\(now(setting)) → \(value)"))
                shown.append(["key": key, "title": setting.title.1, "value": value, "options": options])
            } else {
                let isOn: Bool
                switch text {
                case "true", "on", "yes": isOn = true
                case "false", "off", "no": isOn = false
                default: throw McpError("\(key) is true or false.")
                }
                guard isOn != now(setting) as? Bool else { continue }
                values[key] = isOn
                facts.append(.init(title: title, value: McpChange.onOff(isOn)))
                shown.append(["key": key, "title": setting.title.1, "value": isOn])
            }
        }
        guard !values.isEmpty else { return ["changed": false, "note": "Everything already has these values."] }
        let approved = try await change.confirm(alkuL("Изменить настройки AlkuGram?", "Change AlkuGram's Settings?"), alkuL("Изменить", "Change"), chats: [], facts)
        try await approved.perform("applySettings", ["values": values])
        return ["changed": true, "settings": shown]
    }

    static func savedView(_ change: McpChange) async throws -> Any {
        let view = change.arguments.text("view") ?? ""
        let approved = try await change.confirm(alkuL("Изменить вид «Избранного»?", "Change How Saved Messages Look?"), alkuL("Изменить", "Change"), chats: [], [McpChange.fact("Вид", "View", view == "chats" ? alkuL("по чатам", "by chats") : alkuL("одним списком", "one list"))])
        try await approved.perform("savedMessagesView", ["chats": view == "chats"])
        return ["saved_messages_view": view]
    }

    // MARK: Storage and data

    /// Files of secret chats and passports stay: they may not load again.
    private static let misc = ["VoiceNote", "SelfDestructingVoiceNote", "Thumbnail", "Wallpaper", "NotificationSound", "Unknown", "None"]
    private static let categories = ["photos", "videos", "files", "music", "stickers", "avatars", "stories", "misc"]
    private static func types(_ category: String) -> [String] { category == "misc" ? misc : McpReadSettings.categories[category] ?? [] }

    static func clearCache(_ change: McpChange) async throws -> Any {
        let asked = change.arguments.texts("categories"), names = asked.isEmpty ? categories : categories.filter(asked.contains), types = names.flatMap(types)
        let chat = change.arguments.has("chat") ? try await change.chat() : nil
        // Closed chats are out of reach here too.
        let closed = chat == nil ? change.service.account.client.veil.everyone.union(change.store.chats.keys.filter(change.access.isClosed)).sorted() : []
        func size() async throws -> Int64 {
            var bytes: Int64 = 0
            for entry in try await change.read("getStorageStatistics", ["chat_limit": Int(Int32.max)]).objects("by_chat") {
                let id = entry.int("chat_id") ?? 0
                guard chat == nil ? !closed.contains(id) : id == chat else { continue }
                bytes += entry.objects("by_file_type").filter { types.contains($0.object("file_type")?.type.replacingOccurrences(of: "fileType", with: "") ?? "") }.reduce(0) { $0 + ($1.int("size") ?? 0) }
            }
            // The hidden chats' files are in "other" and stay.
            return chat == nil ? max(0, bytes - change.service.account.client.veil.foldedSize(types.map { "fileType" + $0 })) : bytes
        }
        let bytes = try await size()
        let titles = ["photos": ("фото", "photos"), "videos": ("видео", "videos"), "files": ("файлы", "files"), "music": ("музыка", "music"), "stickers": ("стикеры", "stickers"), "avatars": ("аватары", "avatars"), "stories": ("истории", "stories"), "misc": ("прочее", "other")]
        let approved = try await change.confirm(alkuL("Очистить кэш?", "Clear the Cache?"), alkuL("Очистить", "Clear"), chats: chat.map { [$0] } ?? [],
                                                [chat.map(change.place) ?? McpChange.fact("Чаты", "Chats", alkuL("все", "all")), McpChange.fact("Что", "What", names.compactMap { titles[$0].map { alkuL($0.0, $0.1) } }.joined(separator: ", ")), McpChange.fact("Освободится", "Frees", McpReadSettings.size(bytes))],
                                                note: alkuL("Сообщения останутся, а медиа загрузятся снова, когда вы их откроете.", "Messages stay, and media loads again when you open it."))
        try await approved.send("optimizeStorage", ["size": 0, "ttl": 0, "count": 0, "immunity_delay": 0, "file_types": types.map { ["@type": "fileType" + $0] }, "chat_ids": chat.map { [$0] } ?? [Int64](), "exclude_chat_ids": closed, "return_deleted_file_statistics": false, "chat_limit": 0])
        var result: [String: Any] = ["cleared": names, "freed": McpReadSettings.size(bytes)]
        if let chat { result["chat"] = change.reader.json(chat) }
        return result
    }

    static func keepMedia(_ change: McpChange) async throws -> Any {
        let arguments = change.arguments, periods = ["day": (86400, ("день", "a day")), "week": (7 * 86400, ("неделя", "a week")), "month": (31 * 86400, ("месяц", "a month")), "forever": (0, ("всегда", "forever"))]
        let kinds = [("private", "privateChats", alkuL("Личные чаты", "Private chats")), ("groups", "groups", alkuL("Группы", "Groups")), ("channels", "channels", alkuL("Каналы", "Channels")), ("stories", "stories", alkuL("Истории", "Stories"))]
        let local = change.service.settings.settings
        var values: [String: Any] = [:], facts: [McpChange.Fact] = []
        for (name, key, title) in kinds {
            guard let text = arguments.text(name), let period = periods[text], McpReadSettings.period(local.number("storage.keep." + key)) != text else { continue }
            values["storage.keep." + key] = period.0 == 0 ? NSNull() : period.0
            facts.append(.init(title: title, value: alkuL(period.1.0, period.1.1)))
        }
        if let most = arguments.number("max_cache_gb"), most != local.number("storage.limit").map({ Int($0) }) ?? 0 {
            values["storage.limit"] = most == 0 ? NSNull() : most
            facts.append(McpChange.fact("Кэш не больше", "Largest cache", most == 0 ? alkuL("без ограничения", "no limit") : "\(most) GB"))
        }
        func answer(_ isChanged: Bool) -> [String: Any] {
            func now(_ key: String) -> Double? { values[key].map { ($0 as? NSNumber)?.doubleValue } ?? local.number(key) }
            return ["keep_media": Dictionary(uniqueKeysWithValues: kinds.map { ($0.0, McpReadSettings.period(now("storage.keep." + $0.1))) }), "max_cache_gb": now("storage.limit").map { Int($0) } ?? "no limit" as Any, "changed": isChanged]
        }
        guard ["private", "groups", "channels", "stories", "max_cache_gb"].contains(where: arguments.has) else { throw McpError("Pass private, groups, channels, stories or max_cache_gb.") }
        guard !values.isEmpty else { return answer(false) }
        let approved = try await change.confirm(alkuL("Изменить хранение медиа?", "Change How Long Media Is Kept?"), alkuL("Изменить", "Change"), chats: [], facts, note: alkuL("Более старые файлы удалятся с этого компьютера; из Telegram они загрузятся снова.", "Older files are removed from this computer; they load again from Telegram."))
        let result = answer(true)
        try await approved.perform("applySettings", ["values": values])
        return result
    }

    static func autoDownload(_ change: McpChange) async throws -> Any {
        let arguments = change.arguments, local = change.service.settings.settings
        var values: [String: Any] = [:], facts: [McpChange.Fact] = [], rules: [AutoDownload.Kind: AutoDownload.Rule] = [:]
        if let enabled = arguments.optionalFlag("enabled") { values["data.autoDownload"] = enabled; facts.append(McpChange.fact("Автозагрузка", "Auto-download", McpChange.onOff(enabled))) }
        for (name, kind, title) in [("photos", AutoDownload.Kind.photo, alkuL("Фото", "Photos")), ("videos", .video, alkuL("Видео", "Videos")), ("files", .file, alkuL("Файлы", "Files"))] {
            var rule = AutoDownload.rule(kind, local)
            guard let fields = arguments.object(name) else { rules[kind] = rule; continue }
            var parts: [String] = []
            for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
                if key == "max_mb" {
                    guard kind != .photo, let size = (value as? NSNumber)?.intValue, (1...2000).contains(size) else { throw McpError(kind == .photo ? "Photos have no size limit." : "max_mb is 1 to 2000.") }
                    rule.size = Int64(size) << 20
                    parts.append(alkuL("до \(size) МБ", "up to \(size) MB"))
                    continue
                }
                guard let isOn = value as? Bool else { throw McpError("\(name) is an object with private, groups, channels (true or false) and max_mb.") }
                switch key {
                case "private": rule.privateChats = isOn; parts.append(alkuL("личные чаты: ", "private chats: ") + McpChange.onOff(isOn))
                case "groups": rule.groups = isOn; parts.append(alkuL("группы: ", "groups: ") + McpChange.onOff(isOn))
                case "channels": rule.channels = isOn; parts.append(alkuL("каналы: ", "channels: ") + McpChange.onOff(isOn))
                default: throw McpError("\(name) is an object with private, groups, channels (true or false) and max_mb.")
                }
            }
            guard !parts.isEmpty else { throw McpError("\(name) needs private, groups, channels or max_mb.") }
            rules[kind] = rule
            facts.append(.init(title: title, value: parts.joined(separator: ", ")))
            var stored: [String: Any] = ["privateChats": rule.privateChats, "groups": rule.groups, "channels": rule.channels]
            if let size = rule.size { stored["size"] = size }
            values["data.rule." + kind.rawValue] = stored
        }
        guard !values.isEmpty else { throw McpError("Pass enabled, photos, videos or files.") }
        func shown(_ kind: AutoDownload.Kind) -> [String: Any] {
            guard let rule = rules[kind] else { return [:] }
            var item: [String: Any] = ["private": rule.privateChats, "groups": rule.groups, "channels": rule.channels]
            if kind != .photo, let size = rule.size { item["max_mb"] = size >> 20 }
            return item
        }
        let approved = try await change.confirm(alkuL("Изменить автозагрузку?", "Change Auto-Download?"), alkuL("Изменить", "Change"), chats: [], facts)
        try await approved.perform("applySettings", ["values": values])
        return ["enabled": values["data.autoDownload"] as? Bool ?? local.bool("data.autoDownload"), "photos": shown(.photo), "videos": shown(.video), "files": shown(.file)]
    }

    static func networkUsage(_ change: McpChange) async throws -> Any {
        if change.arguments.flag("reset") {
            let approved = try await change.confirm(alkuL("Сбросить счётчики трафика?", "Reset the Network Counters?"), alkuL("Сбросить", "Reset"), chats: [])
            try await approved.send("resetNetworkStatistics")
            return ["reset": true]
        }
        let usage = try await change.read("getNetworkStatistics", ["only_current": false]), kinds: [(String, [String])] = [
            ("photos", ["Photo", "ProfilePhoto", "Thumbnail", "Wallpaper", "PhotoStory", "SelfDestructingPhoto"]), ("videos", ["Video", "VideoNote", "Animation", "VideoStory", "LivePhotoVideo", "SelfDestructingVideo", "SelfDestructingVideoNote", "SelfDestructingLivePhotoVideo"]),
            ("music", ["Audio"]), ("files", ["Document", "Secret", "Secure", "Unknown"]), ("stickers", ["Sticker"]), ("voice_messages", ["VoiceNote", "SelfDestructingVoiceNote", "NotificationSound"]),
        ]
        var bytes: [String: (received: Int64, sent: Int64)] = [:]
        for entry in usage.objects("entries") {
            let type = entry.object("file_type")?.type.replacingOccurrences(of: "fileType", with: "") ?? "", name = entry.type == "networkStatisticsEntryCall" ? "calls" : kinds.first { $0.1.contains(type) }?.0 ?? "messages"
            bytes[name, default: (0, 0)].received += entry.int("received_bytes") ?? 0
            bytes[name, default: (0, 0)].sent += entry.int("sent_bytes") ?? 0
        }
        let received = bytes.values.reduce(0) { $0 + $1.received }, sent = bytes.values.reduce(0) { $0 + $1.sent }
        var result: [String: Any] = ["categories": ["calls", "files", "messages", "music", "photos", "stickers", "videos", "voice_messages"].map { name -> [String: Any] in
            let value = bytes[name] ?? (0, 0)
            return ["category": name, "received_bytes": value.received, "sent_bytes": value.sent, "received": McpReadSettings.size(value.received), "sent": McpReadSettings.size(value.sent)]
        }, "total_received": McpReadSettings.size(received), "total_sent": McpReadSettings.size(sent), "total_bytes": received + sent]
        if let since = usage.int("since_date"), since > 0 { result["since"] = McpDates.text(since) }
        return result
    }

    // MARK: Translation

    static func translation(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), arguments = change.arguments, enabled = arguments.optionalFlag("enabled"), to = arguments.text("to")?.lowercased(), tone = arguments.text("tone"), hides = arguments.optionalFlag("hide_bar")
        if let to { guard (2...10).contains(to.count), to.allSatisfy({ $0.isASCII && $0.isLetter || $0 == "-" }) else { throw McpError("to is a language code like en, de or pt-br.") } }
        let now = try await change.service.host.perform("translation", ["chat": chat]), json = change.reader.json(chat)
        guard now["chat_language"] != nil else { throw McpError("The language of “\(change.reader.title(chat))” isn't known yet: open the chat in AlkuGram first, or it is in the user's language.") }
        guard enabled != nil || to != nil || tone != nil || hides != nil else { return ["chat": json].merging(now) { $1 } }
        guard enabled != true && to == nil || change.store.users[change.store.myId ?? 0]?.isPremium == true else { throw McpError("Translating whole chats needs Telegram Premium; translate works for one message.") }
        var facts = [change.place(chat)], fields: [String: Any] = ["chat": chat]
        let turns = to != nil ? enabled ?? true : enabled
        if let turns { fields["enabled"] = turns; facts.append(McpChange.fact("Перевод чата", "Translation", turns ? alkuL("на язык ", "into ") + (to ?? now["translate_to"] as? String ?? "") : McpChange.onOff(false))) }
        if let to { fields["to"] = to }
        if let tone { fields["tone"] = tone; facts.append(McpChange.fact("Тон", "Tone", ["neutral": alkuL("нейтральный", "neutral"), "casual": alkuL("разговорный", "casual"), "formal": alkuL("официальный", "formal")][tone] ?? tone)) }
        if let hides { fields["hide_bar"] = hides; facts.append(McpChange.fact("Панель перевода", "Translation bar", hides ? alkuL("скрыть", "hide") : alkuL("показать", "show"))) }
        let approved = try await change.confirm(alkuL("Изменить перевод чата?", "Change the Chat's Translation?"), alkuL("Изменить", "Change"), chats: [chat], facts, note: turns == true ? alkuL("Сообщения чата переводят серверы Telegram.", "Telegram's servers translate the chat's messages.") : "")
        return ["chat": json].merging(try await approved.perform("setTranslation", fields)) { $1 }
    }

    static func doNotTranslate(_ change: McpChange) async throws -> Any {
        func codes(_ name: String) throws -> [String] {
            try change.arguments.texts(name).map { text in
                let code = text.lowercased()
                guard (2...10).contains(code.count), code.allSatisfy({ $0.isASCII && $0.isLetter || $0 == "-" }) else { throw McpError("\(name) takes language codes like en, de or zh-hans.") }
                return code
            }
        }
        let add = try codes("add"), remove = try codes("remove"), now = Set(try await change.service.host.perform("doNotTranslate")["languages"] as? [String] ?? []), new = now.union(add).subtracting(remove)
        guard !add.isEmpty || !remove.isEmpty else { return ["languages": now.sorted(), "note": "Telegram doesn't offer to translate these. add and remove change the list."] }
        guard new != now else { return ["languages": now.sorted(), "changed": false] }
        guard !new.isEmpty else { throw McpError("One language has to stay in the list.") }
        var facts: [McpChange.Fact] = []
        if !new.subtracting(now).isEmpty { facts.append(McpChange.fact("Не переводить", "Don't translate", new.subtracting(now).sorted().joined(separator: ", "))) }
        if !now.subtracting(new).isEmpty { facts.append(McpChange.fact("Снова предлагать перевод", "Offer translation again", now.subtracting(new).sorted().joined(separator: ", "))) }
        let approved = try await change.confirm(alkuL("Изменить список языков?", "Change the List of Languages?"), alkuL("Изменить", "Change"), chats: [], facts)
        try await approved.perform("doNotTranslate", ["languages": new.sorted()])
        return ["languages": new.sorted(), "changed": true]
    }
}

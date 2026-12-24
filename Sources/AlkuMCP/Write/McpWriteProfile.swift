import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// The user's own profile, and the names, colours and tabs of the channels and bots they run.
@MainActor
enum McpWriteProfile {
    nonisolated static let group = McpToolGroup(changes: [
        "set_emoji_status": emojiStatus, "update_profile": update, "set_photo": setPhoto, "set_username": setUsername, "hide_ads": hideAds, "usernames": usernames, "name_color": nameColor,
        "main_profile_tab": mainTab, "personal_channel": personalChannel, "quick_reaction": quickReaction, "my_profile_photos": photos, "my_bots": bots,
    ])

    private static func me(_ change: McpChange) -> Int64 { change.store.myId ?? 0 }
    private static func isPremium(_ change: McpChange) -> Bool { change.store.users[me(change)]?.isPremium == true }

    static func checkDate(_ day: Int, _ month: Int, _ year: Int) throws {
        let days = [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31], isLeap = year == 0 || year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        guard (1...12).contains(month), day >= 1, day <= (month == 2 && !isLeap ? 28 : days[month - 1]), year == 0 || (1900...Calendar.current.component(.year, from: Date())).contains(year) else { throw McpError("There is no such date.") }
    }

    // MARK: Oneself

    static func emojiStatus(_ change: McpChange) async throws -> Any {
        let arguments = change.arguments
        if arguments.flag("clear") {
            let approved = try await change.confirm(alkuL("Убрать эмодзи-статус?", "Clear Your Emoji Status?"), alkuL("Убрать", "Clear"), chats: [])
            try await approved.send("setEmojiStatus")
            return ["cleared": true]
        }
        guard arguments.has("set") || arguments.has("id") else { throw McpError("Pass set (an emoji set name or link) or id (a custom emoji id), or clear: true.") }
        guard isPremium(change) else { throw McpError("An emoji status needs Telegram Premium.") }
        let id: String, emoji: String, title: String
        if let text = arguments.text("id") {
            guard Int64(text) != nil, let sticker = try await change.read("getCustomEmojiStickers", ["custom_emoji_ids": [text]]).objects("stickers").first else { throw McpError("There is no custom emoji \(McpText.line(text, limit: 30)).") }
            (id, emoji, title) = (text, sticker.string("emoji") ?? "", "ID \(text)")
        } else {
            let set = try await McpWriteMedia.set(change, "set"), stickers = set.objects("stickers"), wanted = arguments.text("emoji")?.replacingOccurrences(of: "\u{FE0F}", with: "")
            guard McpWriteMedia.isEmoji(set), !stickers.isEmpty else { throw McpError("“\(set.string("title") ?? "")” isn't a custom emoji set.") }
            guard let sticker = wanted == nil ? stickers.first : stickers.first(where: { $0.string("emoji")?.replacingOccurrences(of: "\u{FE0F}", with: "") == wanted }) else { throw McpError("The set has no \(McpText.line(wanted ?? "", limit: 20)). It has: \(stickers.compactMap { $0.string("emoji") }.prefix(60).joined()).") }
            let type = sticker.object("full_type")
            (id, emoji, title) = (type?.string("custom_emoji_id") ?? String(type?.int("custom_emoji_id") ?? 0), sticker.string("emoji") ?? "", set.string("title") ?? "")
        }
        guard id != "0" else { throw McpError("This emoji can't be a status.") }
        let hours = arguments.number("hours"), until = hours.map { Int(Date().timeIntervalSince1970) + $0 * 3600 } ?? 0
        let approved = try await change.confirm(alkuL("Изменить эмодзи-статус?", "Change Your Emoji Status?"), alkuL("Изменить", "Change"), chats: [], [McpChange.fact("Эмодзи", "Emoji", "\(emoji) · \(title)"), McpChange.fact("На сколько", "For", hours.map { alkuL("\($0) ч", "\($0) hours") } ?? alkuL("пока вы не измените", "until you change it"))])
        try await approved.send("setEmojiStatus", ["emoji_status": ["@type": "emojiStatus", "type": ["@type": "emojiStatusTypeCustomEmoji", "custom_emoji_id": id], "expiration_date": until] as [String: Any]])
        var result: [String: Any] = ["id": id, "emoji": emoji]
        if until > 0 { result["until"] = McpDates.text(Int64(until)) }
        return ["emoji_status": result]
    }

    static func update(_ change: McpChange) async throws -> Any {
        let arguments = change.arguments, user = try await change.read("getMe")
        var facts: [McpChange.Fact] = [], requests: [(String, [String: Any])] = [], changed: [String] = []
        if arguments.has("first_name") || arguments.has("last_name") {
            let first = arguments.raw("first_name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? user.string("first_name") ?? "", last = arguments.raw("last_name")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? user.string("last_name") ?? ""
            guard (1...64).contains(first.utf16.count), last.utf16.count <= 64 else { throw McpError("first_name is 1 to 64 characters, last_name at most 64.") }
            requests.append(("setName", ["first_name": first, "last_name": last]))
            facts.append(McpChange.fact("Имя", "Name", first + (last.isEmpty ? "" : " " + last)))
            if arguments.has("first_name") { changed.append("first_name") }
            if arguments.has("last_name") { changed.append("last_name") }
        }
        if let bio = arguments.raw("bio")?.trimmingCharacters(in: .whitespacesAndNewlines) {
            let limit = (change.store.options["bio_length_max"] as? NSNumber)?.intValue ?? 70
            guard bio.utf16.count <= limit else { throw McpError("The bio is at most \(limit) characters.") }
            requests.append(("setBio", ["bio": bio]))
            facts.append(McpChange.fact("О себе", "Bio", bio.isEmpty ? alkuL("убрать", "remove") : bio))
            changed.append("bio")
        }
        if let text = arguments.raw("birthday")?.trimmingCharacters(in: .whitespacesAndNewlines) {
            if text.isEmpty {
                requests.append(("setBirthdate", [:]))
            } else {
                let parts = text.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) ?? -1 }
                guard text.range(of: "^([0-9]{4}-)?[0-9]{1,2}-[0-9]{1,2}$", options: .regularExpression) != nil, let day = parts.last else { throw McpError("birthday is MM-DD or YYYY-MM-DD.") }
                let month = parts[parts.count - 2], year = parts.count == 3 ? parts[0] : 0
                try checkDate(day, month, year)
                requests.append(("setBirthdate", ["birthdate": ["@type": "birthdate", "day": day, "month": month, "year": year] as [String: Any]]))
            }
            facts.append(McpChange.fact("День рождения", "Birthday", text.isEmpty ? alkuL("убрать", "remove") : text))
            changed.append("birthday")
        }
        guard !requests.isEmpty else { throw McpError("Pass first_name, last_name, bio or birthday.") }
        let approved = try await change.confirm(alkuL("Изменить ваш профиль?", "Change Your Profile?"), alkuL("Изменить", "Change"), chats: [], facts)
        for (type, fields) in requests { try await approved.send(type, fields) }
        return ["changed": changed]
    }

    static func setPhoto(_ change: McpChange) async throws -> Any {
        let file = try change.file(types: McpFile.pictures)
        guard change.arguments.has("chat"), try await change.chat() != me(change) else {
            let approved = try await change.confirm(alkuL("Поставить фото профиля?", "Set Your Profile Photo?"), alkuL("Поставить", "Set"), chats: [], change.about(file), note: alkuL("Фото увидят другие.", "Others will see the photo."))
            let path = try await mcpInBackground { try file.jpeg(square: true) }
            try await approved.send("setProfilePhoto", ["photo": Account.chatPhoto(path), "is_public": false])
            return ["photo": file.name, "chat": "me"]
        }
        let (chat, rights) = try await change.group()
        try change.require(rights.canChangeInfo, "change the photo", in: chat)
        let approved = try await change.confirm(alkuL("Поставить фото чата?", "Set the Chat's Photo?"), alkuL("Поставить", "Set"), chats: [chat], [change.place(chat)] + change.about(file))
        let path = try await mcpInBackground { try file.jpeg(square: true) }
        try await approved.account.setPhoto(chat, path)
        return ["photo": file.name, "chat": change.reader.json(chat)]
    }

    static func hideAds(_ change: McpChange) async throws -> Any {
        let hides = change.arguments.flag("hide")
        guard !hides || isPremium(change) else { throw McpError("Hiding sponsored messages needs Telegram Premium.") }
        let approved = try await change.confirm(hides ? alkuL("Скрыть рекламу в каналах?", "Hide Ads in Channels?") : alkuL("Показывать рекламу в каналах?", "Show Ads in Channels?"), hides ? alkuL("Скрыть", "Hide") : alkuL("Показывать", "Show"), chats: [])
        try await approved.send("toggleHasSponsoredMessagesEnabled", ["has_sponsored_messages_enabled": !hides])
        return ["ads_hidden": hides]
    }

    // MARK: Usernames

    /// Whose names: the user's own, a bot's they made, or a group's or channel's they own.
    private enum Owner { case me, bot(Int64), group(Int64, supergroup: Int64) }

    private static func ownedBots(_ change: McpChange) async throws -> [Int64] { try await change.read("getOwnedBots").ints("user_ids").filter { !change.access.isClosed($0) } }

    private static func owner(_ change: McpChange) async throws -> Owner {
        guard change.arguments.has("chat") else { return .me }
        let id = try await change.chat()
        if id == me(change) { return .me }
        if change.reader.kind(id) == "bot" {
            let bot = try await change.person("chat")
            guard try await ownedBots(change).contains(bot) else { throw McpError("“\(change.reader.title(id))” isn't one of the user's bots.") }
            return .bot(bot)
        }
        let (chat, rights) = try await change.group()
        try change.require(rights.isCreator, "change the usernames", in: chat)
        guard rights.kind != .basicGroup else { throw McpError("“\(change.reader.title(chat))” is a small group: only supergroups have usernames.") }
        return .group(chat, supergroup: rights.groupId)
    }

    static func setUsername(_ change: McpChange) async throws -> Any {
        guard let raw = change.arguments.raw("username")?.trimmingCharacters(in: .whitespacesAndNewlines) else { throw McpError("username is required; empty removes it.") }
        let name = raw.isEmpty || raw == "@" ? "" : try McpWriteGroups.username(raw) ?? "", owner = try await owner(change), chat: Int64?, type: String, fields: [String: Any]
        switch owner {
        case .me: (chat, type, fields) = (nil, "setUsername", ["username": name])
        case .bot: throw McpError("A bot's username is changed with @BotFather.")
        case let .group(id, supergroup): (chat, type, fields) = (id, "setSupergroupUsername", ["supergroup_id": supergroup, "username": name])
        }
        if !name.isEmpty {
            let check = try await change.read("checkChatUsername", ["chat_id": chat ?? 0, "username": name]).type
            guard check == "checkChatUsernameResultOk" else {
                throw McpError(["checkChatUsernameResultUsernameOccupied": "@\(name) is taken.", "checkChatUsernameResultUsernameInvalid": "@\(name) can't be a username.", "checkChatUsernameResultUsernamePurchasable": "@\(name) is only sold on Fragment.",
                                "checkChatUsernameResultPublicChatsTooMany": "The user has too many public links already."][check] ?? "Telegram doesn't accept @\(name).")
            }
        }
        let whose = chat.map(change.place) ?? McpChange.fact("Чьё", "Whose", alkuL("ваш аккаунт", "your account"))
        let approved = try await change.confirm(name.isEmpty ? alkuL("Убрать имя пользователя?", "Remove the Username?") : alkuL("Изменить имя пользователя?", "Change the Username?"), name.isEmpty ? alkuL("Убрать", "Remove") : alkuL("Изменить", "Change"), chats: chat.map { [$0] } ?? [],
                                                [whose, McpChange.fact("Новое", "New", name.isEmpty ? alkuL("нет", "none") : "@" + name)], note: alkuL("Старые ссылки перестанут работать, а имя сможет занять кто угодно.", "Old links stop working, and anyone can take the old name."))
        try await approved.send(type, fields)
        return ["username": name.isEmpty ? NSNull() : "@" + name as Any, "chat": chat.map(change.reader.json) ?? "me" as Any]
    }

    static func usernames(_ change: McpChange) async throws -> Any {
        let owner = try await owner(change), arguments = change.arguments, source: TDObject, chat: Int64?, json: Any
        switch owner {
        case .me: source = try await change.read("getMe"); chat = nil; json = "me"
        case let .bot(id): source = try await change.read("getUser", ["user_id": id]); chat = id; json = change.reader.plain(id)
        case let .group(id, supergroup): source = try await change.read("getSupergroup", ["supergroup_id": supergroup]); chat = id; json = change.reader.json(id)
        }
        let names = source.object("usernames"), active = names?["active_usernames"] as? [String] ?? [], hidden = names?["disabled_usernames"] as? [String] ?? [], editable = names?.string("editable_username") ?? ""
        guard ["activate", "deactivate", "order"].filter(arguments.has).count <= 1 else { throw McpError("Pass one of activate, deactivate and order.") }
        func bare(_ text: String) -> String { text.trimmingCharacters(in: CharacterSet(charactersIn: "@ ")).lowercased() }
        let place = chat.map { McpChange.fact("Чьи", "Whose", change.described($0)) } ?? McpChange.fact("Чьи", "Whose", alkuL("ваш аккаунт", "your account"))
        func send(_ approved: McpApproved, _ order: Bool, _ fields: [String: Any]) async throws {
            switch owner {
            case .me: try await approved.send(order ? "reorderActiveUsernames" : "toggleUsernameIsActive", fields)
            case let .bot(id): try await approved.send(order ? "reorderBotActiveUsernames" : "toggleBotUsernameIsActive", fields.merging(["bot_user_id": id]) { $1 })
            case let .group(_, id): try await approved.send(order ? "reorderSupergroupActiveUsernames" : "toggleSupergroupUsernameIsActive", fields.merging(["supergroup_id": id]) { $1 })
            }
        }
        if let asked = arguments.text("activate") ?? arguments.text("deactivate") {
            let shows = arguments.has("activate")
            guard let name = (active + hidden).first(where: { $0.lowercased() == bare(asked) }) else { throw McpError("There is no username @\(McpText.line(bare(asked), limit: 40)) here.") }
            guard active.contains(name) != shows else { return ["owner": json, "username": "@" + name, "active": shows, "changed": false] }
            let approved = try await change.confirm(shows ? alkuL("Показать имя пользователя?", "Show the Username?") : alkuL("Скрыть имя пользователя?", "Hide the Username?"), shows ? alkuL("Показать", "Show") : alkuL("Скрыть", "Hide"), chats: chat.map { [$0] } ?? [], [place, McpChange.fact("Имя", "Username", "@" + name)])
            try await send(approved, false, ["username": name, "is_active": shows])
            return ["owner": json, "username": "@" + name, "active": shows, "changed": true]
        }
        if arguments.has("order") {
            let asked = arguments.texts("order").map(bare)
            let first = try asked.map { asked -> String in
                guard let name = active.first(where: { $0.lowercased() == asked }) else { throw McpError("@\(McpText.line(asked, limit: 40)) isn't one of the shown usernames.") }
                return name
            }
            guard !first.isEmpty, Set(first).count == first.count else { throw McpError("order names each username once.") }
            let order = first + active.filter { !first.contains($0) }, shown = order.map { "@" + $0 }
            guard order != active else { return ["owner": json, "order": shown, "changed": false] }
            let approved = try await change.confirm(alkuL("Изменить порядок имён?", "Reorder the Usernames?"), alkuL("Изменить", "Change"), chats: chat.map { [$0] } ?? [], [place, McpChange.fact("Порядок", "Order", shown.joined(separator: "\n"))])
            try await send(approved, true, ["usernames": order])
            return ["owner": json, "order": shown, "changed": true]
        }
        return ["owner": json, "usernames": (active.map { ($0, true) } + hidden.map { ($0, false) }).map { ["username": "@" + $0.0, "active": $0.1, "editable": $0.0 == editable] as [String: Any] }, "note": "set_username changes the editable one."]
    }

    // MARK: Colours and tabs

    static let colors = ["red", "orange", "violet", "green", "cyan", "blue", "pink"]
    private static func hex(_ tones: [UInt32]) -> [String] { tones.map { String(format: "#%06X", $0) } }

    /// The channel of `chat`, where the user may change it; nil: the user's own profile.
    private static func channel(_ change: McpChange) async throws -> (id: Int64, group: Int64)? {
        guard change.arguments.has("chat"), try await change.chat() != me(change) else { return nil }
        let (chat, rights) = try await change.group()
        guard rights.isChannel else { throw McpError("This is for the user's own profile and channels; “\(change.reader.title(chat))” is a group.") }
        try change.require(rights.canChangeInfo, "change this", in: chat)
        return (chat, rights.groupId)
    }

    static func nameColor(_ change: McpChange) async throws -> Any {
        let channel = try await channel(change), arguments = change.arguments, palette = AccountColors(change.store)
        let now = channel == nil ? try await change.read("getMe") : try await change.read("getChat", ["chat_id": channel!.id])
        let color = Int(now.int("accent_color_id") ?? 0), profile = Int(now.int("profile_accent_color_id") ?? -1), json: Any = channel.map { change.reader.json($0.id) } ?? "me"
        func answer(_ color: Int, _ profile: Int) -> [String: Any] { ["chat": json, "color": color, "profile_color": profile < 0 ? "none" : profile as Any] }
        guard arguments.has("color") || arguments.has("profile_color") else {
            func level(_ update: String, _ id: Int) -> Int64? { channel == nil ? nil : change.store.latest[update]?.objects("colors").first { $0.int("id") == Int64(id) }?.int("min_channel_chat_boost_level").flatMap { $0 > 0 ? $0 : nil } }
            var result = answer(color, profile)
            result["name_colors"] = palette.names.map { id -> [String: Any] in
                var item: [String: Any] = ["id": id, "colors": hex(palette.name(id, dark: false))]
                if colors.indices.contains(id) { item["name"] = colors[id] }
                item["channel_boost_level"] = level("updateAccentColors", id)
                return item
            }
            result["profile_colors"] = palette.profiles.compactMap { id -> [String: Any]? in
                guard let tones = palette.profile(id, dark: false)?.palette else { return nil }
                var item: [String: Any] = ["id": id, "colors": hex(tones)]
                item["channel_boost_level"] = level("updateProfileAccentColors", id)
                return item
            }
            result["note"] = "Colors past the first 7 and profile colors need Telegram Premium, or boosts in a channel."
            return result
        }
        var newColor = color, newProfile = profile, facts = [channel.map { change.place($0.id) } ?? McpChange.fact("Где", "Where", alkuL("ваш профиль", "your profile"))]
        func shown(_ id: Int, _ tones: [UInt32]) -> String { (colors.indices.contains(id) ? colors[id] : "№ \(id)") + " · " + hex(tones).joined(separator: " ") }
        if let text = arguments.text("color")?.lowercased() {
            guard let id = colors.firstIndex(of: text) ?? Int(text), palette.names.contains(id) else { throw McpError("color is red, orange, violet, green, cyan, blue, pink or an id of name_colors.") }
            newColor = id
            if id != color { facts.append(McpChange.fact("Цвет имени", "Name color", shown(id, palette.name(id, dark: false)))) }
        }
        if let text = arguments.text("profile_color")?.lowercased() {
            guard text == "none" || Int(text).map(palette.profiles.contains) == true else { throw McpError("profile_color is an id of profile_colors, or none.") }
            newProfile = Int(text) ?? -1
            if newProfile != profile { facts.append(McpChange.fact("Цвет профиля", "Profile color", newProfile < 0 ? alkuL("нет", "none") : "№ \(newProfile) · " + hex(palette.profile(newProfile, dark: false)?.palette ?? []).joined(separator: " "))) }
        }
        guard newColor != color || newProfile != profile else { return answer(color, profile).merging(["changed": false]) { $1 } }
        guard channel != nil || isPremium(change) || newColor < 7 && newProfile == profile else { throw McpError("Colors past the first 7 and profile colors need Telegram Premium.") }
        let approved = try await change.confirm(alkuL("Изменить цвет?", "Change the Color?"), alkuL("Изменить", "Change"), chats: channel.map { [$0.id] } ?? [], facts)
        func icon(_ key: String) -> Any { now.string(key) ?? now.int(key).map(String.init) ?? "0" }
        let place: [String: Any] = channel.map { ["chat_id": $0.id] } ?? [:]
        if newColor != color { try await approved.send(channel == nil ? "setAccentColor" : "setChatAccentColor", place.merging(["accent_color_id": newColor, "background_custom_emoji_id": icon("background_custom_emoji_id")]) { $1 }) }
        if newProfile != profile { try await approved.send(channel == nil ? "setProfileAccentColor" : "setChatProfileAccentColor", place.merging(["profile_accent_color_id": newProfile, "profile_background_custom_emoji_id": icon("profile_background_custom_emoji_id")]) { $1 }) }
        return answer(newColor, newProfile).merging(["changed": true]) { $1 }
    }

    private static let tabs: [(name: String, type: String)] = [("posts", "Posts"), ("gifts", "Gifts"), ("media", "Media"), ("files", "Files"), ("links", "Links"), ("music", "Music"), ("voice", "Voice"), ("gifs", "Gifs")]

    static func mainTab(_ change: McpChange) async throws -> Any {
        let channel = try await channel(change), json: Any = channel.map { change.reader.json($0.id) } ?? "me"
        let full = channel == nil ? try await change.read("getUserFullInfo", ["user_id": me(change)]) : try await change.read("getSupergroupFullInfo", ["supergroup_id": channel!.group])
        let now = tabs.first { "profileTab" + $0.type == full.object("main_profile_tab")?.type }?.name ?? "posts"
        guard let name = change.arguments.text("tab"), let tab = tabs.first(where: { $0.name == name }) else { return ["chat": json, "tab": now, "tabs": tabs.map(\.name)] }
        guard name != now else { return ["chat": json, "tab": name, "changed": false] }
        let titles = ["posts": ("истории", "posts"), "gifts": ("подарки", "gifts"), "media": ("медиа", "media"), "files": ("файлы", "files"), "links": ("ссылки", "links"), "music": ("музыка", "music"), "voice": ("голосовые", "voice"), "gifs": ("GIF", "GIFs")]
        let approved = try await change.confirm(alkuL("Изменить главную вкладку профиля?", "Change the Profile's Main Tab?"), alkuL("Изменить", "Change"), chats: channel.map { [$0.id] } ?? [], [channel.map { change.place($0.id) } ?? McpChange.fact("Где", "Where", alkuL("ваш профиль", "your profile")), McpChange.fact("Вкладка", "Tab", titles[name].map { alkuL($0.0, $0.1) } ?? name)])
        let value = ["@type": "profileTab" + tab.type]
        if let channel { try await approved.send("setSupergroupMainProfileTab", ["supergroup_id": channel.group, "main_profile_tab": value]) } else { try await approved.send("setMainProfileTab", ["main_profile_tab": value]) }
        return ["chat": json, "tab": name, "changed": true]
    }

    static func personalChannel(_ change: McpChange) async throws -> Any {
        let now = try await change.read("getUserFullInfo", ["user_id": me(change)]).int("personal_chat_id") ?? 0, able = try await change.read("getSuitablePersonalChats").ints("chat_ids").filter { !change.access.isClosed($0) }
        func shown(_ id: Int64) -> Any { if id == 0 { return "none" }; return change.access.isClosed(id) ? "hidden" as Any : change.reader.json(id) }
        guard let text = change.arguments.text("channel") else { return ["personal_channel": shown(now), "available": able.map(change.reader.json), "note": "Pass channel to show one of these on the profile, or none."] }
        let id: Int64 = text.lowercased() == "none" ? 0 : try await change.chat("channel")
        guard id == 0 || able.contains(id) else { throw McpError("Only a public channel the user owns can be shown on the profile.") }
        guard id != now else { return ["personal_channel": shown(now), "changed": false] }
        let approved = try await change.confirm(id == 0 ? alkuL("Убрать канал из профиля?", "Remove the Channel from Your Profile?") : alkuL("Показать канал в профиле?", "Show the Channel on Your Profile?"), id == 0 ? alkuL("Убрать", "Remove") : alkuL("Показать", "Show"), chats: id == 0 ? [] : [id], id == 0 ? [] : [McpChange.fact("Канал", "Channel", change.described(id))])
        try await approved.send("setPersonalChat", ["chat_id": id])
        return ["personal_channel": shown(id)]
    }

    static func quickReaction(_ change: McpChange) async throws -> Any {
        let type = change.store.latest["updateDefaultReactionType"]?.object("reaction_type"), now = type?.string("emoji") ?? (type == nil ? "" : "custom emoji"), all = change.store.activeReactions
        guard let asked = change.arguments.text("emoji") else { return ["current": now, "available": all, "note": "A double-click on a message reacts with it."] }
        func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{FE0F}", with: "") }
        guard let emoji = all.first(where: { plain($0) == plain(asked) }) else { throw McpError("emoji is one of \(all.joined()).") }
        guard emoji != now else { return ["quick_reaction": emoji, "changed": false] }
        let approved = try await change.confirm(alkuL("Изменить быструю реакцию?", "Change the Quick Reaction?"), alkuL("Изменить", "Change"), chats: [], [McpChange.fact("Реакция", "Reaction", now.isEmpty ? emoji : "\(now) → \(emoji)")])
        try await approved.send("setDefaultReactionType", ["reaction_type": ["@type": "reactionTypeEmoji", "emoji": emoji]])
        return ["quick_reaction": emoji]
    }

    static func photos(_ change: McpChange) async throws -> Any {
        let action = change.arguments.text("action") ?? "list", photos = try await change.read("getUserProfilePhotos", ["user_id": me(change), "offset": 0, "limit": 100]).objects("photos")
        func date(_ photo: TDObject) -> String { McpDates.text(photo.int("added_date") ?? 0) }
        if action == "list" {
            return ["photos": photos.enumerated().map { ["number": $0 + 1, "date": date($1), "main": $0 == 0, "video": $1.object("animation") != nil] as [String: Any] }, "count": photos.count, "note": "Number 1 is the photo everyone sees."] as [String: Any]
        }
        guard let number = change.arguments.number("number") else { throw McpError("number is required, from action list.") }
        guard photos.indices.contains(number - 1) else { throw McpError("There is no photo \(number): the user has \(photos.count).") }
        let photo = photos[number - 1], id = photo.string("id") ?? String(photo.int("id") ?? 0), fact = McpChange.fact("Фото", "Photo", alkuL("№ \(number) из \(photos.count), от \(date(photo))", "\(number) of \(photos.count), from \(date(photo))"))
        if action == "delete" {
            let approved = try await change.confirm(alkuL("Удалить фото профиля?", "Delete the Profile Photo?"), alkuL("Удалить", "Delete"), chats: [], [fact])
            try await approved.send("deleteProfilePhoto", ["profile_photo_id": id])
            return ["deleted": date(photo), "left": photos.count - 1]
        }
        guard number > 1 else { throw McpError("This is the main photo already.") }
        let approved = try await change.confirm(alkuL("Сделать это фото главным?", "Make This the Main Photo?"), alkuL("Сделать главным", "Make Main"), isDestructive: false, chats: [], [fact])
        try await approved.send("setProfilePhoto", ["photo": ["@type": "inputChatPhotoPrevious", "chat_photo_id": id], "is_public": false])
        return ["main": date(photo)]
    }

    // MARK: Bots

    static func bots(_ change: McpChange) async throws -> Any {
        let bots = try await ownedBots(change), arguments = change.arguments
        let name = arguments.raw("name")?.trimmingCharacters(in: .whitespacesAndNewlines), about = arguments.raw("about")?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != nil || about != nil else {
            var list: [[String: Any]] = []
            for bot in bots {
                if change.store.users[bot] == nil { change.store.apply(TDObject("updateUser", ["user": try await change.read("getUser", ["user_id": bot]).fields])) }
                var item = change.reader.plain(bot)
                if let about = try? await change.read("getUserFullInfo", ["user_id": bot]).object("bot_info")?.string("short_description"), !about.isEmpty { item["about"] = about }
                list.append(item)
            }
            return ["bots": list, "note": bots.isEmpty ? "The user owns no bots; they create them with @BotFather (start_bot @BotFather, then send /newbot)." : "Pass bot with name or about to change one. Commands, photo and description are set by talking to @BotFather."]
        }
        let bot = try await change.person("bot")
        guard bots.contains(bot) else { throw McpError("bot is the @username of one of the user's bots; my_bots lists them.") }
        if let name { guard (1...64).contains(name.count) else { throw McpError("name is 1 to 64 characters.") } }
        if let about { guard about.count <= 120 else { throw McpError("about is at most 120 characters.") } }
        var facts = [McpChange.fact("Бот", "Bot", change.described(bot))]
        if let name { facts.append(McpChange.fact("Новое имя", "New name", name)) }
        if let about { facts.append(McpChange.fact("О боте", "About", about.isEmpty ? alkuL("убрать", "remove") : about)) }
        let approved = try await change.confirm(alkuL("Изменить вашего бота?", "Change Your Bot?"), alkuL("Изменить", "Change"), chats: [bot], facts)
        if let name { try await approved.send("setBotName", ["bot_user_id": bot, "language_code": "", "name": name]) }
        if let about { try await approved.send("setBotInfoShortDescription", ["bot_user_id": bot, "language_code": "", "short_description": about]) }
        var result: [String: Any] = ["bot": change.reader.username(bot).map { "@" + $0 } ?? change.reader.title(bot)]
        result["name"] = name
        result["about"] = about
        return result
    }
}

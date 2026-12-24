import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// Contacts, blocking, close friends and who may see or do what.
@MainActor
enum McpWritePeople {
    nonisolated static let group = McpToolGroup(changes: [
        "add_contact": addContact, "delete_contact": deleteContact, "block_user": block, "contact_note": note, "suggest_birthday": suggestBirthday, "contact_photo": photo,
        "close_friends": closeFriends, "privacy_exceptions": exceptions, "set_privacy": setPrivacy,
    ])

    private static func other(_ change: McpChange, _ name: String = "user") async throws -> Int64 {
        let id = try await change.person(name)
        guard id != change.store.myId else { throw McpError("This is the user's own account.") }
        return id
    }

    static func addContact(_ change: McpChange) async throws -> Any {
        let phone = change.arguments.text("phone") ?? change.arguments.text("user").flatMap { $0.hasPrefix("+") ? $0 : nil } ?? ""
        let first = try change.text("first_name", limit: 64) ?? "", last = try change.text("last_name", limit: 64, required: false) ?? "", id = try await other(change)
        if !phone.isEmpty { guard phone.range(of: "^\\+?[0-9 ()-]{5,24}$", options: .regularExpression) != nil else { throw McpError("phone is a number with +.") } }
        var facts = [change.who(id), McpChange.fact("Имя в контактах", "Name in contacts", (first + " " + last).trimmingCharacters(in: .whitespaces))]
        if !phone.isEmpty { facts.append(McpChange.fact("Телефон", "Phone", phone)) }
        let approved = try await change.confirm(alkuL("Добавить в контакты?", "Add to Contacts?"), alkuL("Добавить", "Add"), chats: [id], facts, note: alkuL("Ваш номер этому человеку не откроется.", "Your number isn't shared with them."))
        try await approved.account.addContact(id, firstName: first, lastName: last, phone: phone, sharePhone: false)
        return ["added": change.reader.plain(id)]
    }

    static func deleteContact(_ change: McpChange) async throws -> Any {
        let id = try await other(change)
        guard try await change.read("getUser", ["user_id": id]).bool("is_contact") else { throw McpError("“\(change.reader.title(id))” isn't in the user's contacts.") }
        let approved = try await change.confirm(alkuL("Удалить контакт?", "Delete the Contact?"), alkuL("Удалить", "Delete"), chats: [id], [change.who(id)])
        try await approved.account.removeContacts([id])
        return ["deleted": change.reader.plain(id)]
    }

    static func block(_ change: McpChange) async throws -> Any {
        let id = try await other(change), blocks = !change.arguments.flag("unblock")
        let approved = try await change.confirm(blocks ? alkuL("Заблокировать?", "Block?") : alkuL("Разблокировать?", "Unblock?"), blocks ? alkuL("Заблокировать", "Block") : alkuL("Разблокировать", "Unblock"), isDestructive: blocks, chats: [id], [change.who(id)],
                                                note: blocks ? alkuL("Писать и звонить вам станет нельзя.", "They won't be able to message or call you.") : "")
        try await approved.account.setBlocked(id, blocks)
        return ["blocked": blocks, "user": change.reader.plain(id)]
    }

    static func note(_ change: McpChange) async throws -> Any {
        let id = try await other(change), note = try change.text("note", limit: 128, required: false) ?? ""
        guard try await change.read("getUser", ["user_id": id]).bool("is_contact") else { throw McpError("Notes are for contacts; “\(change.reader.title(id))” isn't one.") }
        let approved = try await change.confirm(note.isEmpty ? alkuL("Удалить заметку о контакте?", "Remove the Contact's Note?") : alkuL("Сохранить заметку о контакте?", "Save a Note about the Contact?"), note.isEmpty ? alkuL("Удалить", "Remove") : alkuL("Сохранить", "Save"), chats: [id], [change.who(id)], text: note, header: alkuL("Заметка видна только вам", "Only you see the note"))
        try await approved.account.setNote(id, note)
        return ["user": change.reader.plain(id), "note": note]
    }

    static func suggestBirthday(_ change: McpChange) async throws -> Any {
        let chat = try await change.personalChat(), arguments = change.arguments, id = try await change.person("chat")
        guard let day = arguments.number("day"), let month = arguments.number("month") else { throw McpError("day and month are required.") }
        let year = arguments.number("year") ?? 0
        try McpWriteProfile.checkDate(day, month, year)
        let shown = String(format: "%02d.%02d", day, month) + (year > 0 ? ".\(year)" : "")
        let approved = try await change.confirm(alkuL("Предложить дату рождения?", "Suggest a Birthday?"), alkuL("Предложить", "Suggest"), chats: [chat, id], [change.who(id), McpChange.fact("Дата", "Date", shown)], note: alkuL("Человек увидит предложение в вашем чате.", "They see the suggestion in your chat."))
        try await approved.send("suggestUserBirthdate", ["user_id": id, "birthdate": ["@type": "birthdate", "day": day, "month": month, "year": year] as [String: Any]])
        return ["chat": change.reader.json(chat), "suggested": "\(day).\(month)" + (year > 0 ? ".\(year)" : "")]
    }

    static func photo(_ change: McpChange) async throws -> Any {
        let chat = try await change.personalChat(), id = try await change.person("chat"), action = change.arguments.text("action") ?? "set"
        if action == "reset" {
            let approved = try await change.confirm(alkuL("Убрать своё фото контакта?", "Remove Your Photo of the Contact?"), alkuL("Убрать", "Remove"), isDestructive: true, chats: [chat, id], [change.who(id)])
            try await approved.send("setUserPersonalProfilePhoto", ["user_id": id])
            return ["chat": change.reader.json(chat), "photo": "reset"]
        }
        let file = try change.file(types: McpFile.pictures), suggests = action == "suggest"
        let approved = try await change.confirm(suggests ? alkuL("Предложить фото профиля?", "Suggest a Profile Photo?") : alkuL("Поставить контакту своё фото?", "Set Your Own Photo for the Contact?"), suggests ? alkuL("Отправить", "Send") : alkuL("Поставить", "Set"), chats: [chat, id], [change.who(id)] + change.about(file),
                                                note: suggests ? alkuL("Фото уйдёт этому человеку.", "The photo is sent to them.") : alkuL("Фото увидите только вы.", "Only you will see the photo."))
        let path = try await mcpInBackground { try file.jpeg(square: true) }
        try await approved.send(suggests ? "suggestUserProfilePhoto" : "setUserPersonalProfilePhoto", ["user_id": id, "photo": Account.chatPhoto(path)])
        return ["chat": change.reader.json(chat), "photo": suggests ? "suggested" : "set"]
    }

    static func closeFriends(_ change: McpChange) async throws -> Any {
        let now = try await change.read("getCloseFriends").ints("user_ids"), add = try await change.people("add"), remove = try await change.people("remove")
        func answer(_ ids: [Int64]) -> [String: Any] {
            ["count": ids.count, "close_friends": ids.map(change.reader.who), "note": "They see stories posted for close friends; nobody is told about being added or removed."]
        }
        guard Set(add).isDisjoint(with: remove) else { throw McpError("The same person can't be both added and removed.") }
        let new = add.filter { !now.contains($0) }, gone = remove.filter(now.contains)
        guard !new.isEmpty || !gone.isEmpty else { return answer(now) }
        guard new.allSatisfy({ change.store.users[$0]?.type != "userTypeBot" && $0 != change.store.myId }) else { throw McpError("Close friends are people.") }
        var facts: [McpChange.Fact] = []
        if !new.isEmpty { facts.append(McpChange.fact("Добавить", "Add", change.list(new))) }
        if !gone.isEmpty { facts.append(McpChange.fact("Убрать", "Remove", change.list(gone))) }
        let approved = try await change.confirm(alkuL("Изменить близких друзей?", "Change Close Friends?"), alkuL("Изменить", "Change"), chats: new + gone, facts, note: alkuL("Близкие друзья видят истории, опубликованные только для них.", "Close friends see the stories posted only for them."))
        let list = now.filter { !gone.contains($0) } + new
        try await approved.send("setCloseFriends", ["user_ids": list])
        return answer(list)
    }

    // MARK: Privacy

    private static let names = ["phone_number": ("номер телефона", "phone number"), "last_seen": ("время захода", "last seen"), "profile_photo": ("фото профиля", "profile photo"), "bio": ("о себе", "bio"), "birthday": ("дата рождения", "birthday"),
                                "forwards": ("ссылка на вас при пересылке", "link to you in forwards"), "calls": ("звонки", "calls"), "voice_messages": ("голосовые сообщения", "voice messages"), "group_invites": ("приглашения в группы", "group invites"),
                                "messages": ("новые чаты", "new chats"), "gifts": ("подарки", "gifts")]
    private static let audiences = ["everybody": ("все", "everybody"), "contacts": ("мои контакты", "my contacts"), "nobody": ("никто", "nobody"), "premium": ("контакты и Premium", "contacts and Premium users")]
    private static func shown(_ audience: String) -> String { audiences[audience].map { alkuL($0.0, $0.1) } ?? audience }
    private static func about(_ setting: String) -> McpChange.Fact { McpChange.fact("Настройка", "Setting", names[setting].map { alkuL($0.0, $0.1) } ?? setting) }

    private static func rules(_ change: McpChange) async throws -> (name: String, setting: [String: Any], rules: PrivacyRules) {
        let name = change.arguments.text("setting") ?? ""
        guard let type = McpReadAccount.privacy.first(where: { $0.key == name })?.setting else { throw McpError("setting is one of \(McpReadAccount.privacy.map(\.key).joined(separator: ", ")).") }
        let setting = ["@type": "userPrivacySetting" + type]
        return (name, setting, PrivacyRules(try await change.read("getUserPrivacySettingRules", ["setting": setting])))
    }

    private static func isGroup(_ change: McpChange) -> (Int64) -> Bool { { ["group", "channel"].contains(change.reader.kind($0)) } }

    static func exceptions(_ change: McpChange) async throws -> Any {
        let (name, setting, old) = try await rules(change)
        func answer(_ rules: PrivacyRules) -> [String: Any] {
            var result: [String: Any] = ["setting": name, "audience": rules.mode.rawValue, "note": "The exceptions win over the audience. set_privacy changes the audience and keeps them."]
            if rules.mode != .everybody { result["always_allow"] = rules.allowed.map(change.reader.who) }
            if rules.mode != .nobody { result["never_allow"] = rules.denied.map(change.reader.who) }
            return result
        }
        let allow = try await change.chats("always_allow"), deny = try await change.chats("never_allow"), remove = try await change.chats("remove"), all = allow + deny + remove
        guard !all.isEmpty else { return answer(old) }
        guard Set(all).count == all.count else { throw McpError("Name each person or group in one list only.") }
        guard all.allSatisfy({ ["user", "bot", "group"].contains(change.reader.kind($0)) }) else { throw McpError("Exceptions are people and groups.") }
        guard allow.isEmpty || old.mode != .everybody else { throw McpError("Everybody is allowed already, so there is nobody to always allow; set_privacy changes the audience.") }
        guard deny.isEmpty || old.mode != .nobody else { throw McpError("Nobody is allowed already, so there is nobody to never allow; set_privacy changes the audience.") }
        // A person goes by their own id, a group by its chat's.
        func id(_ chat: Int64) -> Int64 { change.store.chats[chat]?.userId ?? chat }
        var new = old
        let removed = remove.map(id)
        new.allowed.removeAll(where: removed.contains)
        new.denied.removeAll(where: removed.contains)
        if !allow.isEmpty { new.setAllowed(new.allowed + allow.map(id).filter { !new.allowed.contains($0) }) }
        if !deny.isEmpty { new.setDenied(new.denied + deny.map(id).filter { !new.denied.contains($0) }) }
        guard new != old else { return answer(old).merging(["changed": false]) { $1 } }
        var facts = [about(name), McpChange.fact("Кому доступно", "Who may", shown(old.mode.rawValue))]
        if !allow.isEmpty { facts.append(McpChange.fact("Всегда разрешать", "Always allow", change.list(allow))) }
        if !deny.isEmpty { facts.append(McpChange.fact("Никогда не разрешать", "Never allow", change.list(deny))) }
        if !remove.isEmpty { facts.append(McpChange.fact("Убрать из исключений", "Take out of the exceptions", change.list(remove))) }
        let approved = try await change.confirm(alkuL("Изменить исключения приватности?", "Change Privacy Exceptions?"), alkuL("Изменить", "Change"), chats: all, facts)
        try await approved.send("setUserPrivacySettingRules", ["setting": setting, "rules": new.td(isGroup: isGroup(change)).fields])
        return answer(new).merging(["changed": true]) { $1 }
    }

    static func setPrivacy(_ change: McpChange) async throws -> Any {
        let arguments = change.arguments, setting = arguments.text("setting") ?? "", audience = arguments.text("audience")
        if setting == "gifts" { return try await setGifts(change) }
        guard let audience else { throw McpError("audience is required.") }
        if setting == "messages" {
            guard ["everybody", "premium"].contains(audience) else { throw McpError("For messages audience is everybody or premium.") }
            let now = try await change.read("getNewChatPrivacySettings"), price = now.int("incoming_paid_message_star_count") ?? 0
            guard price == 0 else { throw McpError("The user takes Stars for messages. AI tools can't change prices; the user does it in Settings → Privacy and Security → Messages.") }
            let opens = audience == "everybody"
            guard now.bool("allow_new_chats_from_unknown_users") != opens else { return ["setting": setting, "audience": audience, "stars": NSNull(), "changed": false] }
            let approved = try await change.confirm(alkuL("Изменить приватность?", "Change Privacy?"), alkuL("Изменить", "Change"), chats: [], [about(setting), McpChange.fact("Кто может писать", "Who may write", shown(audience))])
            try await approved.send("setNewChatPrivacySettings", ["settings": ["@type": "newChatPrivacySettings", "allow_new_chats_from_unknown_users": opens, "incoming_paid_message_star_count": 0] as [String: Any]])
            return ["setting": setting, "audience": audience, "stars": NSNull(), "changed": true]
        }
        guard let mode = PrivacyRules.Mode(rawValue: audience) else { throw McpError("audience is everybody, contacts or nobody.") }
        let (name, td, old) = try await rules(change)
        guard mode != old.mode else { return ["setting": name, "audience": audience, "changed": false] }
        var new = old
        new.mode = mode
        let approved = try await change.confirm(alkuL("Изменить приватность?", "Change Privacy?"), alkuL("Изменить", "Change"), chats: [], [about(name), McpChange.fact("Сейчас", "Now", shown(old.mode.rawValue)), McpChange.fact("Станет", "New", shown(audience))])
        try await approved.send("setUserPrivacySettingRules", ["setting": td, "rules": new.td(isGroup: isGroup(change)).fields])
        return ["setting": name, "audience": audience]
    }

    private static let gifts: [(name: String, field: String, title: (String, String))] = [
        ("unlimited", "unlimited_gifts", ("обычные", "unlimited")), ("limited", "limited_gifts", ("лимитированные", "limited")), ("unique", "upgraded_gifts", ("уникальные", "unique")),
        ("channel", "gifts_from_channels", ("от каналов", "from channels")), ("premium", "premium_subscription", ("Premium", "Premium")),
    ]

    private static func setGifts(_ change: McpChange) async throws -> Any {
        let arguments = change.arguments
        guard arguments.has("accept") || arguments.has("gift_button") else { throw McpError("For gifts pass accept or gift_button.") }
        guard !arguments.has("audience") else { throw McpError("Gifts have no audience: pass accept or gift_button.") }
        guard let now = try await change.read("getUserFullInfo", ["user_id": change.store.myId ?? 0]).object("gift_settings"), let types = now.object("accepted_gift_types") else { throw McpError("Telegram didn't tell the gift settings. Try again.") }
        let accept = arguments.has("accept") ? arguments.texts("accept") : gifts.filter { types.bool($0.field) }.map(\.name), button = arguments.optionalFlag("gift_button") ?? now.bool("show_gift_button")
        func answer(_ isChanged: Bool) -> [String: Any] { ["setting": "gifts", "accept": gifts.map(\.name).filter(accept.contains), "gift_button": button, "changed": isChanged] }
        guard gifts.contains(where: { types.bool($0.field) != accept.contains($0.name) }) || button != now.bool("show_gift_button") else { return answer(false) }
        guard change.store.users[change.store.myId ?? 0]?.isPremium == true else { throw McpError("Gift settings need Telegram Premium.") }
        var td: [String: Any] = ["@type": "acceptedGiftTypes"]
        for gift in gifts { td[gift.field] = accept.contains(gift.name) }
        let list = gifts.filter { accept.contains($0.name) }.map { alkuL($0.title.0, $0.title.1) }
        let approved = try await change.confirm(alkuL("Изменить приём подарков?", "Change Which Gifts You Accept?"), alkuL("Изменить", "Change"), chats: [], [McpChange.fact("Принимать", "Accept", list.isEmpty ? alkuL("никакие", "none") : list.joined(separator: ", ")), McpChange.fact("Кнопка подарка в чатах", "Gift button in chats", McpChange.onOff(button))])
        try await approved.send("setGiftSettings", ["settings": ["@type": "giftSettings", "show_gift_button": button, "accepted_gift_types": td] as [String: Any]])
        return answer(true)
    }
}

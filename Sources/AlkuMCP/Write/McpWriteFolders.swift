import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// Chat folders and their links.
@MainActor
enum McpWriteFolders {
    nonisolated static let group = McpToolGroup(changes: [
        "create_folder": create, "edit_folder": edit, "delete_folder": delete, "reorder_folders": reorder, "share_folder": share,
        "revoke_folder_link": revoke, "add_shared_folder": addShared, "folder_tags": tags,
    ])

    /// Telegram's emoji of the folder icons.
    static let icons = ["💬": "All", "✅": "Unread", "🔔": "Unmuted", "🤖": "Bots", "📢": "Channels", "👥": "Groups", "👤": "Private", "📁": "Custom", "📋": "Setup", "🐱": "Cat", "👑": "Crown", "⭐": "Favorite", "🌹": "Flower", "🎮": "Game", "🏠": "Home",
                        "❤": "Love", "🎭": "Mask", "🍸": "Party", "⚽": "Sport", "🎓": "Study", "📈": "Trade", "✈": "Travel", "💼": "Work", "🛫": "Airplane", "📖": "Book", "💡": "Light", "👍": "Like", "💰": "Money", "🎵": "Note", "🎨": "Palette"]
    static let colors = ["red", "orange", "violet", "green", "cyan", "blue", "pink"]
    private static let types: [(name: String, key: WritableKeyPath<ChatFolderRules, Bool>, title: (String, String))] = [
        ("contacts", \.includeContacts, ("контакты", "contacts")), ("non_contacts", \.includeNonContacts, ("не контакты", "non-contacts")), ("groups", \.includeGroups, ("группы", "groups")),
        ("channels", \.includeChannels, ("каналы", "channels")), ("bots", \.includeBots, ("боты", "bots")),
    ]

    private static func icon(_ emoji: String) throws -> String {
        guard let name = icons[emoji.replacingOccurrences(of: "\u{FE0F}", with: "")] else { throw McpError("Telegram has no folder icon \(McpText.line(emoji, limit: 10)). Icons: \(icons.keys.sorted().joined()).") }
        return name
    }

    static func json(_ id: Int64, _ rules: ChatFolderRules) -> [String: Any] {
        var object: [String: Any] = ["id": id, "title": rules.title, "chats_added": rules.included.count + rules.pinned.count]
        if let emoji = icons.first(where: { $0.value == rules.icon })?.key { object["emoji"] = emoji }
        let all = types.filter { rules[keyPath: $0.key] }.map(\.name)
        if !all.isEmpty { object["includes_all"] = all }
        if colors.indices.contains(rules.colorId) { object["color"] = colors[rules.colorId] }
        return object
    }

    private static func folder(_ change: McpChange) async throws -> (id: Int64, rules: ChatFolderRules) {
        guard let reference = change.arguments.text("folder") else { throw McpError("folder is required.") }
        let found = try change.reader.folder(reference)
        return (found.id, ChatFolderRules(try await change.read("getChatFolder", ["chat_folder_id": found.id])))
    }

    private static func about(_ rules: ChatFolderRules) -> McpChange.Fact { McpChange.fact("Папка", "Folder", McpText.line(rules.title)) }

    private static func title(_ change: McpChange, required: Bool) throws -> String? {
        let title = try change.text("title", limit: 48, required: required)
        guard (title?.count ?? 0) <= 12 else { throw McpError("A folder's title is at most 12 characters.") }
        return title
    }

    static func create(_ change: McpChange) async throws -> Any {
        var rules = ChatFolderRules(title: try title(change, required: true) ?? "", icon: try change.arguments.text("emoji").map(icon) ?? "")
        let chats = try await change.chats("chats")
        guard !chats.isEmpty else { throw McpError("chats must have at least one chat.") }
        rules.included = chats
        let approved = try await change.confirm(alkuL("Создать папку?", "Create a Folder?"), alkuL("Создать", "Create"), chats: chats, [about(rules), McpChange.fact("Чаты", "Chats", change.list(chats))])
        let info = try await approved.send("createChatFolder", ["folder": rules.td])
        return ["created": json(info.int("id") ?? 0, rules)]
    }

    static func edit(_ change: McpChange) async throws -> Any {
        let (id, old) = try await folder(change), arguments = change.arguments
        var rules = old, facts = [about(old)]
        if let title = try title(change, required: false), title != old.title { rules.title = title; rules.titleEntities = []; facts.append(McpChange.fact("Новое название", "New title", title)) }
        if let emoji = arguments.raw("emoji") { rules.icon = emoji.isEmpty ? "" : try icon(emoji); if rules.icon != old.icon { facts.append(McpChange.fact("Значок", "Icon", emoji.isEmpty ? alkuL("нет", "none") : emoji)) } }
        if let color = arguments.text("color") { rules.colorId = colors.firstIndex(of: color) ?? -1; if rules.colorId != old.colorId { facts.append(McpChange.fact("Цвет", "Color", color)) } }
        let add = try await change.chats("add_chats"), remove = try await change.chats("remove_chats")
        guard Set(add).isDisjoint(with: remove) else { throw McpError("A chat can't be both added and removed.") }
        let new = add.filter { !old.included.contains($0) && !old.pinned.contains($0) }
        rules.excluded.removeAll(where: add.contains)
        rules.included += new
        if !new.isEmpty { facts.append(McpChange.fact("Добавить чаты", "Add chats", change.list(new))) }
        rules.included.removeAll(where: remove.contains)
        rules.pinned.removeAll(where: remove.contains)
        // One that a type brings in stays out only as an exception.
        if rules.categories != 0 { rules.excluded += remove.filter { !rules.excluded.contains($0) } }
        if !remove.isEmpty { facts.append(McpChange.fact("Убрать чаты", "Remove chats", change.list(remove))) }
        if arguments.has("include_types") {
            let wanted = arguments.texts("include_types")
            for type in types { rules[keyPath: type.key] = wanted.contains(type.name) }
            if rules.categories != old.categories { facts.append(McpChange.fact("Включать все", "Include all", types.filter { rules[keyPath: $0.key] }.map { alkuL($0.title.0, $0.title.1) }.joined(separator: ", ").ifEmpty(alkuL("ничего", "nothing")))) }
        }
        for (name, key, title) in [("exclude_muted", \ChatFolderRules.excludeMuted, alkuL("Скрывать чаты без звука", "Hide muted chats")), ("exclude_read", \.excludeRead, alkuL("Скрывать прочитанные", "Hide read chats")), ("exclude_archived", \.excludeArchived, alkuL("Скрывать архивные", "Hide archived chats"))] {
            guard let value = arguments.optionalFlag(name), value != old[keyPath: key] else { continue }
            rules[keyPath: key] = value
            facts.append(.init(title: title, value: McpChange.onOff(value)))
        }
        guard !rules.isEmpty else { throw McpError("The folder would be empty: leave a chat or a chat type in it.") }
        guard facts.count > 1 else { return ["edited": json(id, old), "changed": false] }
        let approved = try await change.confirm(alkuL("Изменить папку?", "Change the Folder?"), alkuL("Изменить", "Change"), chats: new + remove, facts)
        try await approved.send("editChatFolder", ["chat_folder_id": id, "folder": rules.td])
        return ["edited": json(id, rules)]
    }

    static func delete(_ change: McpChange) async throws -> Any {
        let (id, rules) = try await folder(change)
        let approved = try await change.confirm(alkuL("Удалить папку?", "Delete the Folder?"), alkuL("Удалить", "Delete"), chats: [], [about(rules)], note: alkuL("Её чаты останутся в списке чатов.", "Its chats stay in the chat list."))
        try await approved.send("deleteChatFolder", ["chat_folder_id": id, "leave_chat_ids": [Int64]()])
        return ["deleted": json(id, rules)]
    }

    static func reorder(_ change: McpChange) async throws -> Any {
        var first: [ChatFolder] = []
        for reference in change.arguments.texts("order") { let found = try change.reader.folder(reference); if !first.contains(where: { $0.id == found.id }) { first.append(found) } }
        guard !first.isEmpty else { throw McpError("order is a list of folders.") }
        let all = change.store.folders, order = first + all.filter { folder in !first.contains { $0.id == folder.id } }
        let shown = order.filter { !change.access.isLocked(folder: $0.id) }
        let listed = shown.map { ["id": $0.id, "title": $0.title] as [String: Any] }
        if order.map(\.id) == all.map(\.id) { return ["folders": listed, "note": "The folders are already in this order."] }
        let approved = try await change.confirm(alkuL("Переставить папки?", "Reorder the Folders?"), alkuL("Переставить", "Reorder"), chats: [], [McpChange.fact("Новый порядок", "New order", shown.map { McpText.line($0.title) }.joined(separator: "\n"))])
        try await approved.send("reorderChatFolders", ["chat_folder_ids": order.map(\.id), "main_chat_list_position": change.store.mainListPosition])
        return ["folders": listed]
    }

    static func share(_ change: McpChange) async throws -> Any {
        let (id, rules) = try await folder(change), possible = try await change.read("getChatsForChatFolderInviteLink", ["chat_folder_id": id]).ids("chat_ids").filter { !change.access.isClosed($0) }
        let wanted = try await change.chats("chats"), chats = wanted.isEmpty ? possible : wanted
        guard !chats.isEmpty else { throw McpError("None of the folder's chats can be shared: only groups and channels where the user may invite people can.") }
        if let other = chats.first(where: { !possible.contains($0) }) { throw McpError("“\(change.reader.title(other))” can't be shared with this folder.") }
        let title = try change.text("title", limit: 32, required: false) ?? rules.title
        let approved = try await change.confirm(alkuL("Создать ссылку на папку?", "Create a Folder Link?"), alkuL("Создать", "Create"), chats: chats, [about(rules), McpChange.fact("Название ссылки", "Link name", title), McpChange.fact("Чаты", "Chats", change.list(chats))], note: alkuL("Любой со ссылкой сможет вступить в эти чаты.", "Anyone with the link can join these chats."))
        let link = try await approved.send("createChatFolderInviteLink", ["chat_folder_id": id, "name": title, "chat_ids": chats])
        return ["folder": json(id, rules), "link": link.string("invite_link") ?? "", "title": title, "chats": chats.map(change.reader.json)]
    }

    static func revoke(_ change: McpChange) async throws -> Any {
        let (id, rules) = try await folder(change), wanted = change.arguments.text("link") ?? ""
        let links = try await change.read("getChatFolderInviteLinks", ["chat_folder_id": id]).objects("invite_links").compactMap { $0.string("invite_link") }
        func code(_ link: String) -> Substring? { link.split(separator: "/").last }
        guard let link = links.first(where: { code($0) == code(wanted) }) else { throw McpError("This folder has no such link: folder_links has them.") }
        let approved = try await change.confirm(alkuL("Удалить ссылку на папку?", "Delete the Folder Link?"), alkuL("Удалить", "Delete"), chats: [], [about(rules), McpChange.fact("Ссылка", "Link", link)])
        try await approved.send("deleteChatFolderInviteLink", ["chat_folder_id": id, "invite_link": link])
        return ["folder": json(id, rules), "deleted": link]
    }

    static func addShared(_ change: McpChange) async throws -> Any {
        let link = change.arguments.text("link") ?? ""
        guard link.contains("/addlist/") || link.hasPrefix("tg://addlist") else { throw McpError("link is a t.me/addlist/… link.") }
        let info = try await change.read("checkChatFolderInviteLink", ["invite_link": link]), folder = info.object("chat_folder_info"), title = folder?.object("name")?.object("text")?.string("text") ?? ""
        let isNew = (folder?.int("id") ?? 0) == 0
        let new = info.ids("missing_chat_ids").filter { !change.access.isClosed($0) }, old = info.ids("added_chat_ids").filter { !change.access.isClosed($0) }
        await change.service.account.loadChats((new + old).filter { change.store.chats[$0] == nil })
        let listed = new.map { change.reader.json($0).merging(["joined": false]) { $1 } } + old.map { change.reader.json($0).merging(["joined": true]) { $1 } }
        let result: [String: Any] = ["folder": title, "added": !isNew, "chats": listed]
        guard change.arguments.flag("join") else { return result.merging(["note": "Pass join: true to add the folder and join the chats the user isn't in."]) { $1 } }
        guard isNew || !new.isEmpty else { return result.merging(["changed": false]) { $1 } }
        let approved = try await change.confirm(alkuL("Добавить папку и вступить в чаты?", "Add the Folder and Join Its Chats?"), alkuL("Добавить", "Add"), chats: new, [McpChange.fact("Папка", "Folder", McpText.line(title)), McpChange.fact("Вступить в чаты: \(new.count)", "Chats to join: \(new.count)", new.isEmpty ? alkuL("вы уже во всех", "you are in all of them") : change.list(new))])
        try await approved.send("addChatFolderByInviteLink", ["invite_link": link, "chat_ids": new])
        return ["joined": title, "chats": new.map(change.reader.json)]
    }

    static func tags(_ change: McpChange) async throws -> Any {
        let shown = change.store.latest["updateChatFolders"]?.bool("are_tags_enabled") ?? false, isPremium = change.store.options["is_premium"] as? Bool ?? false
        guard let show = change.arguments.optionalFlag("show") else { return ["shown": shown, "premium": isPremium, "note": "Pass show: true or false to change whether chats show their folder color tags."] }
        guard show != shown else { return ["shown": show, "changed": false] }
        let approved = try await change.confirm(show ? alkuL("Показывать метки папок?", "Show Folder Tags?") : alkuL("Скрыть метки папок?", "Hide Folder Tags?"), show ? alkuL("Показывать", "Show") : alkuL("Скрыть", "Hide"), chats: [])
        try await approved.send("toggleChatFolderTags", ["are_tags_enabled": show])
        return ["shown": show]
    }
}

extension String {
    func ifEmpty(_ other: String) -> String { isEmpty ? other : self }
}

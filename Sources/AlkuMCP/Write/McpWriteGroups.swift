import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// Groups and channels: made, joined and left; members, admins, permissions, links, topics, communities.
@MainActor
enum McpWriteGroups {
    nonisolated static let group = McpToolGroup(changes: [
        "create_group": createGroup, "create_channel": createChannel, "add_members": addMembers, "remove_member": removeMember, "edit_chat": editChat,
        "invite_link": createLink, "edit_invite_link": editLink, "revoke_invite_link": revokeLink, "delete_invite_link": deleteLink, "join_chat": join, "leave_chat": leave,
        "set_admin": setAdmin, "member_tag": memberTag, "restrict_member": restrict, "chat_permissions": permissions, "group_sticker_set": stickerSet, "give_boost": boost,
        "review_join_request": review, "delete_member_messages": deleteMemberMessages, "convert_to_supergroup": convert, "create_topic": createTopic, "edit_topic": editTopic,
        "topic_action": topicAction, "chat_options": options, "channel_direct_messages": directMessages, "set_forum": forum, "communities": communities,
    ])

    private static var forGood: String { alkuL("Вернуть это нельзя.", "This can't be undone.") }

    // MARK: New ones

    static func createGroup(_ change: McpChange) async throws -> Any {
        let title = try change.text("title", limit: 128) ?? "", users = try await change.people(), about = try change.text("about", limit: 255, required: false) ?? "", isForum = change.arguments.flag("forum")
        var facts = [McpChange.fact("Название", "Title", title)]
        if !about.isEmpty { facts.append(McpChange.fact("Описание", "Description", about)) }
        if !users.isEmpty { facts.append(McpChange.fact("Участники: \(users.count)", "Members: \(users.count)", change.list(users))) }
        if isForum { facts.append(McpChange.fact("Темы", "Topics", McpChange.onOff(true))) }
        let approved = try await change.confirm(alkuL("Создать группу?", "Create a Group?"), alkuL("Создать", "Create"), chats: users, facts), account = approved.account
        let chat: Int64, refused: [Int64]
        if isForum {
            chat = try await account.createSupergroup(title: title, channel: false, about: about, autoDelete: 0)
            refused = users.isEmpty ? [] : try await account.addMembers(users, to: chat)
            try await account.setForum(chat, true, mode: "tabs")
        } else {
            (chat, refused) = try await account.createGroup(title: title, members: users, autoDelete: 0)
            if !about.isEmpty { try await account.setChatDescription(chat, about) }
        }
        return made(change, chat, title, "group", refused)
    }

    private static func made(_ change: McpChange, _ chat: Int64, _ title: String, _ kind: String, _ refused: [Int64]) -> [String: Any] {
        var result: [String: Any] = ["created": ["id": String(chat), "title": title, "type": kind]]
        if !refused.isEmpty { result["not_added"] = refused.map(change.reader.identity); result["note"] = "Their privacy settings don't let the user add them: send them an invite link." }
        return result
    }

    static func createChannel(_ change: McpChange) async throws -> Any {
        let title = try change.text("title", limit: 128) ?? "", about = try change.text("about", limit: 255, required: false) ?? "", name = try username(change.arguments.text("username"))
        var facts = [McpChange.fact("Название", "Title", title)]
        if !about.isEmpty { facts.append(McpChange.fact("Описание", "Description", about)) }
        facts.append(McpChange.fact("Доступ", "Access", name.map { alkuL("публичный, t.me/\($0)", "public, t.me/\($0)") } ?? alkuL("частный", "private")))
        let approved = try await change.confirm(alkuL("Создать канал?", "Create a Channel?"), alkuL("Создать", "Create"), chats: [], facts)
        let chat = try await approved.account.createChannel(title: title, about: about)
        if let name {
            do { try await approved.account.setUsername(chat, name) } catch { return made(change, chat, title, "channel", []).merging(["note": "The channel is private: Telegram didn't take the username (\((error as? TDError)?.message ?? "\(error)"))."]) { $1 } }
        }
        return made(change, chat, title, "channel", [])
    }

    static func username(_ text: String?) throws -> String? {
        guard var name = text else { return nil }
        if name.hasPrefix("@") { name.removeFirst() }
        guard Account.usernameProblem(name) == nil, name.utf16.count <= 32 else { throw McpError("A username is 5 to 32 letters, digits or _, doesn't start with a digit or _ and doesn't end with _.") }
        return name
    }

    // MARK: Members

    static func addMembers(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group(), users = try await change.people()
        try change.require(rights.canAddMembers, "add people", in: chat)
        guard !users.isEmpty else { throw McpError("users is at least one person.") }
        let approved = try await change.confirm(alkuL("Добавить участников: \(users.count)?", "Add \(McpChange.many(users.count, "Member"))?"), alkuL("Добавить", "Add"), chats: [chat] + users, [change.place(chat), McpChange.fact("Кого", "Who", change.list(users))])
        var refused: [Int64] = []
        if rights.kind == .basicGroup {
            for user in users { refused += try await approved.send("addChatMember", ["chat_id": chat, "user_id": user, "forward_limit": 100]).objects("failed_to_add_members").compactMap { $0.int("user_id") } }
        } else { refused = try await approved.account.addMembers(users, to: chat) }
        var result: [String: Any] = ["added": users.filter { !refused.contains($0) }.map(change.reader.identity), "chat": change.reader.json(chat)]
        if !refused.isEmpty { result["not_added"] = refused.map(change.reader.identity) }
        return result
    }

    private static func member(_ change: McpChange, _ chat: Int64, _ user: Int64) async throws -> TDObject {
        guard let status = try await change.read("getChatMember", ["chat_id": chat, "member_id": Account.sender(user)]).object("status") else { throw McpError("Telegram didn't say who this is in the chat.") }
        return status
    }

    static func removeMember(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group(), user = try await change.person()
        try change.require(rights.canRestrict, "remove people", in: chat)
        guard user != change.store.myId else { throw McpError("To leave the chat use leave_chat.") }
        let status = try await member(change, chat, user)
        guard !["chatMemberStatusLeft", "chatMemberStatusBanned"].contains(status.type) else { throw McpError("They aren't a member of this chat.") }
        let approved = try await change.confirm(alkuL("Удалить участника?", "Remove the Member?"), alkuL("Удалить", "Remove"), chats: [chat, user], [change.place(chat), change.who(user)], note: alkuL("Вернуться можно, только если уберут из списка удалённых.", "They can come back only when taken off the list of removed users."))
        try await approved.account.ban(chat, user)
        return ["removed": change.reader.identity(user), "chat": change.reader.json(chat)]
    }

    /// "change_info" → "changeInfo", as ChatRights names it.
    private static func camel(_ name: String) -> String {
        let parts = name.split(separator: "_")
        return parts.dropFirst().reduce(String(parts.first ?? "")) { $0 + $1.prefix(1).uppercased() + $1.dropFirst() }
    }

    private static let rightTitles = [
        "changeInfo": ("менять профиль", "change info"), "postMessages": ("публиковать", "post messages"), "editMessages": ("редактировать публикации", "edit messages"), "deleteMessages": ("удалять сообщения", "delete messages"),
        "banUsers": ("блокировать участников", "ban users"), "inviteUsers": ("приглашать", "invite users"), "pinMessages": ("закреплять", "pin messages"), "addAdmins": ("назначать администраторов", "add new admins"),
        "anonymous": ("оставаться анонимным", "remain anonymous"), "manageCalls": ("управлять трансляциями", "manage video chats"), "manageTopics": ("управлять темами", "manage topics"), "postStories": ("публиковать истории", "post stories"),
        "editStories": ("редактировать истории", "edit stories"), "deleteStories": ("удалять истории", "delete stories"),
        "text": ("писать", "send text"), "photos": ("фото", "photos"), "videos": ("видео", "videos"), "videoMessages": ("видеосообщения", "video messages"), "files": ("файлы", "files"), "voice": ("голосовые", "voice messages"), "music": ("музыка", "music"),
        "stickers": ("стикеры и GIF", "stickers and GIFs"), "links": ("ссылки", "links"), "polls": ("опросы", "polls"), "reactions": ("реакции", "reactions"), "addMembers": ("добавлять участников", "add members"), "topics": ("создавать темы", "create topics"),
    ]
    private static func shown(_ names: some Collection<String>) -> String { names.isEmpty ? alkuL("ничего", "nothing") : names.map { rightTitles[$0].map { alkuL($0.0, $0.1) } ?? $0 }.sorted().joined(separator: ", ") }

    /// What the Mac's names forbid. Telegram has one permission for stickers and GIFs.
    static func denied(_ names: [String]) -> Set<String> {
        names.reduce(into: []) { result, name in
            switch name {
            case "send_text": result.insert("text")
            case "send_media": result.formUnion(ChatRights.permissionNames.filter { $0.media && !["links", "reactions"].contains($0.name) }.map(\.name))
            case "send_videos": result.formUnion(["videos", "videoMessages"])
            case "send_gifs", "send_stickers": result.insert("stickers")
            case "embed_links": result.insert("links")
            case "manage_topics": result.insert("topics")
            case "send_photos", "send_files", "send_voice", "send_music", "send_polls", "send_reactions": result.insert(String(name.dropFirst(5)))
            default: result.insert(camel(name))
            }
        }
    }

    static func setAdmin(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group(), user = try await change.person(), remove = change.arguments.flag("remove"), rank = try change.text("rank", limit: 16, required: false)
        try change.require(rights.canPromote, "choose admins", in: chat)
        guard user != change.store.myId else { throw McpError("The user's own rights can't be changed.") }
        guard !(remove && (rank != nil || change.arguments.has("rights"))) else { throw McpError("remove takes no rights and no rank.") }
        let status = try await member(change, chat, user)
        guard status.type != "chatMemberStatusCreator" else { throw McpError("The owner's rights can't be changed.") }
        if status.type == "chatMemberStatusAdministrator", !status.bool("can_be_edited") { throw McpError("Another admin chose this admin: the user can't change them.") }
        if remove, status.type != "chatMemberStatusAdministrator" { throw McpError("They aren't an admin of this chat.") }
        if rights.kind == .basicGroup, change.arguments.has("rights") { throw McpError("A basic group's admins have all rights: leave rights out.") }
        let standard = ["change_info", "delete_messages", "ban_users", "invite_users", "pin_messages", "manage_calls"], given = change.arguments.texts("rights"), granted = remove ? [] : given.isEmpty ? standard : given, names = granted.map(camel)
        if let missing = names.first(where: { !rights.has($0) }) { throw McpError("The user doesn't have the right \(missing) and can't give it.") }
        var facts = [change.place(chat), change.who(user)]
        if !remove { facts.append(McpChange.fact("Сможет", "Can", shown(names))) }
        if let rank { facts.append(McpChange.fact("Должность", "Title", rank)) }
        let approved = try await change.confirm(remove ? alkuL("Снять администратора?", "Remove the Admin?") : alkuL("Назначить администратора?", "Make an Admin?"), remove ? alkuL("Снять", "Remove") : alkuL("Назначить", "Make Admin"), chats: [chat, user], facts)
        if remove { try await approved.account.demote(chat, user) } else {
            try await approved.account.promote(chat, user, Set(names))
            if let rank { try await approved.account.setTag(chat, user, rank) }
        }
        return ["user": change.reader.identity(user), "chat": change.reader.json(chat), "rights": granted, "admin": !remove]
    }

    static func memberTag(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group(), user = try await change.person(), tag = try change.text("tag", limit: 16, required: false)
        guard !rights.isChannel else { throw McpError("Tags are for members of groups.") }
        let approved = try await change.confirm(tag == nil ? alkuL("Убрать метку участника?", "Remove the Member's Tag?") : alkuL("Задать метку участника?", "Set the Member's Tag?"), tag == nil ? alkuL("Убрать", "Remove") : alkuL("Задать", "Set"), chats: [chat, user], [change.place(chat), change.who(user)] + (tag.map { [McpChange.fact("Метка", "Tag", $0)] } ?? []))
        try await approved.account.setTag(chat, user, tag ?? "")
        return ["user": change.reader.identity(user), "chat": change.reader.json(chat), "tag": tag as Any? ?? NSNull()]
    }

    static func restrict(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group(), user = try await change.person(), ban = change.arguments.flag("ban"), lift = change.arguments.flag("unrestrict"), deny = change.arguments.texts("deny"), hours = change.arguments.number("hours", 0)
        try change.require(rights.canRestrict, "restrict people", in: chat)
        guard [ban, lift, !deny.isEmpty].filter({ $0 }).count == 1 else { throw McpError("Pass one of deny, ban or unrestrict.") }
        guard rights.kind != .basicGroup || ban else { throw McpError("A basic group has no restrictions for one member: remove_member removes them, convert_to_supergroup makes it a supergroup.") }
        guard !rights.isChannel || deny.isEmpty else { throw McpError("In a channel people can only be banned.") }
        guard user != change.store.myId else { throw McpError("The user can't restrict themselves.") }
        let status = try await member(change, chat, user)
        guard status.type != "chatMemberStatusCreator", status.type != "chatMemberStatusAdministrator" || status.bool("can_be_edited") else { throw McpError("The user can't restrict this admin.") }
        let until = hours == 0 || lift ? 0 : Int(Date().timeIntervalSince1970) + hours * 3600, isMember = !["chatMemberStatusLeft", "chatMemberStatusBanned"].contains(status.type) && (status.type != "chatMemberStatusRestricted" || status.bool("is_member"))
        let taken = denied(deny), term = McpChange.fact("Срок", "For", until == 0 ? alkuL("навсегда", "forever") : McpChange.span(hours * 3600))
        let approved: McpApproved
        if lift {
            approved = try await change.confirm(alkuL("Снять ограничения?", "Lift the Restrictions?"), alkuL("Снять", "Lift"), isDestructive: false, chats: [chat, user], [change.place(chat), change.who(user)])
            try await approved.account.unban(chat, user, isMember: isMember)
        } else if ban {
            approved = try await change.confirm(alkuL("Заблокировать участника в чате?", "Ban the Member from the Chat?"), alkuL("Заблокировать", "Ban"), chats: [chat, user], [change.place(chat), change.who(user), term])
            try await approved.account.ban(chat, user, until: until)
        } else {
            // What the group itself allows stays the most a member may do.
            let group = ChatRights.permissions(change.store.chats[chat]?.raw.object("permissions"))
            approved = try await change.confirm(alkuL("Ограничить участника?", "Restrict the Member?"), alkuL("Ограничить", "Restrict"), chats: [chat, user], [change.place(chat), change.who(user), McpChange.fact("Запретить", "Forbid", shown(taken)), term])
            try await approved.account.restrict(chat, user, group.subtracting(taken), until: until, isMember: isMember)
        }
        return ["user": change.reader.identity(user), "chat": change.reader.json(chat), "denied": ban ? ["read"] : deny, "until": until]
    }

    static func permissions(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group(), slow = change.arguments.number("slow_mode_seconds"), changes = change.arguments.has("deny"), deny = change.arguments.texts("deny")
        guard !rights.isChannel else { throw McpError("Channels have no member permissions.") }
        try change.require(rights.canRestrict, "change permissions", in: chat)
        guard changes || slow != nil else { throw McpError("Pass deny or slow_mode_seconds.") }
        guard slow == nil || rights.kind == .supergroup else { throw McpError("Slow mode is for supergroups.") }
        var facts = [change.place(chat)]
        if changes { facts.append(McpChange.fact("Запретить участникам", "Members can't", shown(denied(deny)))) }
        if let slow { facts.append(McpChange.fact("Медленный режим", "Slow mode", McpChange.span(slow))) }
        let approved = try await change.confirm(alkuL("Изменить права участников?", "Change the Members' Permissions?"), alkuL("Изменить", "Change"), chats: [chat], facts)
        if changes { try await approved.account.setPermissions(chat, Set(ChatRights.permissionNames.map(\.name)).subtracting(denied(deny))) }
        if let slow { try await approved.account.setSlowMode(chat, slow) }
        return ["chat": change.reader.json(chat), "denied": deny, "slow_mode_seconds": slow ?? -1]
    }

    static func deleteMemberMessages(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group(), user = try await change.person()
        guard rights.kind == .supergroup else { throw McpError("This works in supergroups only.") }
        try change.require(rights.has("deleteMessages"), "delete messages", in: chat)
        let approved = try await change.confirm(alkuL("Удалить все сообщения участника?", "Delete All of the Member's Messages?"), alkuL("Удалить все", "Delete All"), chats: [chat, user], [change.place(chat), change.who(user), McpWriteMessages.forWhom(true)], note: forGood)
        try await approved.send("deleteChatMessagesBySender", ["chat_id": chat, "sender_id": Account.sender(user)])
        return ["chat": change.reader.json(chat), "deleted_messages_of": change.reader.identity(user)]
    }

    static func review(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group(), approve = change.arguments.text("decision") == "approve", all = change.arguments.flag("all")
        try change.require(rights.canInviteByLink, "answer join requests", in: chat)
        guard all != change.arguments.has("user_id") else { throw McpError("Pass user_id or all: true.") }
        let found = try await change.read("getChatJoinRequests", ["chat_id": chat, "invite_link": "", "query": "", "limit": 100]), waiting = found.objects("requests").compactMap { $0.int("user_id") }
        let users: [Int64]
        if all { users = waiting } else {
            guard let id = change.arguments.text("user_id").flatMap({ Int64($0) }) else { throw McpError("user_id is an id from join_requests.") }
            if !waiting.contains(id), waiting.count >= Int(found.int("total_count") ?? 0) { throw McpError("This person isn't waiting to join: join_requests lists who is.") }
            users = [id]
        }
        guard !users.isEmpty else { throw McpError("Nobody is waiting to join “\(change.reader.title(chat))”.") }
        await change.service.account.loadUsers(users.filter { change.store.users[$0] == nil })
        let approved = try await change.confirm(approve ? alkuL("Принять в чат: \(users.count)?", "Approve \(McpChange.many(users.count, "Join Request"))?") : alkuL("Отклонить заявки: \(users.count)?", "Decline \(McpChange.many(users.count, "Join Request"))?"), approve ? alkuL("Принять", "Approve") : alkuL("Отклонить", "Decline"), isDestructive: !approve, chats: [chat], [change.place(chat), McpChange.fact("Кто", "Who", change.list(users))])
        // One by one, so that nobody who asked after the window was shown is let in with them.
        for user in users { try await approved.account.answerJoinRequest(chat, user, approve: approve) }
        let left = max(0, Int(found.int("total_count") ?? 0) - users.count)
        var result: [String: Any] = ["chat": change.reader.json(chat), "decision": approve ? "approved" : "declined", "who": all ? "all \(users.count)" as Any : change.reader.identity(users[0])]
        if all, left > 0 { result["left"] = left }
        return result
    }

    // MARK: The chat itself

    static func editChat(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group(), title = try change.text("title", limit: 128, required: false), about = change.arguments.raw("about")?.trimmingCharacters(in: .whitespacesAndNewlines)
        try change.require(rights.canChangeInfo, "change the title or description", in: chat)
        guard title != nil || about != nil else { throw McpError("Pass title or about.") }
        guard (about?.utf16.count ?? 0) <= 255 else { throw McpError("about is at most 255 characters.") }
        var facts = [change.place(chat)]
        if let title { facts.append(McpChange.fact("Новое название", "New title", title)) }
        if let about { facts.append(McpChange.fact("Новое описание", "New description", about.ifEmpty(alkuL("убрать", "removed")))) }
        let approved = try await change.confirm(alkuL("Изменить чат?", "Change the Chat?"), alkuL("Изменить", "Change"), chats: [chat], facts)
        if let title { try await approved.account.setChatTitle(chat, title) }
        if let about { try await approved.account.setChatDescription(chat, about) }
        return ["edited": change.reader.json(chat)]
    }

    static func stickerSet(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group()
        try change.require(rights.canChangeInfo && rights.isAdmin && rights.kind == .supergroup, "choose the group's stickers", in: chat)
        guard try await change.read("getSupergroupFullInfo", ["supergroup_id": rights.groupId]).bool("can_set_sticker_set") else { throw McpError("Telegram doesn't let this group have its own stickers yet: it needs more members.") }
        let set = change.arguments.has("set") ? try await McpWriteMedia.set(change, "set") : nil
        let approved = try await change.confirm(set == nil ? alkuL("Убрать набор стикеров группы?", "Remove the Group's Stickers?") : alkuL("Задать набор стикеров группы?", "Set the Group's Stickers?"), set == nil ? alkuL("Убрать", "Remove") : alkuL("Задать", "Set"), chats: [chat], [change.place(chat)] + (set.map { [McpWriteMedia.about($0)] } ?? []))
        try await approved.send("setSupergroupStickerSet", ["supergroup_id": rights.groupId, "sticker_set_id": set.map(McpWriteMedia.id) ?? "0"])
        return ["chat": change.reader.json(chat), "set": set?.string("name") ?? "none"]
    }

    static func boost(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group(), count = change.arguments.number("count", 1), now = Int64(Date().timeIntervalSince1970)
        guard rights.kind != .basicGroup else { throw McpError("Only channels and supergroups can be boosted.") }
        let free = try await change.read("getAvailableChatBoostSlots").objects("slots").filter { ($0.int("currently_boosted_chat_id") ?? 0) == 0 && ($0.int("cooldown_until_date") ?? 0) <= now }.compactMap { $0.int("slot_id") }
        guard free.count >= count else { throw McpError("The user has \(free.count) free boosts. More come with Telegram Premium; moving boosts from other chats is left to the user.") }
        let approved = try await change.confirm(alkuL("Отдать бусты: \(count)?", "Give \(McpChange.many(count, "Boost"))?"), alkuL("Отдать", "Boost"), chats: [chat], [change.place(chat), McpChange.fact("Свободных бустов", "Free boosts", String(free.count))], note: alkuL("Это бесплатно. Сутки буст нельзя передать другому чату.", "It is free. A boost can't be moved to another chat for a day."))
        _ = try await approved.account.boost(chat, slots: Array(free.prefix(count)))
        return ["chat": change.reader.json(chat), "boosts": count, "moved_from": [Any]()]
    }

    static func convert(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group()
        guard rights.kind == .basicGroup else { throw McpError("“\(change.reader.title(chat))” is a supergroup or channel already.") }
        try change.require(rights.isCreator, "convert the group", in: chat)
        let approved = try await change.confirm(alkuL("Превратить в супергруппу?", "Convert to a Supergroup?"), alkuL("Превратить", "Convert"), chats: [chat], [change.place(chat)], note: forGood)
        let new = try await approved.account.supergroupChat(chat)
        return ["converted": true, "chat": change.reader.json(new), "old_id": String(chat)]
    }

    static func join(_ change: McpChange) async throws -> Any {
        let reference = change.arguments.text("chat") ?? ""
        let isInvite = reference.range(of: #"^(https?://)?(t\.me|telegram\.me|telegram\.dog)/(\+|joinchat/)[A-Za-z0-9_-]+/?$"#, options: [.regularExpression, .caseInsensitive]) != nil || reference.hasPrefix("tg://join?invite=")
        let note = alkuL("Другие увидят, что вы вступили.", "The others see that you joined.")
        guard isInvite else {
            let (chat, rights) = try await change.group()
            guard !rights.isMember else { return ["joined": change.reader.json(chat), "note": "The user is a member already."] }
            let approved = try await change.confirm(alkuL("Вступить в чат?", "Join the Chat?"), alkuL("Вступить", "Join"), chats: [chat], [change.place(chat)], note: note)
            return try joined(change, try await approved.send("joinChat", ["chat_id": chat]), chat)
        }
        let link = reference.hasPrefix("tg:") || reference.lowercased().hasPrefix("http") ? reference : "https://" + reference
        let info = try await change.read("checkChatInviteLink", ["invite_link": link]), known = info.int("chat_id") ?? 0
        if known != 0, change.access.isClosed(known) { throw McpError(McpAccess.closed) }
        guard info.object("subscription_info") == nil else { throw McpError("Joining with this link costs Stars: only the user can do it.") }
        var facts = [McpChange.fact("Чат", "Chat", McpText.line(info.string("title") ?? "")), McpChange.fact("Участников", "Members", String(info.int("member_count") ?? 0)), McpChange.fact("Ссылка", "Link", link)]
        if info.bool("creates_join_request") { facts.append(McpChange.fact("Вступление", "Joining", alkuL("по заявке", "by request"))) }
        let approved = try await change.confirm(alkuL("Вступить в чат?", "Join the Chat?"), alkuL("Вступить", "Join"), chats: known == 0 ? [] : [known], facts, note: note)
        return try joined(change, try await approved.send("joinChatByInviteLink", ["invite_link": link]), known, info.string("title") ?? "")
    }

    private static func joined(_ change: McpChange, _ result: TDObject, _ chat: Int64, _ title: String = "") throws -> [String: Any] {
        func named(_ id: Int64) -> Any {
            if change.store.chats[id] != nil { return change.reader.json(id) as Any }
            return (id == 0 ? ["title": title] : ["id": String(id), "title": title]) as [String: String]
        }
        switch result.type {
        case "chatJoinResultRequestSent": return ["requested": true, "chat": named(chat), "note": "The admins have to approve the user first."]
        case "chatJoinResultDeclined": throw McpError("The chat declined the user.")
        case "chatJoinResultGuardBotApprovalRequired": throw McpError("A bot of this chat checks who joins: the user has to do it in AlkuGram's window.")
        default:
            return ["joined": named(result.int("chat_id") ?? chat)]
        }
    }

    static func leave(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group(), json = change.reader.json(chat)
        guard rights.isMember else { throw McpError("The user isn't a member of “\(change.reader.title(chat))”.") }
        let approved = try await change.confirm(alkuL("Выйти из чата?", "Leave the Chat?"), alkuL("Выйти", "Leave"), chats: [chat], [change.place(chat)], note: rights.isCreator ? alkuL("Вы владелец: после выхода им станет другой участник.", "You are the owner: after you leave another member becomes it.") : "")
        try await approved.send("leaveChat", ["chat_id": chat])
        return ["left": json]
    }

    // MARK: Invite links

    static func json(_ link: TDObject) -> [String: Any] {
        var object: [String: Any] = ["link": link.string("invite_link") ?? "", "joined": link.int("member_count") ?? 0]
        if let name = link.string("name"), !name.isEmpty { object["title"] = name }
        if link.bool("is_primary") { object["primary"] = true }
        if link.bool("creates_join_request") { object["needs_approval"] = true; object["pending_requests"] = link.int("pending_join_request_count") ?? 0 }
        if link.bool("is_revoked") { object["revoked"] = true }
        if let date = link.int("expiration_date"), date > 0 { object["expires"] = McpDates.text(date); if Double(date) < Date().timeIntervalSince1970 { object["expired"] = true } }
        if let limit = link.int("member_limit"), limit > 0 { object["usage_limit"] = limit }
        if link.object("subscription_pricing") != nil { object["paid_subscription"] = true }
        return object
    }

    private static func code(_ link: String) -> String { link.split(whereSeparator: { "/+=".contains($0) }).last.map(String.init) ?? link }

    /// One of the user's own links, by itself, its code or its name.
    private static func link(_ change: McpChange, _ chat: Int64, revoked: Bool) async throws -> TDObject {
        guard let wanted = change.arguments.text("link") else { throw McpError("link is required.") }
        let page = try await change.read("getChatInviteLinks", ["chat_id": chat, "creator_user_id": change.store.myId ?? 0, "is_revoked": revoked, "offset_date": 0, "offset_invite_link": "", "limit": 100]).objects("invite_links")
        let found = page.filter { code($0.string("invite_link") ?? "") == code(wanted) }, named = page.filter { McpTitles.plain($0.string("name") ?? "") == McpTitles.plain(wanted) }
        guard let first = found.first ?? named.first else { throw McpError("There is no such \(revoked ? "revoked " : "")link: invite_links has them.") }
        guard !found.isEmpty || named.count == 1 else { throw McpError("Several links are called so. Pass the link itself.") }
        return first
    }

    private static func limits(_ change: McpChange, expires: Int, limit: Int, byRequest: Bool) -> [McpChange.Fact] {
        [McpChange.fact("Действует", "Works", expires == 0 ? alkuL("всегда", "forever") : alkuL("до ", "until ") + McpWriter.shown(Date(timeIntervalSince1970: Double(expires)))), McpChange.fact("Вступить могут", "May join", byRequest ? alkuL("после одобрения", "after approval") : limit == 0 ? alkuL("сколько угодно людей", "any number of people") : String(limit))]
    }

    private static func inviting(_ change: McpChange) async throws -> Int64 {
        let (chat, rights) = try await change.group()
        try change.require(rights.canInviteByLink, "manage invite links", in: chat)
        return chat
    }

    static func createLink(_ change: McpChange) async throws -> Any {
        let chat = try await inviting(change), name = try change.text("title", limit: 32, required: false) ?? "", byRequest = change.arguments.flag("approval"), limit = change.arguments.number("usage_limit", 0)
        guard !byRequest || limit == 0 else { throw McpError("A link that needs approval can't have a usage limit.") }
        let expires = change.arguments.number("expire_hours").map { Int(Date().timeIntervalSince1970) + $0 * 3600 } ?? 0
        let approved = try await change.confirm(alkuL("Создать ссылку-приглашение?", "Create an Invite Link?"), alkuL("Создать", "Create"), chats: [chat], [change.place(chat)] + (name.isEmpty ? [] : [McpChange.fact("Название", "Name", name)]) + limits(change, expires: expires, limit: limit, byRequest: byRequest))
        let link = try await approved.account.saveInviteLink(chat, name: name, expires: expires, limit: limit, byRequest: byRequest)
        return ["chat": change.reader.json(chat), "link": link.string("invite_link") ?? ""]
    }

    static func editLink(_ change: McpChange) async throws -> Any {
        let chat = try await inviting(change), old = try await link(change, chat, revoked: false), arguments = change.arguments
        guard !old.bool("is_primary") else { throw McpError("The primary link can't be edited, only replaced with revoke_invite_link.") }
        guard old.object("subscription_pricing") == nil else { throw McpError("Paid subscription links are left to the user.") }
        guard !arguments.names.isDisjoint(with: ["title", "expire_hours", "usage_limit", "approval"]) else { throw McpError("Pass title, expire_hours, usage_limit or approval.") }
        let name = arguments.has("title") ? try change.text("title", limit: 32, required: false) ?? "" : old.string("name") ?? "", byRequest = arguments.optionalFlag("approval") ?? old.bool("creates_join_request")
        let expires = arguments.number("expire_hours").map { $0 == 0 ? 0 : Int(Date().timeIntervalSince1970) + $0 * 3600 } ?? Int(old.int("expiration_date") ?? 0), limit = arguments.number("usage_limit") ?? (byRequest ? 0 : Int(old.int("member_limit") ?? 0))
        guard !byRequest || limit == 0 else { throw McpError("A link that needs approval can't have a usage limit.") }
        let address = old.string("invite_link") ?? ""
        let approved = try await change.confirm(alkuL("Изменить ссылку-приглашение?", "Change the Invite Link?"), alkuL("Изменить", "Change"), chats: [chat], [change.place(chat), McpChange.fact("Ссылка", "Link", address), McpChange.fact("Название", "Name", name.ifEmpty(alkuL("нет", "none")))] + limits(change, expires: expires, limit: limit, byRequest: byRequest))
        let edited = try await approved.account.saveInviteLink(chat, link: address, name: name, expires: expires, limit: limit, byRequest: byRequest)
        return ["chat": change.reader.json(chat), "link": json(edited)]
    }

    static func revokeLink(_ change: McpChange) async throws -> Any {
        let chat = try await inviting(change), old = try await link(change, chat, revoked: false), address = old.string("invite_link") ?? "", isPrimary = old.bool("is_primary")
        let approved = try await change.confirm(alkuL("Отозвать ссылку-приглашение?", "Revoke the Invite Link?"), alkuL("Отозвать", "Revoke"), chats: [chat], [change.place(chat), McpChange.fact("Ссылка", "Link", address)], note: alkuL("По ней больше никто не вступит.", "Nobody can join with it any more.") + (isPrimary ? alkuL(" Вместо неё появится новая основная.", " A new primary link takes its place.") : ""))
        var result: [String: Any] = ["chat": change.reader.json(chat), "revoked": address]
        if isPrimary { result["new_primary_link"] = try await approved.account.replacePrimaryLink(chat).string("invite_link") ?? "" } else { try await approved.account.revokeInviteLink(chat, address) }
        return result
    }

    static func deleteLink(_ change: McpChange) async throws -> Any {
        let chat = try await inviting(change), all = change.arguments.flag("all_revoked")
        guard all != change.arguments.has("link") else { throw McpError("Pass link or all_revoked: true.") }
        let address = all ? nil : try await link(change, chat, revoked: true).string("invite_link")
        let approved = try await change.confirm(all ? alkuL("Удалить все отозванные ссылки?", "Delete All Revoked Links?") : alkuL("Удалить отозванную ссылку?", "Delete the Revoked Link?"), alkuL("Удалить", "Delete"), chats: [chat], [change.place(chat)] + (address.map { [McpChange.fact("Ссылка", "Link", $0)] } ?? []))
        if let address { try await approved.account.deleteRevokedLink(chat, address) } else { try await approved.account.deleteAllRevokedLinks(chat, creator: change.store.myId ?? 0) }
        return ["chat": change.reader.json(chat), "deleted": address ?? "all revoked links"]
    }

    // MARK: Topics

    private static func forumChat(_ change: McpChange) async throws -> (Int64, ChatRights) {
        let (chat, rights) = try await change.group()
        guard rights.isForum else { throw McpError("“\(change.reader.title(chat))” has no topics.") }
        return (chat, rights)
    }

    static func createTopic(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await forumChat(change), title = try change.text("title", limit: 128) ?? ""
        try change.require(rights.has("manageTopics") || rights.permissions.contains("topics"), "create topics", in: chat)
        let approved = try await change.confirm(alkuL("Создать тему?", "Create a Topic?"), alkuL("Создать", "Create"), chats: [chat], [change.place(chat), McpChange.fact("Название", "Title", title)])
        let made = try await approved.send("createForumTopic", ["chat_id": chat, "name": title, "is_name_implicit": false, "icon": ["@type": "forumTopicIcon", "color": 0x6FB9F0, "custom_emoji_id": "0"] as [String: Any]])
        return ["created": ["id": made.int("forum_topic_id") ?? 0, "title": title] as [String: Any], "chat": change.reader.json(chat)]
    }

    /// The topic with whether the user may change it.
    private static func managed(_ change: McpChange) async throws -> (chat: Int64, number: Int, title: String, info: TDObject) {
        let (chat, rights) = try await forumChat(change)
        guard let topic = try await change.topic(chat) else { throw McpError("topic is required.") }
        let info = try await change.read("getForumTopic", ["chat_id": chat, "forum_topic_id": topic.number])
        if change.arguments.text("action") != "mark_read" { try change.require(rights.has("manageTopics") || info.object("info")?.bool("is_outgoing") == true && ["edit_topic"].contains(change.tool.name), "manage this topic", in: chat) }
        return (chat, topic.number, topic.title, info)
    }

    static func editTopic(_ change: McpChange) async throws -> Any {
        let (chat, number, old, _) = try await managed(change), title = try change.text("title", limit: 128, required: false), closed = change.arguments.optionalFlag("closed")
        guard title != nil || closed != nil else { throw McpError("Pass title or closed.") }
        var facts = [change.place(chat), McpChange.fact("Тема", "Topic", McpText.line(old))]
        if let title { facts.append(McpChange.fact("Новое название", "New title", title)) }
        if let closed { facts.append(McpChange.fact("Писать в ней", "Writing in it", closed ? alkuL("закрыть", "closed") : alkuL("открыть", "opened"))) }
        let approved = try await change.confirm(alkuL("Изменить тему?", "Change the Topic?"), alkuL("Изменить", "Change"), chats: [chat], facts)
        if let title { try await approved.send("editForumTopic", ["chat_id": chat, "forum_topic_id": number, "name": title, "edit_icon_custom_emoji": false, "icon_custom_emoji_id": "0"]) }
        if let closed { try await approved.send("toggleForumTopicIsClosed", ["chat_id": chat, "forum_topic_id": number, "is_closed": closed]) }
        return ["topic": number, "edited": true]
    }

    static func topicAction(_ change: McpChange) async throws -> Any {
        let (chat, number, title, info) = try await managed(change), action = change.arguments.text("action") ?? "", facts = [change.place(chat), McpChange.fact("Тема", "Topic", McpText.line(title))]
        let result: [String: Any] = ["chat": change.reader.json(chat), "topic": number, "done": action]
        switch action {
        case "delete":
            guard info.object("info")?.bool("is_general") != true else { throw McpError("The General topic can't be deleted.") }
            let approved = try await change.confirm(alkuL("Удалить тему со всеми сообщениями?", "Delete the Topic with All Its Messages?"), alkuL("Удалить", "Delete"), chats: [chat], facts, note: forGood)
            try await approved.send("deleteForumTopic", ["chat_id": chat, "forum_topic_id": number])
        case "mark_read":
            guard (info.int("unread_count") ?? 0) > 0, let last = info.object("last_message")?.int("id") else { return result }
            let approved = try await change.confirm(alkuL("Отметить тему прочитанной?", "Mark the Topic as Read?"), alkuL("Прочитано", "Mark as Read"), isDestructive: false, chats: [chat], facts)
            try await approved.send("viewMessages", ["chat_id": chat, "message_ids": [last], "source": ["@type": "messageSourceForumTopicHistory"], "force_read": true])
        default:
            let pin = action == "pin"
            let approved = try await change.confirm(pin ? alkuL("Закрепить тему?", "Pin the Topic?") : alkuL("Открепить тему?", "Unpin the Topic?"), pin ? alkuL("Закрепить", "Pin") : alkuL("Открепить", "Unpin"), isDestructive: false, chats: [chat], facts)
            try await approved.send("toggleForumTopicIsPinned", ["chat_id": chat, "forum_topic_id": number, "is_pinned": pin])
        }
        return result
    }

    static func forum(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group(), raw = change.reader.supergroup(chat), layout = change.arguments.text("layout"), enabled = change.arguments.optionalFlag("enabled")
        guard !rights.isChannel else { throw McpError("Channels have no topics.") }
        let hadTabs = raw?.bool("has_forum_tabs") ?? false, isForum = enabled ?? rights.isForum, tabs = layout.map { $0 == "tabs" } ?? hadTabs
        var result: [String: Any] = ["chat": change.reader.json(chat), "topics": isForum, "layout": tabs ? "tabs" : "list"]
        guard enabled != nil || layout != nil else { return result }
        guard isForum || layout == nil else { throw McpError("Turn topics on to choose their layout.") }
        guard isForum != rights.isForum || tabs != hadTabs else { result["changed"] = false; return result }
        try change.require(rights.canSetForum || rights.isForum && rights.canChangeInfo, "change the topics", in: chat)
        let isLosing = rights.isForum && !isForum
        var facts = [change.place(chat), McpChange.fact("Темы", "Topics", McpChange.onOff(isForum))]
        if isForum { facts.append(McpChange.fact("Вид", "Layout", tabs ? alkuL("вкладки", "tabs") : alkuL("список", "list"))) }
        var notes: [String] = []
        if isLosing { notes.append(alkuL("Все темы сольются в один чат у всех участников.", "All topics merge into one chat for everyone.")) }
        if rights.kind == .basicGroup { notes.append(alkuL("Группа станет супергруппой, вернуть это нельзя.", "The group becomes a supergroup, which can't be undone.")) }
        let approved = try await change.confirm(alkuL("Изменить темы группы?", "Change the Group's Topics?"), alkuL("Изменить", "Change"), isDestructive: isLosing || rights.kind == .basicGroup, chats: [chat], facts, note: notes.joined(separator: "\n"))
        let group = try await approved.account.supergroupChat(chat)
        try await approved.account.setForum(group, isForum, mode: tabs ? "tabs" : "list")
        result["chat"] = change.reader.json(group)
        result["changed"] = true
        return result
    }

    // MARK: What an admin switches

    static func options(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group(), history = change.arguments.optionalFlag("history_for_new_members"), sign = change.arguments.optionalFlag("signatures")
        guard rights.kind != .basicGroup else { throw McpError("This works in supergroups and channels.") }
        try change.require(rights.isAdmin, "see these options", in: chat)
        let full = try await change.read("getSupergroupFullInfo", ["supergroup_id": rights.groupId]), group = change.reader.supergroup(chat)
        var now: [String: Any] = [:]
        if rights.isChannel { now["signatures"] = group?.bool("sign_messages") ?? false } else { now["history_for_new_members"] = full.bool("is_all_history_available") }
        guard history != nil || sign != nil else { return ["chat": change.reader.json(chat), "options": now] }
        guard history == nil || !rights.isChannel else { throw McpError("New subscribers of a channel always see earlier posts.") }
        guard sign == nil || rights.isChannel else { throw McpError("signatures is for channels only.") }
        try change.require(rights.has("changeInfo"), "change these options", in: chat)
        var facts = [change.place(chat)]
        if let history { facts.append(McpChange.fact("Старые сообщения новым участникам", "Earlier messages for new members", history ? alkuL("видны", "shown") : alkuL("скрыты", "hidden"))); now["history_for_new_members"] = history }
        if let sign { facts.append(McpChange.fact("Подписи авторов", "Author signatures", McpChange.onOff(sign))); now["signatures"] = sign }
        let approved = try await change.confirm(alkuL("Изменить настройки чата?", "Change the Chat's Settings?"), alkuL("Изменить", "Change"), chats: [chat], facts)
        if let history { try await approved.account.setAllHistory(chat, history) }
        if let sign { try await approved.account.setSignatures(chat, sign, profiles: group?.bool("show_message_sender") ?? false) }
        return ["chat": change.reader.json(chat), "options": now, "changed": true]
    }

    static func directMessages(_ change: McpChange) async throws -> Any {
        let (chat, rights) = try await change.group()
        guard rights.isChannel else { throw McpError("Direct messages are a channel's.") }
        try change.require(rights.has("changeInfo"), "manage direct messages", in: chat)
        let full = try await change.read("getSupergroupFullInfo", ["supergroup_id": rights.groupId]), isOn = change.reader.supergroup(chat)?.bool("has_direct_messages_group") ?? false, stars = isOn ? full.int("direct_messages_chat_id").flatMap(change.reader.supergroup)?.int("paid_message_star_count") ?? 0 : 0
        let now: [String: Any] = ["enabled": isOn, "price_stars": stars]
        guard let enabled = change.arguments.optionalFlag("enabled") else { return ["chat": change.reader.json(chat), "direct_messages": now, "note": "Pass enabled to change it. The price is left to the user."] }
        guard enabled != isOn else { return ["chat": change.reader.json(chat), "direct_messages": now, "changed": false] }
        let approved = try await change.confirm(enabled ? alkuL("Включить сообщения каналу?", "Turn Direct Messages On?") : alkuL("Выключить сообщения каналу?", "Turn Direct Messages Off?"), enabled ? alkuL("Включить", "Turn On") : alkuL("Выключить", "Turn Off"), isDestructive: !enabled, chats: [chat], [change.place(chat)], note: enabled ? alkuL("Подписчики смогут бесплатно писать каналу и предлагать публикации.", "Subscribers can write to the channel and suggest posts for free.") : "")
        try await approved.send("setChatDirectMessagesGroup", ["chat_id": chat, "is_enabled": enabled, "paid_message_star_count": 0])
        return ["chat": change.reader.json(chat), "direct_messages": ["enabled": enabled, "price_stars": 0] as [String: Any]]
    }

    // MARK: Communities

    private static func name(_ change: McpChange, _ id: Int64) -> String { change.store.communities[id]?.string("name") ?? "ID \(id)" }
    private static func community(_ change: McpChange, _ id: Int64) -> [String: Any] { ["id": String(id), "title": name(change, id), "type": "community"] }

    /// Whether the user has a right of a community's administrators.
    private static func may(_ change: McpChange, _ id: Int64, _ right: String) -> Bool {
        let status = change.store.communities[id]?.object("status")
        return status?.type == "communityMemberStatusCreator" || status?.type == "communityMemberStatusAdministrator" && status?.object("rights")?.bool(right) == true
    }

    static func communities(_ change: McpChange) async throws -> Any {
        let action = change.arguments.text("action") ?? "list", all = try await change.read("getJoinedCommunities").ids("community_ids")
        if action == "list" { return ["communities": all.map { community(change, $0) }, "note": "chats with community lists its groups and channels."] }
        if action == "create" {
            let title = try change.text("title", limit: 64) ?? "", (chat, rights) = try await change.group(), visible = change.arguments.optionalFlag("visible") ?? true
            try change.require(rights.isCreator && rights.kind != .basicGroup, "make a community from this chat", in: chat)
            let approved = try await change.confirm(alkuL("Создать сообщество?", "Create a Community?"), alkuL("Создать", "Create"), chats: [chat], [McpChange.fact("Название", "Title", title), change.place(chat), McpChange.fact("Чат в нём", "The chat in it", visible ? alkuL("виден всем", "everyone sees it") : alkuL("видят администраторы", "admins see it"))])
            let id = try await approved.send("createCommunity", ["name": title, "chat_id": chat, "is_chat_hidden": !visible]).int("id") ?? 0
            return ["community": ["id": String(id), "title": title, "type": "community"], "chat": change.reader.json(chat), "done": action]
        }
        guard let wanted = change.arguments.text("community") else { throw McpError("community is required.") }
        let found = all.filter { String($0) == wanted || McpTitles.plain(name(change, $0)) == McpTitles.plain(wanted) }
        guard let id = found.first else { throw McpError("There is no community “\(McpText.line(wanted))”: action list has them.") }
        guard found.count == 1 else { throw McpError("Several communities are called so. Pass an id.") }
        let about = McpChange.fact("Сообщество", "Community", McpText.line(name(change, id)))
        switch action {
        case "chats":
            let chats = try await change.read("getCommunityFullInfo", ["community_id": id]).objects("chats").filter { !change.access.isClosed($0.int("chat_id") ?? 0) }
            await change.service.account.loadChats(chats.compactMap { $0.int("chat_id") }.filter { change.store.chats[$0] == nil })
            return ["community": community(change, id), "chats": chats.map { change.reader.json($0.int("chat_id") ?? 0).merging(["visible": !$0.bool("is_hidden")]) { $1 } }]
        case "collapse":
            guard let collapsed = change.arguments.optionalFlag("collapsed") else { throw McpError("collapsed is true (show the community as one row in the chat list) or false.") }
            let approved = try await change.confirm(collapsed ? alkuL("Свернуть сообщество?", "Collapse the Community?") : alkuL("Развернуть сообщество?", "Expand the Community?"), collapsed ? alkuL("Свернуть", "Collapse") : alkuL("Развернуть", "Expand"), chats: [], [about])
            try await approved.send("toggleCommunityAreChatsCollapsed", ["community_id": id, "are_chats_collapsed": collapsed])
            return ["community": community(change, id), "collapsed": collapsed]
        case "requests", "approve", "decline":
            guard may(change, id, "can_edit_chat_list") else { throw McpError("Only admins of the community who manage its chats see its requests.") }
            let requests = try await change.read("getCommunityAddChatRequests", ["community_id": id, "offset": "", "limit": 50]).objects("requests").filter { !change.access.isClosed($0.int("chat_id") ?? 0) }
            if action == "requests" {
                await change.service.account.loadChats(requests.compactMap { $0.int("chat_id") }.filter { change.store.chats[$0] == nil })
                return ["community": community(change, id), "requests": requests.map { change.reader.json($0.int("chat_id") ?? 0).merging(["from": change.reader.identity($0.int("sender_user_id") ?? 0), "visible": !$0.bool("is_hidden"), "date": McpDates.text($0.int("date") ?? 0)]) { $1 } }]
            }
            let chat = try await change.chat(), approve = action == "approve"
            guard requests.contains(where: { $0.int("chat_id") == chat }) else { throw McpError("“\(change.reader.title(chat))” isn't waiting to be added.") }
            let approved = try await change.confirm(approve ? alkuL("Добавить чат в сообщество?", "Add the Chat to the Community?") : alkuL("Отклонить заявку чата?", "Decline the Chat's Request?"), approve ? alkuL("Добавить", "Add") : alkuL("Отклонить", "Decline"), isDestructive: !approve, chats: [chat], [about, change.place(chat)])
            try await approved.send("processCommunityAddChatRequest", ["community_id": id, "chat_id": chat, "approve": approve])
            return ["community": community(change, id), "chat": change.reader.json(chat), "approved": approve]
        default:
            let (chat, rights) = try await change.group(), link = action == "link", visible = change.arguments.optionalFlag("visible") ?? true
            guard rights.isCreator || may(change, id, "can_edit_chat_list") else { throw McpError("The user manages neither the chat nor the community.") }
            let approved = try await change.confirm(link ? alkuL("Добавить чат в сообщество?", "Add the Chat to the Community?") : alkuL("Убрать чат из сообщества?", "Remove the Chat from the Community?"), link ? alkuL("Добавить", "Add") : alkuL("Убрать", "Remove"), isDestructive: !link, chats: [chat], [about, change.place(chat)])
            if link {
                do { try await approved.send("addCommunityChat", ["community_id": id, "chat_id": chat, "is_hidden": !visible]) } catch let error as TDError where error.message == "COMMUNITY_REQUEST_CREATED" { return ["community": community(change, id), "chat": change.reader.json(chat), "requested": true, "note": "The community's admins have to approve it."] }
            } else { try await approved.send("removeCommunityChat", ["community_id": id, "chat_id": chat]) }
            return ["community": community(change, id), "chat": change.reader.json(chat), "done": action]
        }
    }
}

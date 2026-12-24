import AlkuCore
import Foundation
import TDClient

/// Demo mode's forum (Loom Builders), a channel's direct messages, and Saved Messages by chat and tag, kept as TDLib
/// keeps them: what is sent, created, renamed, closed or pinned shows here as on a real account.
extension DemoTopics {
    static let forum: Int64 = 3005, direct: Int64 = 4005

    /// The chats, told with the other demo chats.
    static func chats(now: Int) -> [TDObject] {
        func chat(_ id: Int64, _ title: String, _ group: Int64, _ text: String, topic: SendOptions.Topic, sender: Int64, ago: Int, unread: Int, order: Int, accent: Int) -> TDObject {
            let last: [String: Any] = ["@type": "message", "id": 5_000_000, "chat_id": id, "date": now - ago, "topic_id": topic.td,
                                       "sender_id": ["@type": "messageSenderUser", "user_id": sender] as [String: Any],
                                       "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": text, "entities": [] as [Any]] as [String: Any]] as [String: Any]]
            let chat: [String: Any] = [
                "@type": "chat", "id": id, "title": title, "type": ["@type": "chatTypeSupergroup", "supergroup_id": group, "is_channel": false] as [String: Any],
                "accent_color_id": accent, "unread_count": unread, "last_message": last, "view_as_topics": true,
                "permissions": ["@type": "chatPermissions", "can_send_basic_messages": true, "can_create_topics": true] as [String: Any],
                "positions": [["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": String(order), "is_pinned": false] as [String: Any]],
            ]
            return TDObject("updateNewChat", ["chat": chat])
        }
        return [
            TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 5, "member_count": 318, "is_forum": true, "has_forum_sidebar": true,
                                                         "status": ["@type": "chatMemberStatusCreator", "is_member": true]] as [String: Any]]),
            TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 6, "is_direct_messages_group": true, "is_administered_direct_messages_group": true,
                                                         "status": ["@type": "chatMemberStatusCreator"]] as [String: Any]]),
            chat(forum, "Loom Builders", 5, "The new gradients are in", topic: .forum(3), sender: 2003, ago: 4 * 86_400, unread: 4, order: 8_999_985, accent: 2),
            chat(direct, "AlkuGram News", 6, "Would you take a guest post about themes?", topic: .directMessages(2001), sender: 2001, ago: 5 * 86_400, unread: 1, order: 8_999_984, accent: 6),
        ]
    }

    func installForums() {
        func topic(_ id: Int, _ name: String, color: Int = 0x6FB9F0, unread: Int = 0, pinned: Bool = false, closed: Bool = false, own: Bool = false, muted: Bool = false, days: Int, _ texts: [(Int64, String)]) {
            forumTopics[id] = ForumTopic(id: id, name: name, color: color, isPinned: pinned, isClosed: closed, isOwn: own, unread: unread, muted: muted)
            for (n, (sender, text)) in texts.enumerated() {
                // Later messages have greater ids, below those of what is sent.
                let ago = days * 86_400 + (texts.count - n) * 240
                add(message(800_000 - Int64(ago / 10), Self.forum, .forum(id), text, ago: ago, from: sender), Self.forum, .forum(id))
            }
        }
        topic(1, "General", days: 6, [(2001, "Welcome! Everything that fits no other topic goes here"), (2005, "Hello from Kazan"), (1000, "Hi, glad to see you")])
        topic(2, "Rules and links", color: 0xFFD67E, pinned: true, closed: true, days: 20, [(2005, "Be kind, stay on topic, no builds from strangers")])
        topic(3, "Rendering", color: 0xCB86DB, unread: 3, days: 4, (0..<70).map { (Self.people[$0 % Self.people.count], "\($0 + 1). \(Self.lines[$0 % Self.lines.count])") } + [(2003, "The new gradients are in")])
        topic(4, "Linux packages", color: 0x8EEE98, own: true, days: 5, [(1000, "deb and rpm first, Flatpak later"), (2002, "Arch users will manage on their own")])
        topic(5, "Off-topic", color: 0xFF93B2, unread: 1, muted: true, days: 7, [(2006, "Has anyone seen the snow today?")])
        let shown = [forumTopics.keys.map { list(Self.forum, .forum($0)) }.joined(), directPeople.map { list(Self.direct, .directMessages($0)) }.joined()]
        account.history.insert(shown.flatMap { $0 })
        let server = demo.server
        func forumTopic(_ request: TDObject) -> Int? { request.int("chat_id") == Self.forum ? Int(request.int("forum_topic_id") ?? 0) : nil }
        func edit(_ name: String, _ change: @escaping (inout ForumTopic, TDObject) -> Void) {
            server.on(name) { [weak self] request in
                let id = name == "toggleGeneralForumTopicIsHidden" ? 1 : forumTopic(request)
                guard let self, let id, var topic = self.forumTopics[id] else { return Self.notFound }
                change(&topic, request)
                self.forumTopics[id] = topic
                server.push(TDObject("updateForumTopicInfo", ["info": self.info(topic)]))
                server.push(TDObject("updateForumTopic", self.forumState(topic)))
                return TDObject("ok")
            }
        }
        server.on("getForumTopics") { [weak self] request in
            guard let self, request.int("chat_id") == Self.forum else { return Self.notFound }
            let query = (request.string("query") ?? "").lowercased()
            let topics = self.forumTopics.values.filter { query.isEmpty || $0.name.lowercased().contains(query) }.sorted { self.order($0) > self.order($1) }
            return TDObject("forumTopics", ["total_count": topics.count, "topics": topics.map { self.object($0).fields }, "next_offset_date": 0, "next_offset_message_id": 0, "next_offset_forum_topic_id": 0])
        }
        server.on("getForumTopic") { [weak self] request in forumTopic(request).flatMap { self?.forumTopics[$0] }.flatMap { self?.object($0) } ?? Self.notFound }
        server.on("getForumTopicHistory") { [weak self] request in forumTopic(request).flatMap { id in self.map { Self.page($0.list(Self.forum, .forum(id)), request) } } ?? Self.notFound }
        server.on("createForumTopic") { [weak self] request in
            guard let self else { return Self.notFound }
            let id = (self.forumTopics.keys.max() ?? 1) + 1
            let topic = ForumTopic(id: id, name: request.string("name") ?? "", color: Int(request.object("icon")?.int("color") ?? 0), isOwn: true)
            self.forumTopics[id] = topic
            let first = self.message(self.demo.newId(), Self.forum, .forum(id), "", ago: 0, from: 1000, [
                "content": ["@type": "messageForumTopicCreated", "name": topic.name, "is_name_implicit": false, "icon": ["@type": "forumTopicIcon", "color": topic.color, "custom_emoji_id": "0"] as [String: Any]] as [String: Any]])
            self.add(first, Self.forum, .forum(id))
            server.push(TDObject("updateForumTopicInfo", ["info": self.info(topic)]))
            server.push(TDObject("updateNewMessage", ["message": first.fields]))
            return TDObject(self.info(topic))
        }
        edit("editForumTopic") { topic, request in if let name = request.string("name"), !name.isEmpty { topic.name = name } }
        edit("toggleForumTopicIsClosed") { $0.isClosed = $1.bool("is_closed") }
        edit("toggleForumTopicIsPinned") { $0.isPinned = $1.bool("is_pinned") }
        edit("toggleGeneralForumTopicIsHidden") { $0.isHidden = $1.bool("is_hidden") }
        edit("setForumTopicNotificationSettings") { $0.muted = ($1.object("notification_settings")?.int("mute_for") ?? 0) > 0 }
        server.on("deleteForumTopic") { [weak self] request in
            guard let id = forumTopic(request) else { return Self.notFound }
            self?.forumTopics[id] = nil
            return TDObject("ok")
        }
        server.on("getForumTopicDefaultIcons") { _ in TDObject("stickers", ["stickers": [] as [Any]]) }
        installDirect()
        installSaved()
    }

    struct ForumTopic {
        var id: Int, name: String, color: Int
        var isPinned = false, isClosed = false, isHidden = false, isOwn = false
        var unread = 0, muted = false
    }

    func info(_ topic: ForumTopic) -> [String: Any] {
        ["@type": "forumTopicInfo", "chat_id": Self.forum, "forum_topic_id": topic.id, "name": topic.name, "is_general": topic.id == 1, "is_outgoing": topic.isOwn,
         "is_closed": topic.isClosed, "is_hidden": topic.isHidden, "icon": ["@type": "forumTopicIcon", "color": topic.color, "custom_emoji_id": "0"] as [String: Any]]
    }

    private func order(_ topic: ForumTopic) -> Int64 { list(Self.forum, .forum(topic.id)).last.map(TopicStore.order) ?? 1 }

    private func forumState(_ topic: ForumTopic) -> [String: Any] {
        let ids = list(Self.forum, .forum(topic.id)).compactMap { $0.int("id") }
        return ["chat_id": Self.forum, "forum_topic_id": topic.id, "is_pinned": topic.isPinned, "last_read_inbox_message_id": ids.dropLast(topic.unread).last ?? 0,
                "last_read_outbox_message_id": ids.last ?? 0, "unread_mention_count": 0, "unread_reaction_count": 0,
                "notification_settings": ["@type": "chatNotificationSettings", "use_default_mute_for": !topic.muted, "mute_for": topic.muted ? 2_000_000_000 : 0] as [String: Any]]
    }

    func object(_ topic: ForumTopic) -> TDObject {
        var fields = forumState(topic)
        fields["info"] = info(topic)
        fields["order"] = String(order(topic))
        fields["unread_count"] = topic.unread
        if let last = list(Self.forum, .forum(topic.id)).last { fields["last_message"] = last.fields }
        return TDObject("forumTopic", fields)
    }

    // MARK: A channel's direct messages

    private func installDirect() {
        let server = demo.server
        let price: [String: Any] = ["@type": "suggestedPostPriceStar", "star_count": 250]
        add(message(800_001, Self.direct, .directMessages(2001), "Hello! I like the channel", ago: 5 * 86_400 + 400, from: 2001), Self.direct, .directMessages(2001))
        add(message(800_002, Self.direct, .directMessages(2001), "Would you take a guest post about themes?", ago: 5 * 86_400, from: 2001, [
            "suggested_post_info": ["@type": "suggestedPostInfo", "price": price, "send_date": now + 86_400, "state": ["@type": "suggestedPostStatePending"], "can_be_approved": true, "can_be_declined": true] as [String: Any]]), Self.direct, .directMessages(2001))
        add(message(700_001, Self.direct, .directMessages(2002), "When is the next version out?", ago: 6 * 86_400, from: 2002), Self.direct, .directMessages(2002))
        add(message(700_002, Self.direct, .directMessages(2002), "This week, if the tests agree", ago: 6 * 86_400 - 600, from: 1000), Self.direct, .directMessages(2002))
        account.history.insert(directPeople.flatMap { list(Self.direct, .directMessages($0)) })
        server.on("loadDirectMessagesChatTopics") { [weak self] _ in
            guard let self, !self.toldDirect else { return Self.notFound }
            self.toldDirect = true
            for person in self.directPeople { self.tellDirect(person, unread: person == 2001 ? 1 : 0) }
            return TDObject("ok")
        }
        server.on("getDirectMessagesChatTopicHistory") { [weak self] request in
            self.map { Self.page($0.list(Self.direct, .directMessages(request.int("topic_id") ?? 0)), request) } ?? Self.notFound
        }
        server.on("getMessageProperties", when: { $0.int("chat_id") == Self.direct }) { [weak self] request in
            guard let self, request.int("chat_id") == Self.direct else { return Self.notFound }
            let pending = self.directPeople.flatMap { self.list(Self.direct, .directMessages($0)) }.first { $0.int("id") == request.int("message_id") }?
                .object("suggested_post_info")?.object("state")?.type == "suggestedPostStatePending"
            return TDObject("messageProperties", ["can_be_approved": pending, "can_be_declined": pending, "can_add_offer": pending, "can_be_replied": true, "can_be_copied": true, "can_be_forwarded": true])
        }
        server.on("addOffer") { [weak self] request in
            guard let self, let old = self.directPeople.flatMap({ self.list(Self.direct, .directMessages($0)) }).first(where: { $0.int("id") == request.int("message_id") }) else { return Self.notFound }
            var fields = old.fields, info = request.object("options")?.object("suggested_post_info")?.fields ?? [:]
            info["@type"] = "suggestedPostInfo"
            info["state"] = ["@type": "suggestedPostStatePending"]
            fields["id"] = self.demo.newId()
            fields["date"] = self.now
            fields["is_outgoing"] = true
            fields["sender_id"] = ["@type": "messageSenderUser", "user_id": 1000] as [String: Any]
            fields["suggested_post_info"] = info
            let message = TDObject(fields)
            self.demo.onSent?(message)
            server.push(TDObject("updateNewMessage", ["message": fields]))
            return message
        }
        for (name, state) in [("approveSuggestedPost", "suggestedPostStateApproved"), ("declineSuggestedPost", "suggestedPostStateDeclined")] {
            server.on(name) { [weak self] request in
                guard let self, let id = request.int("message_id") else { return Self.notFound }
                for person in self.directPeople {
                    let key = Self.key(Self.direct, .directMessages(person))
                    guard let at = self.messages[key]?.firstIndex(where: { $0.int("id") == id }), var info = self.messages[key]?[at].object("suggested_post_info")?.fields else { continue }
                    info["state"] = ["@type": state]
                    info["can_be_approved"] = false
                    info["can_be_declined"] = false
                    self.messages[key]?[at]["suggested_post_info"] = info
                    server.push(TDObject("updateMessageSuggestedPostInfo", ["chat_id": Self.direct, "message_id": id, "suggested_post_info": info]))
                }
                return TDObject("ok")
            }
        }
        for name in ["setDirectMessagesChatTopicIsMarkedAsUnread", "deleteDirectMessagesChatTopicHistory", "readAllDirectMessagesChatTopicReactions"] { server.on(name) { _ in TDObject("ok") } }
    }

    var directPeople: [Int64] { [2001, 2002] }

    func tellDirect(_ person: Int64, unread: Int = 0) {
        let last = list(Self.direct, .directMessages(person)).last
        var topic: [String: Any] = ["@type": "directMessagesChatTopic", "chat_id": Self.direct, "id": person, "sender_id": ["@type": "messageSenderUser", "user_id": person] as [String: Any],
                                    "order": String(last.map(TopicStore.order) ?? 0), "unread_count": unread, "last_read_outbox_message_id": last?.int("id") ?? 0]
        if let last { topic["last_message"] = last.fields }
        demo.server.push(TDObject("updateDirectMessagesChatTopic", ["topic": topic]))
    }

    // MARK: Saved Messages

    static let savedTags = ["⭐", "📌"]

    private func installSaved() {
        let server = demo.server, me: Int64 = 1000
        func tagged(_ emoji: String?) -> [String: Any] {
            guard let emoji else { return [:] }
            return ["interaction_info": ["@type": "messageInteractionInfo", "reactions": ["@type": "messageReactions", "are_tags": true, "reactions": [
                ["@type": "messageReaction", "type": ["@type": "reactionTypeEmoji", "emoji": emoji] as [String: Any], "total_count": 1, "is_chosen": true] as [String: Any]]] as [String: Any]] as [String: Any]]
        }
        let items: [(Int64, Int64, String, Int, String?)] = [
            (3, 890_004, "Build notes: TDLib 1.8.72", 9 * 3_600, "📌"), (3, 890_005, "Buy tea", 8 * 3_600, nil),
            (2001, 890_003, "The recipe Marina promised", 30 * 3_600, "⭐"), (4001, 890_002, "AlkuGram for Linux: the plan", 50 * 3_600, "⭐"), (2, 890_001, "Forwarded from someone who hides", 70 * 3_600, nil),
        ]
        for (topic, id, text, ago, tag) in items { add(message(id, me, .savedMessages(topic), text, ago: ago, from: me, tagged(tag)), me, .savedMessages(topic)) }
        savedTopics = [3, 2001, 4001, 2]
        account.history.insert(savedTopics.flatMap { list(me, .savedMessages($0)) })
        server.on("loadSavedMessagesTopics") { [weak self] _ in
            guard let self, !self.toldSaved else { return Self.notFound }
            self.toldSaved = true
            for topic in self.savedTopics { self.tellSaved(topic) }
            return TDObject("ok")
        }
        server.on("getSavedMessagesTopicHistory") { [weak self] request in
            self.map { Self.page($0.list(me, .savedMessages(request.int("saved_messages_topic_id") ?? 0)), request) } ?? Self.notFound
        }
        server.on("getSavedMessagesTags") { [weak self] request in
            guard let self else { return Self.notFound }
            let all = self.saved(request.int("saved_messages_topic_id") ?? 0)
            return TDObject("savedMessagesTags", ["tags": Self.savedTags.compactMap { emoji -> [String: Any]? in
                let count = all.filter { Self.tag($0) == emoji }.count
                return count == 0 ? nil : ["@type": "savedMessagesTag", "tag": ["@type": "reactionTypeEmoji", "emoji": emoji] as [String: Any], "label": self.tagLabels[emoji] ?? "", "count": count]
            }])
        }
        server.on("setSavedMessagesTagLabel") { [weak self] request in
            guard let self, let emoji = request.object("tag")?.string("emoji") else { return Self.notFound }
            self.tagLabels[emoji] = request.string("label") ?? ""
            return TDObject("ok")
        }
        server.on("searchSavedMessages") { [weak self] request in
            guard let self else { return Self.notFound }
            let query = (request.string("query") ?? "").lowercased(), tag = request.object("tag")?.string("emoji")
            let found = self.saved(request.int("saved_messages_topic_id") ?? 0).filter { (tag == nil || Self.tag($0) == tag) && (query.isEmpty || MessagePreview.text($0).lowercased().contains(query)) }
            let page = Self.page(found, request)
            return TDObject("foundChatMessages", ["total_count": found.count, "messages": page.objects("messages").map(\.fields), "next_from_message_id": 0])
        }
        server.on("toggleSavedMessagesTopicIsPinned") { [weak self] request in
            guard let self, let id = request.int("saved_messages_topic_id") else { return Self.notFound }
            if request.bool("is_pinned") { self.pinnedSaved.insert(id) } else { self.pinnedSaved.remove(id) }
            self.tellSaved(id)
            return TDObject("ok")
        }
        server.on("deleteSavedMessagesTopicHistory") { [weak self] request in
            guard let self, let id = request.int("saved_messages_topic_id") else { return Self.notFound }
            self.messages[Self.key(me, .savedMessages(id))] = []
            self.tellSaved(id)
            return TDObject("ok")
        }
    }

    private func saved(_ topic: Int64) -> [TDObject] { (topic == 0 ? savedTopics : [topic]).flatMap { list(1000, .savedMessages($0)) } }
    private static func tag(_ message: TDObject) -> String? { message.object("interaction_info")?.object("reactions")?.objects("reactions").first?.object("type")?.string("emoji") }

    func tellSaved(_ id: Int64) {
        let last = list(1000, .savedMessages(id)).last
        let type: [String: Any] = id == 3 ? ["@type": "savedMessagesTopicTypeMyNotes"] : id == 2 ? ["@type": "savedMessagesTopicTypeAuthorHidden"] : ["@type": "savedMessagesTopicTypeSavedFromChat", "chat_id": id]
        var topic: [String: Any] = ["@type": "savedMessagesTopic", "id": id, "type": type, "is_pinned": pinnedSaved.contains(id), "order": String(last.map(TopicStore.order) ?? 0)]
        if let last { topic["last_message"] = last.fields }
        demo.server.push(TDObject("updateSavedMessagesTopic", ["topic": topic]))
    }
}

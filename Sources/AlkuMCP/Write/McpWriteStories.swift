import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// Stories: posting, changing, answering, albums and stealth mode.
@MainActor
enum McpWriteStories {
    nonisolated static let group = McpToolGroup(changes: [
        "post_story": post, "react_story": react, "reply_story": reply, "delete_story": delete, "show_story_on_profile": onProfile, "edit_story": edit, "hide_stories": hide, "story_albums": albums, "story_stealth": stealth,
    ])

    private static func me(_ change: McpChange) -> Int64 { change.store.myId ?? 0 }

    private static func story(_ change: McpChange, _ id: Int, of chat: Int64) async throws -> TDObject {
        guard let story = try? await change.read("getStory", ["story_poster_chat_id": chat, "story_id": id, "only_local": false]), story.type == "story" else { throw McpError("There is no story \(id) here: it was deleted, or this account can't see it.") }
        return story
    }

    private static func about(_ story: TDObject) -> McpChange.Fact {
        let kind = story.object("content")?.type == "storyContentVideo" ? alkuL("видео", "video") : alkuL("фото", "photo"), text = McpText.line(story.object("caption")?.string("text") ?? "", limit: 160)
        return McpChange.fact("История", "Story", ["№ \(story.int("id") ?? 0)", kind, McpDates.text(story.int("date") ?? 0), text].filter { !$0.isEmpty }.joined(separator: " · "))
    }

    /// `story_ids` or `story_id`, at most 50.
    private static func numbers(_ change: McpChange) throws -> [Int] {
        var ids: [Int] = []
        for id in change.arguments.numbers("story_ids") + (change.arguments.number("story_id").map { [$0] } ?? []) where !ids.contains(id) { ids.append(id) }
        guard ids.count <= 50 else { throw McpError("At most 50 stories at once.") }
        return ids
    }

    static func post(_ change: McpChange) async throws -> Any {
        let arguments = change.arguments, hours = arguments.number("hours") ?? 24, me = me(change)
        let file = try change.file(types: McpFile.pictures + ["mp4"])
        let limit = (change.store.options["story_caption_length_max"] as? NSNumber)?.intValue ?? 200, caption = arguments.has("caption") ? try change.formatted("caption", limit: 2048) : FormattedText("")
        guard caption.text.utf16.count <= limit else { throw McpError("The caption is at most \(limit) characters.") }
        var chat = me, facts = change.about(file)
        if arguments.has("chat") { chat = try await change.chat() }
        let isOwn = chat == me, privacy = arguments.text("privacy") ?? "contacts"
        guard hours == 24 || !isOwn || change.store.users[me]?.isPremium == true else { throw McpError("Stories of 6, 12 and 48 hours need Telegram Premium.") }
        var audience = StoryAudience(.everyone)
        if isOwn {
            audience = privacy == "everyone" ? StoryAudience(.everyone) : privacy == "close_friends" ? StoryAudience(.friends) : privacy == "only_me" ? StoryAudience(.selected) : StoryAudience(.contacts)
            let who = ["everyone": ("все", "everyone"), "contacts": ("ваши контакты", "your contacts"), "close_friends": ("близкие друзья", "close friends"), "only_me": ("только вы", "only you")][privacy] ?? ("", privacy)
            facts.append(McpChange.fact("Кто увидит", "Who sees it", alkuL(who.0, who.1)))
        } else {
            let (id, rights) = try await change.group()
            try change.require(rights.has("postStories"), "post stories", in: id)
            guard !arguments.has("privacy") else { throw McpError("A channel's or group's story is seen by everyone: leave out privacy.") }
            facts += [change.to(id), McpChange.fact("Кто увидит", "Who sees it", alkuL("все", "everyone"))]
        }
        switch StoryPermission(try await change.read("canPostStory", ["chat_id": chat])) {
        case .ok: break
        case .premium: throw McpError("Posting stories needs Telegram Premium here.")
        case .boost: throw McpError("This chat needs more boosts to post stories.")
        case .active, .weekly, .monthly: throw McpError("The limit of stories is reached for now.")
        case .error: throw McpError("Telegram doesn't let post a story here now.")
        }
        facts.append(McpChange.fact("Сколько видна", "Visible for", alkuL("\(hours) ч", "\(hours) hours")))
        let approved = try await change.confirm(alkuL("Опубликовать историю от вашего имени?", "Post a Story as You?"), alkuL("Опубликовать", "Post"), chats: isOwn ? [] : [chat], facts, text: caption.text, header: alkuL("Подпись", "Caption"))
        let media: StoryDraft.Media
        if file.type == "mp4" {
            let (path, seconds) = try await mcpInBackground { () -> (String, Double) in
                let path = try file.copy()
                guard let video = OutgoingFile(path: path), [.video, .gif].contains(video.kind), video.duration > 0 else { throw McpError("The video can't be read: it must be an MP4.") }
                return (path, Double(video.duration))
            }
            guard seconds <= 60 else { throw McpError("A story's video is at most 60 seconds; this one is \(Int(seconds)).") }
            media = .init(video: path, duration: seconds, isAnimation: false)
        } else { media = .init(photo: try await mcpInBackground { try file.jpeg(square: false) }) }
        var draft = StoryDraft(media: media, caption: caption, period: hours)
        draft.chatId = chat
        draft.audience = audience
        draft.toProfile = false
        let request = draft.request
        try await approved.send(request.type, request.fields)
        return ["posting": file.name, isOwn ? "privacy" : "chat": isOwn ? privacy : change.reader.json(chat) as Any, "hours": hours, "note": "It uploads in the background; read_stories shows it when it is posted."]
    }

    static func react(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat()
        guard let id = change.arguments.number("id") else { throw McpError("id is required, from read_stories.") }
        guard chat != me(change) else { throw McpError("This is the user's own story.") }
        let story = try await story(change, id, of: chat), text = change.arguments.text("emoji")
        func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{FE0F}", with: "") }
        var emoji: String?
        if let text {
            guard let found = change.store.activeReactions.first(where: { plain($0) == plain(text) }) else { throw McpError("emoji is one of \(change.store.activeReactions.joined()).") }
            emoji = found
        }
        let approved = try await change.confirm(emoji == nil ? alkuL("Убрать реакцию с истории?", "Remove the Reaction from the Story?") : alkuL("Поставить реакцию на историю?", "React to the Story?"), emoji == nil ? alkuL("Убрать", "Remove") : alkuL("Поставить", "React"), chats: [chat], [change.place(chat), about(story), McpChange.fact("Реакция", "Reaction", emoji ?? "—")],
                                                note: emoji == nil ? "" : alkuL("Автор узнает, что вы видели историю.", "The author learns that you have seen the story."))
        var fields: [String: Any] = ["story_poster_chat_id": chat, "story_id": id, "update_recent_reactions": true]
        if let emoji { fields["reaction_type"] = ["@type": "reactionTypeEmoji", "emoji": emoji] }
        try await approved.send("setStoryReaction", fields)
        return ["reacted": emoji ?? NSNull() as Any, "story": id, "chat": change.reader.json(chat)]
    }

    static func reply(_ change: McpChange) async throws -> Any {
        let chat = try await change.personalChat("user")
        guard let id = change.arguments.number("story_id") else { throw McpError("story_id is required, from read_stories.") }
        let story = try await story(change, id, of: chat), text = try change.formatted()
        guard story.bool("can_be_replied") else { throw McpError("This story doesn't take replies.") }
        let approved = try await change.confirm(alkuL("Ответить на историю от вашего имени?", "Reply to the Story as You?"), alkuL("Отправить", "Send"), chats: [chat], [change.to(chat), about(story)], text: text.text)
        let content: [String: Any] = ["@type": "inputMessageText", "text": text.td, "clear_draft": false]
        let sent = try await approved.deliver(content, to: chat, SendOptions(reply: .story(id, poster: chat)))
        return ["sent": true, "message_id": change.service.shown(sent.int("id") ?? 0), "story": id, "user": change.reader.json(chat)]
    }

    static func delete(_ change: McpChange) async throws -> Any {
        guard let id = change.arguments.number("story_id") else { throw McpError("story_id is required.") }
        let story = try await story(change, id, of: me(change))
        guard story.bool("can_be_deleted") else { throw McpError("This story can't be deleted.") }
        let approved = try await change.confirm(alkuL("Удалить историю?", "Delete the Story?"), alkuL("Удалить", "Delete"), chats: [], [about(story)], note: alkuL("Она исчезнет у всех и из архива.", "It disappears for everyone and from the archive."))
        try await approved.send("deleteStory", ["story_poster_chat_id": me(change), "story_id": id])
        return ["deleted_story": id]
    }

    static func onProfile(_ change: McpChange) async throws -> Any {
        let ids = try numbers(change)
        guard !ids.isEmpty, let shows = change.arguments.optionalFlag("on_profile") else { throw McpError("Pass story_id or story_ids, and on_profile.") }
        var stories: [TDObject] = []
        for id in ids { stories.append(try await story(change, id, of: me(change))) }
        guard stories.allSatisfy({ $0.bool("can_toggle_is_posted_to_chat_page") }) else { throw McpError("Some of these stories can't be shown on or taken off the profile.") }
        let approved = try await change.confirm(shows ? alkuL("Показать истории в профиле?", "Show the Stories on Your Profile?") : alkuL("Убрать истории из профиля?", "Take the Stories off Your Profile?"), shows ? alkuL("Показать", "Show") : alkuL("Убрать", "Take Off"), chats: [], stories.map(about))
        for id in ids { try await approved.send("toggleStoryIsPostedToChatPage", ["story_poster_chat_id": me(change), "story_id": id, "is_posted_to_chat_page": shows]) }
        return ["stories": ids, "on_profile": shows]
    }

    static func edit(_ change: McpChange) async throws -> Any {
        guard let id = change.arguments.number("story_id") else { throw McpError("story_id is required.") }
        let story = try await story(change, id, of: me(change)), text = change.arguments.raw("caption")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard story.bool("can_be_edited") else { throw McpError("This story can't be changed.") }
        let caption = text.isEmpty ? FormattedText("") : try change.formatted("caption", limit: 2048)
        let approved = try await change.confirm(alkuL("Изменить подпись истории?", "Change the Story's Caption?"), alkuL("Изменить", "Change"), chats: [], [about(story)], text: caption.text, header: caption.text.isEmpty ? alkuL("Подпись будет убрана", "The caption is removed") : alkuL("Новая подпись", "The new caption"))
        try await approved.send("editStory", ["story_poster_chat_id": me(change), "story_id": id, "caption": caption.td])
        return ["story": id, "caption": caption.text]
    }

    static func hide(_ change: McpChange) async throws -> Any {
        let chat = try await change.chat(), hides = change.arguments.optionalFlag("hidden") ?? true
        guard chat != me(change) else { throw McpError("These are the user's own stories.") }
        let approved = try await change.confirm(hides ? alkuL("Скрыть истории?", "Hide the Stories?") : alkuL("Показывать истории?", "Show the Stories?"), hides ? alkuL("Скрыть", "Hide") : alkuL("Показывать", "Show"), chats: [chat], [change.place(chat)])
        try await approved.send("setChatActiveStoriesList", ["chat_id": chat, "story_list": ["@type": hides ? "storyListArchive" : "storyListMain"]])
        return ["chat": change.reader.json(chat), "stories_hidden": hides, "note": hides ? "Their stories are in the archived list now; they aren't told." : "Their stories are in the story bar again."]
    }

    // MARK: Albums

    static func albums(_ change: McpChange) async throws -> Any {
        let arguments = change.arguments, action = arguments.text("action") ?? "list", me = me(change)
        let all = try await change.read("getChatStoryAlbums", ["chat_id": me]).objects("albums")
        if action == "list" {
            var list: [[String: Any]] = []
            for album in all {
                let stories = try? await change.read("getStoryAlbumStories", ["chat_id": me, "story_album_id": album.int("id") ?? 0, "offset": 0, "limit": 100]).objects("stories")
                list.append(["id": String(album.int("id") ?? 0), "title": album.string("name") ?? "", "stories": stories?.compactMap { $0.int("id") } ?? []])
            }
            return ["albums": list, "note": "create, rename, delete, add and remove change them; story ids come from story_archive."]
        }
        let ids = try numbers(change)
        func title() throws -> String {
            guard let title = try change.text("title", limit: 24), !title.isEmpty else { throw McpError("title is required.") }
            return title
        }
        func check() async throws -> [McpChange.Fact] {
            var facts: [McpChange.Fact] = []
            for id in ids { facts.append(about(try await story(change, id, of: me))) }
            return facts
        }
        if action == "create" {
            let title = try title(), facts = try await check()
            let approved = try await change.confirm(alkuL("Создать альбом историй?", "Create a Story Album?"), alkuL("Создать", "Create"), isDestructive: false, chats: [], [McpChange.fact("Альбом", "Album", title)] + facts)
            let album = try await approved.send("createStoryAlbum", ["story_poster_chat_id": me, "name": title, "story_ids": ids])
            return ["done": action, "album": String(album.int("id") ?? 0)]
        }
        let asked = arguments.text("album") ?? ""
        guard let album = all.first(where: { String($0.int("id") ?? 0) == asked }) ?? all.first(where: { $0.string("name")?.lowercased() == asked.lowercased() }) else { throw McpError("album is an id or title of: \(all.isEmpty ? "none yet" : all.compactMap { $0.string("name") }.joined(separator: ", ")).") }
        let id = album.int("id") ?? 0, fact = McpChange.fact("Альбом", "Album", album.string("name") ?? ""), place: [String: Any] = ["chat_id": me, "story_album_id": id]
        switch action {
        case "rename":
            let title = try title()
            let approved = try await change.confirm(alkuL("Переименовать альбом?", "Rename the Album?"), alkuL("Переименовать", "Rename"), isDestructive: false, chats: [], [fact, McpChange.fact("Новое название", "New title", title)])
            try await approved.send("setStoryAlbumName", place.merging(["name": title]) { $1 })
        case "delete":
            let approved = try await change.confirm(alkuL("Удалить альбом историй?", "Delete the Story Album?"), alkuL("Удалить", "Delete"), chats: [], [fact], note: alkuL("Сами истории останутся.", "The stories stay."))
            try await approved.send("deleteStoryAlbum", place)
        default:
            guard !ids.isEmpty else { throw McpError("story_ids are required.") }
            let adds = action == "add", facts = try await check()
            let approved = try await change.confirm(adds ? alkuL("Добавить истории в альбом?", "Add the Stories to the Album?") : alkuL("Убрать истории из альбома?", "Remove the Stories from the Album?"), adds ? alkuL("Добавить", "Add") : alkuL("Убрать", "Remove"), isDestructive: !adds, chats: [], [fact] + facts)
            try await approved.send(adds ? "addStoryAlbumStories" : "removeStoryAlbumStories", place.merging(["story_ids": ids]) { $1 })
        }
        return ["done": action, "album": String(id)]
    }

    // MARK: Stealth mode

    private static func state(_ change: McpChange) -> (json: [String: Any], active: Bool, waits: Bool) {
        let update = change.store.latest["updateStoryStealthMode"], now = Int64(Date().timeIntervalSince1970), active = update?.int("active_until_date") ?? 0, again = update?.int("cooldown_until_date") ?? 0
        var json: [String: Any] = ["active": active > now, "premium": change.store.users[me(change)]?.isPremium == true]
        if active > now { json["active_until"] = McpDates.text(active) }
        if again > now { json["available_again"] = McpDates.text(again) }
        return (json, active > now, again > now)
    }

    static func stealth(_ change: McpChange) async throws -> Any {
        let now = state(change)
        guard change.arguments.flag("enable") else { return now.json.merging(["note": "Pass enable: true to hide the user from story viewer lists: the last 5 minutes and the next 25 minutes."]) { $1 } }
        guard now.json["premium"] as? Bool == true else { throw McpError("Stealth mode needs Telegram Premium.") }
        guard !now.active else { return now.json.merging(["note": "Stealth mode is already on."]) { $1 } }
        guard !now.waits else { throw McpError("Stealth mode was used recently; it can be turned on again at \(now.json["available_again"] ?? "").") }
        let approved = try await change.confirm(alkuL("Включить режим невидимки?", "Turn On Stealth Mode?"), alkuL("Включить", "Turn On"), chats: [], note: alkuL("Просмотры историй за последние 5 минут и следующие 25 минут не будут видны авторам.", "Your story views of the last 5 minutes and the next 25 won't be seen by the authors."))
        try await approved.send("activateStoryStealthMode")
        // The dates come with an update.
        for _ in 0..<30 where !state(change).active { try await Task.sleep(nanoseconds: 100_000_000) }
        return state(change).json
    }
}

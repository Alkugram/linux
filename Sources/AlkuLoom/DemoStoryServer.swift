import AlkuCore
import Foundation
import TDClient

/// The demo server's half of posting and managing stories: it takes a new story, "uploads" it, keeps, edits and deletes
/// stories, and invents who viewed them. A caption with "fail" makes the upload fail.
public final class DemoStoryServer {
    private weak var account: Account?
    private let server: FakeTDServer
    /// Every story by its chat, newest first, the expired ones too.
    private var stories: [Int64: [TDObject]] = [:]
    private var pinned: [Int64: [Int]] = [:]
    /// The albums of a chat: id, name and stories, the newest added first.
    private var albums: [Int64: [(id: Int, name: String, stories: [Int])]] = [1000: [(1, "Trips", [4, 1]), (2, "Work", [])], 4001: [(3, "News", [42])]]
    private var nextAlbum = 10
    private var nextId = 100, nextTemporary = 2_000_000_001
    private var friends: [Int64] = [2001, 2003], hidden: [Int64] = [2004]
    private var now: Int { Int(Date().timeIntervalSince1970) }

    public init(account: Account, server: FakeTDServer) {
        self.account = account
        self.server = server
        for update in DemoStories.updates() where update.type == "updateStory" {
            guard let story = update.object("story"), let chat = story.int("poster_chat_id") else { continue }
            stories[chat, default: []].append(story)
        }
        // Older ones of your own: on the profile, and only in the archive.
        for (id, picture, days, kept) in [(4, 7, 3, true), (3, 1, 8, true), (2, 6, 20, false), (1, 3, 41, true)] {
            var story = stories[1000]?.first ?? TDObject("story")
            story["id"] = id
            story["date"] = now - days * 86400
            story["caption"] = ["@type": "formattedText", "text": "", "entities": [Any]()]
            story["is_posted_to_chat_page"] = kept
            story["content"] = Self.photo("demo:story:\(picture)", file: 0)
            stories[1000, default: []].append(story)
        }
        for chat in stories.keys { sort(chat); file(chat) }
        account.store.apply(TDObject("updateOption", ["name": "can_use_text_entities_in_story_caption", "value": ["@type": "optionValueBoolean", "value": true]]))
        install()
    }

    private func sort(_ chat: Int64) { stories[chat]?.sort { ($0.int("id") ?? 0) > ($1.int("id") ?? 0) } }

    /// Tells every story of the chat which albums it is in.
    private func file(_ chat: Int64) {
        for at in (stories[chat] ?? []).indices {
            let id = Int(stories[chat]?[at].int("id") ?? 0)
            stories[chat]?[at]["album_ids"] = (albums[chat] ?? []).filter { $0.stories.contains(id) }.map(\.id)
            stories[chat]?[at]["can_be_added_to_album"] = true
        }
    }

    private func album(_ request: TDObject, _ body: (inout (id: Int, name: String, stories: [Int])) -> Void) -> TDObject {
        guard let chat = request.int("chat_id"), let at = albums[chat]?.firstIndex(where: { $0.id == Int(request.int("story_album_id") ?? 0) }) else { return Self.missing }
        body(&albums[chat]![at])
        file(chat)
        return Self.td(albums[chat]![at])
    }
    private static func td(_ album: (id: Int, name: String, stories: [Int])) -> TDObject { TDObject("storyAlbum", ["id": album.id, "name": album.name]) }

    private func installAlbums() {
        server.on("getChatStoryAlbums") { [weak self] request in
            TDObject("storyAlbums", ["albums": (self?.albums[request.int("chat_id") ?? 0] ?? []).map { Self.td($0).fields }])
        }
        server.on("getStoryAlbumStories") { [weak self] request in
            guard let self, let chat = request.int("chat_id"), let album = self.albums[chat]?.first(where: { $0.id == Int(request.int("story_album_id") ?? 0) }) else { return Self.missing }
            let all = album.stories.compactMap { id in self.stories[chat]?.first { $0.int("id") == Int64(id) } }
            return TDObject("stories", ["total_count": all.count, "stories": all.dropFirst(Int(request.int("offset") ?? 0)).prefix(Int(request.int("limit") ?? 50)).map(\.fields), "pinned_story_ids": [Int]()])
        }
        server.on("createStoryAlbum") { [weak self] request in
            guard let self, let chat = request.int("story_poster_chat_id"), let name = request.string("name"), (1...12).contains(name.count) else { return Self.missing }
            let album = (id: self.nextAlbum, name: name, stories: request.ints("story_ids").map { Int($0) })
            self.nextAlbum += 1
            self.albums[chat, default: []].append(album)
            self.file(chat)
            return Self.td(album)
        }
        server.on("setStoryAlbumName") { [weak self] request in self?.album(request) { $0.name = request.string("name") ?? "" } ?? Self.missing }
        server.on("addStoryAlbumStories") { [weak self] request in
            let new = request.ints("story_ids").map { Int($0) }
            return self?.album(request) { $0.stories = new + $0.stories.filter { !new.contains($0) } } ?? Self.missing
        }
        server.on("removeStoryAlbumStories") { [weak self] request in
            let old = request.ints("story_ids").map { Int($0) }
            return self?.album(request) { $0.stories.removeAll { old.contains($0) } } ?? Self.missing
        }
        server.on("deleteStoryAlbum") { [weak self] request in
            guard let self, let chat = request.int("chat_id") else { return Self.missing }
            self.albums[chat]?.removeAll { $0.id == Int(request.int("story_album_id") ?? 0) }
            self.file(chat)
            return TDObject("ok")
        }
        server.on("reorderStoryAlbums") { [weak self] request in
            guard let self, let chat = request.int("chat_id") else { return Self.missing }
            let old = self.albums[chat] ?? []
            self.albums[chat] = request.ints("story_album_ids").compactMap { id in old.first { $0.id == Int(id) } }
            return TDObject("ok")
        }
    }

    private static func photo(_ path: String, file: Int) -> [String: Any] {
        ["@type": "storyContentPhoto", "photo": ["@type": "photo", "sizes": [["@type": "photoSize", "type": "w", "width": 1080, "height": 1920, "photo": [
            "@type": "file", "id": file, "size": 100, "expected_size": 100, "local": ["@type": "localFile", "is_downloading_completed": true, "path": path], "remote": ["@type": "remoteFile", "uploaded_size": 0],
        ] as [String: Any]] as [String: Any]]] as [String: Any]]
    }

    private func find(_ request: TDObject) -> (chat: Int64, index: Int)? {
        let chat = request.int("story_poster_chat_id") ?? 1000
        return stories[chat]?.firstIndex { $0.int("id") == request.int("story_id") }.map { (chat, $0) }
    }

    private static let missing = TDObject("error", ["code": 400, "message": "STORY_ID_INVALID"])

    /// Changes a story and tells the client.
    private func edit(_ request: TDObject, _ body: (inout TDObject) -> Void) -> TDObject {
        guard let (chat, index) = find(request), var story = stories[chat]?[index] else { return Self.missing }
        body(&story)
        stories[chat]?[index] = story
        server.push(TDObject("updateStory", ["story": story.fields]))
        return TDObject("ok")
    }

    /// The chat's stories that have not expired.
    private func pushActive(_ chat: Int64, list: String? = nil) {
        let active = (stories[chat] ?? []).filter { (Int($0.int("date") ?? 0)) > now - 86400 }.reversed()
        let before = account?.stories.active[chat]
        server.push(TDObject("updateChatActiveStories", ["active_stories": [
            "@type": "chatActiveStories", "chat_id": chat, "list": ["@type": list ?? (before?.list == .archive ? "storyListArchive" : "storyListMain")], "order": String(before?.order ?? 9), "can_be_archived": false,
            "max_read_story_id": before?.maxRead ?? 0, "stories": active.map { ["@type": "storyInfo", "story_id": $0.int("id") ?? 0, "date": $0.int("date") ?? 0, "is_for_close_friends": false, "is_live": false] as [String: Any] },
        ] as [String: Any]]))
    }

    private func install() {
        server.on("canPostStory") { request in request.int("chat_id") == 4002 ? TDObject("canPostStoryResultBoostNeeded") : TDObject("canPostStoryResultOk", ["story_count": 12]) }
        server.on("getChatsToPostStories") { [weak self] _ in
            let ids = [Int64(4001), 4002].filter { self?.account?.store.chats[$0] != nil }
            return TDObject("chats", ["total_count": ids.count, "chat_ids": ids])
        }
        server.on("getCloseFriends") { [weak self] _ in TDObject("users", ["total_count": self?.friends.count ?? 0, "user_ids": self?.friends ?? []]) }
        server.on("setCloseFriends") { [weak self] in self?.friends = $0.ints("user_ids"); return TDObject("ok") }
        server.on("getBlockedMessageSenders") { [weak self] request in
            guard request.object("block_list")?.type == "blockListStories", let self, (request.int("offset") ?? 0) == 0 else { return TDObject("messageSenders", ["total_count": 0, "senders": [Any]()]) }
            return TDObject("messageSenders", ["total_count": self.hidden.count, "senders": self.hidden.map { ["@type": "messageSenderUser", "user_id": $0] as [String: Any] }])
        }
        server.on("setMessageSenderBlockList") { [weak self] request in
            guard let self, let user = request.object("sender_id")?.int("user_id") else { return TDObject("ok") }
            self.hidden.removeAll { $0 == user }
            if request.object("block_list")?.type == "blockListStories" { self.hidden.append(user) }
            return TDObject("ok")
        }
        installAlbums()
        // Reporting: a reason, for "other" a comment too.
        server.on("reportStory") { request in
            switch request.string("option_id") ?? "" {
            case "": return TDObject("reportStoryResultOptionRequired", ["title": "What is wrong with this story?", "options": [("c3BhbQ==", "Spam"), ("dmlvbGVuY2U=", "Violence"), ("b3RoZXI=", "Other")].map {
                ["@type": "reportOption", "id": $0.0, "text": $0.1] as [String: Any] }])
            case "b3RoZXI=" where request.string("text")?.isEmpty != false: return TDObject("reportStoryResultTextRequired", ["option_id": "b3RoZXI=", "is_optional": false])
            default: return TDObject("reportStoryResultOk")
            }
        }
        server.on("activateStoryStealthMode") { [weak self] _ in
            guard let self else { return TDObject("ok") }
            self.server.push(TDObject("updateStoryStealthMode", ["active_until_date": self.now + 25 * 60, "cooldown_until_date": self.now + 3 * 3600]))
            return TDObject("ok")
        }
        server.on("setChatActiveStoriesList") { [weak self] request in
            guard let self, let chat = request.int("chat_id") else { return TDObject("ok") }
            self.pushActive(chat, list: request.object("story_list")?.type)
            return TDObject("ok")
        }
        server.on("getCurrentWeather") { request in
            // Nowhere near the equator: the weather that does not come.
            abs(request.object("location")?.double("latitude") ?? 0) < 1 ? TDObject("error", ["code": 400, "message": "LOCATION_INVALID"]) : TDObject("currentWeather", ["temperature": 21.4, "emoji": "⛅"])
        }
        server.on("getMessageProperties", when: { $0.int("chat_id") == 3001 }) { _ in TDObject("messageProperties", ["can_be_shared_in_story": true]) }
        server.on("postStory") { [weak self] in self?.post($0) ?? TDObject("ok") }
        server.on("editStory") { [weak self] request in
            self?.edit(request) { story in
                if let caption = request.object("caption") { story["caption"] = caption.fields }
                story["is_edited"] = true
            } ?? Self.missing
        }
        server.on("editStoryCover") { [weak self] in self?.edit($0) { _ in } ?? Self.missing }
        server.on("setStoryPrivacySettings") { [weak self] request in self?.edit(request) { $0["privacy_settings"] = request.object("privacy_settings")?.fields } ?? Self.missing }
        server.on("toggleStoryIsPostedToChatPage") { [weak self] request in self?.edit(request) { $0["is_posted_to_chat_page"] = request.bool("is_posted_to_chat_page") } ?? Self.missing }
        server.on("setChatPinnedStories") { [weak self] in self?.pinned[$0.int("chat_id") ?? 0] = $0.ints("story_ids").map { Int($0) }; return TDObject("ok") }
        server.on("deleteStory") { [weak self] request in
            guard let self, let (chat, index) = self.find(request) else { return Self.missing }
            self.stories[chat]?.remove(at: index)
            self.server.push(TDObject("updateStoryDeleted", ["story_poster_chat_id": chat, "story_id": request.int("story_id") ?? 0]))
            return TDObject("ok")
        }
        for (name, archive) in [("getChatPostedToChatPageStories", false), ("getChatArchivedStories", true)] {
            server.on(name) { [weak self] request in
                let chat = request.int("chat_id") ?? 0, from = request.int("from_story_id") ?? 0, pinned = self?.pinned[chat] ?? []
                // The kept ones, or every expired or posted one of yours.
                let all = (self?.stories[chat] ?? []).filter { archive || $0.bool("is_posted_to_chat_page") }
                let page = all.filter { from == 0 || ($0.int("id") ?? 0) < from }.prefix(Int(request.int("limit") ?? 50))
                return TDObject("stories", ["total_count": all.count, "stories": page.map(\.fields), "pinned_story_ids": archive ? [] : pinned])
            }
        }
        for name in ["getStoryInteractions", "getChatStoryInteractions"] { server.on(name) { [weak self] in self?.interactions($0) ?? TDObject("storyInteractions") } }
    }

    private func post(_ request: TDObject) -> TDObject {
        guard let chat = request.int("chat_id"), let content = request.object("content") else { return Self.missing }
        let temporary = nextTemporary, id = nextId, file = temporary, caption = request.object("caption")
        nextTemporary += 1
        nextId += 1
        let path = (content.object("photo") ?? content.object("video"))?.string("path") ?? ""
        var media = Self.photo(path, file: file)
        if content.type == "inputStoryContentVideo" {
            media = ["@type": "storyContentVideo", "video": ["@type": "storyVideo", "duration": content.double("duration") ?? 1, "width": 720, "height": 1280, "is_animation": content.bool("is_animation"), "video": [
                "@type": "file", "id": file, "size": 100, "expected_size": 100, "local": ["@type": "localFile", "is_downloading_completed": true, "path": path],
            ] as [String: Any]] as [String: Any]]
        }
        let areas: [[String: Any]] = request.object("areas")?.objects("areas").map { area in
            var type = area.object("type")?.fields ?? [:]
            type["@type"] = ((type["@type"] as? String) ?? "").replacingOccurrences(of: "inputStory", with: "story")
            return ["@type": "storyArea", "position": area.object("position")?.fields ?? [:], "type": type]
        } ?? []
        let mine = chat == account?.store.myId
        func story(_ id: Int, posting: Bool) -> TDObject {
            TDObject("story", [
                "id": id, "poster_chat_id": chat, "date": now, "is_being_posted": posting, "is_posted_to_chat_page": request.bool("is_posted_to_chat_page"), "can_be_deleted": true, "can_be_edited": !posting,
                "can_be_forwarded": !request.bool("protect_content"), "can_be_replied": false, "can_set_privacy_settings": mine && !posting, "can_toggle_is_posted_to_chat_page": !posting, "can_get_interactions": !posting,
                "privacy_settings": request.object("privacy_settings")?.fields ?? [:], "content": media, "areas": areas, "caption": caption?.fields ?? [:], "album_ids": request.ints("album_ids"),
                "interaction_info": ["@type": "storyInteractionInfo", "view_count": 0, "forward_count": 0, "reaction_count": 0, "recent_viewer_user_ids": [Any]()] as [String: Any],
            ])
        }
        let pending = story(temporary, posting: true)
        server.push(TDObject("updateStory", ["story": pending.fields]))
        for step in 1...8 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) * 0.4) { [server] in
                server.push(TDObject("updateFile", ["file": ["@type": "file", "id": file, "size": 100, "expected_size": 100, "remote": ["@type": "remoteFile", "is_uploading_active": step < 8, "is_uploading_completed": step == 8, "uploaded_size": step * 100 / 8] as [String: Any]] as [String: Any]]))
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) { [weak self] in
            guard let self else { return }
            if caption?.string("text")?.lowercased().contains("fail") == true {
                self.server.push(TDObject("updateStoryPostFailed", ["story": pending.fields, "error": ["@type": "error", "code": 400, "message": "MEDIA_INVALID"] as [String: Any]]))
                return
            }
            let done = story(id, posting: false)
            self.stories[chat, default: []].insert(done, at: 0)
            for album in done.ints("album_ids") { if let at = self.albums[chat]?.firstIndex(where: { $0.id == Int(album) }) { self.albums[chat]?[at].stories.insert(id, at: 0) } }
            self.file(chat)
            self.server.push(TDObject("updateStoryPostSucceeded", ["story": done.fields, "old_story_id": temporary]))
            self.pushActive(chat)
        }
        return pending
    }

    /// Everyone the demo knows has seen it, some with a reaction, one shared it.
    private func interactions(_ request: TDObject) -> TDObject {
        guard let (chat, index) = find(request), let story = stories[chat]?[index], let store = account?.store else { return Self.missing }
        let info = story.object("interaction_info"), seen = Int(info?.int("view_count") ?? 0), query = (request.string("query") ?? "").lowercased()
        let users = store.users.values.filter { $0.id != store.myId && $0.type == "userTypeRegular" }.sorted { $0.id < $1.id }.prefix(seen)
        let reactions = ["❤", "🔥", "👍"], reacted = Int(info?.int("reaction_count") ?? 0)
        var rows: [[String: Any]] = users.enumerated().map { at, user in
            var type: [String: Any] = ["@type": "storyInteractionTypeView"]
            if at < min(3, reacted) { type["chosen_reaction_type"] = at == 1 ? ["@type": "reactionTypeCustomEmoji", "custom_emoji_id": String(DemoStickers.heart)] : ["@type": "reactionTypeEmoji", "emoji": reactions[at % 3]] as [String: Any] }
            var row: [String: Any] = ["@type": "storyInteraction", "actor_id": ["@type": "messageSenderUser", "user_id": user.id] as [String: Any], "interaction_date": now - 300 * (at + 1), "type": type]
            if hidden.contains(user.id) { row["block_list"] = ["@type": "blockListStories"] }
            return row
        }
        if !query.isEmpty { rows = rows.filter { row in (row["actor_id"] as? [String: Any])?["user_id"].flatMap { TDObject(["v": $0]).int("v") }.flatMap { store.users[$0] }.map { "\($0.firstName) \($0.lastName)".lowercased().contains(query) } == true } }
        if request.bool("only_contacts") { rows = Array(rows.prefix(2)) }
        return TDObject("storyInteractions", ["total_count": rows.count, "total_forward_count": info?.int("forward_count") ?? 0, "total_reaction_count": reacted, "interactions": rows, "next_offset": ""])
    }
}

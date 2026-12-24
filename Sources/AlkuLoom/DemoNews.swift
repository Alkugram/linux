import AlkuCore
import Foundation
import TDClient

/// Demo mode's News: invented channels and posts, and a stand-in for the server's feeds that pages, recommends and keeps
/// the topics as TDLib describes them. `--no-news` leaves News out, as for accounts Telegram does not offer it to.
public final class DemoNews {
    private unowned let account: Account
    private var posts: [TDObject] = [], nextId: Int64 = 400 << 20
    private var given: Set<Int64> = [], batch: Int64 = 0, topics: [Int] = []
    private var mark: [String: Any]
    static let joined: [(Int64, String, String)] = [(4001, "AlkuGram News", "alkugram_demo"), (4201, "Window Systems Weekly", "windows_demo"), (4202, "City Bikes", "bikes_demo")]
    static let others: [(Int64, String, String)] = [(4101, "Desktop News Demo", "desktop_demo"), (4102, "Open Clients Demo", "clients_demo"), (4103, "Nightly Builds Demo", "nightly_demo"), (4203, "Night Sky", "sky_demo")]

    public init(account: Account, server: FakeTDServer, now: Date = Date()) {
        self.account = account
        let t = Int(now.timeIntervalSince1970)
        mark = [:]
        for (id, title, name) in Self.joined.dropFirst() + Self.others.suffix(1) {
            let isMember = id < 4203
            let positions: [[String: Any]] = isMember ? [["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": String(100 + id), "is_pinned": false]] : []
            account.store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": id, "member_count": Int(id - 4190) * 1730, "is_channel": true,
                "status": ["@type": isMember ? "chatMemberStatusMember" : "chatMemberStatusLeft"], "usernames": ["@type": "usernames", "active_usernames": [name], "editable_username": name] as [String: Any]] as [String: Any]]))
            account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": id, "title": title, "accent_color_id": Int(id % 7), "positions": positions,
                "type": ["@type": "chatTypeSupergroup", "supergroup_id": id, "is_channel": true] as [String: Any]] as [String: Any]]))
        }
        account.store.apply(TDObject("updateOption", ["name": "is_newsfeed_available", "value": ["@type": "optionValueBoolean", "value": true]]))

        let words = [
            "The tab bar, the list and the reader are the Mac's own documents now, so a change there reaches Linux the same day.",
            "Three small things from this week.\n\nThe file dialog remembers its folder.\nThe tray icon follows the theme.\nPasting a picture keeps its transparency.\n\nThe next build measures text with the same tables the page is drawn with, which is why long posts no longer jump by a pixel when they open. It also stops the cursor from blinking in a window that is not in front.\n\nThank you for the reports: twelve of them are closed, and two led to fixes in the renderer itself.",
            "Morning route along the river is open again.",
            "Screenshots of the new settings, light and dark.",
            "Wayland or X11? We asked eighty people what they run at home and what they run at work, and the answers did not match.",
            "Release notes, as a file.",
            "Tonight the clouds stay away until two.",
            "A compositor in four hundred lines: the slides and the code.",
        ]
        func text(_ value: String) -> [String: Any] {
            var entities: [[String: Any]] = []
            if value.hasPrefix("Three small") { entities = [["@type": "textEntity", "offset": 0, "length": 34, "type": ["@type": "textEntityTypeBold"]]] }
            return ["@type": "formattedText", "text": value, "entities": entities]
        }
        func file(_ id: Int64, _ path: String, _ size: Int) -> [String: Any] {
            ["@type": "file", "id": id, "size": size, "expected_size": size, "local": ["@type": "localFile", "is_downloading_completed": !path.isEmpty, "path": path] as [String: Any], "remote": ["@type": "remoteFile"] as [String: Any]]
        }
        func photo(_ id: Int64, _ w: Int, _ h: Int, _ caption: String) -> [String: Any] {
            ["@type": "messagePhoto", "caption": text(caption), "photo": ["@type": "photo", "sizes": [["@type": "photoSize", "type": "x", "width": w, "height": h, "photo": file(id, "demo", 200_000)] as [String: Any]]] as [String: Any]]
        }
        func add(_ chat: Int64, _ ago: Int, _ content: [String: Any], album: Int64 = 0, seed: Int) {
            nextId += 1 << 20
            var info: [String: Any] = ["@type": "messageInteractionInfo", "view_count": 900 + seed * 137, "forward_count": seed % 23, "reactions": ["@type": "messageReactions", "reactions": [
                ["@type": "messageReaction", "type": ["@type": "reactionTypeEmoji", "emoji": "👍"] as [String: Any], "total_count": 12 + seed % 40, "is_chosen": seed % 5 == 0] as [String: Any],
                ["@type": "messageReaction", "type": ["@type": "reactionTypeEmoji", "emoji": "🔥"] as [String: Any], "total_count": 3 + seed % 9, "is_chosen": false] as [String: Any],
            ]] as [String: Any]]
            if seed % 3 == 0 { info["reply_info"] = ["@type": "messageReplyInfo", "reply_count": 4 + seed] as [String: Any] }
            posts.append(TDObject("message", ["id": nextId, "chat_id": chat, "date": t - ago, "is_channel_post": true, "is_outgoing": false, "media_album_id": String(album), "edit_date": 0,
                "sender_id": ["@type": "messageSenderChat", "chat_id": chat] as [String: Any], "interaction_info": info, "content": content]))
        }
        let channels = Self.joined + Self.others
        for index in (0..<90).reversed() {
            let chat = channels[(index * 3 + index / 4) % channels.count].0, ago = 40 + index * index * 90, id = Int64(70_000 + index * 10)
            switch index % 8 {
            case 3 where index % 16 == 3: for n in 0..<3 { add(chat, ago, photo(id + Int64(n), n == 1 ? 900 : 1280, n == 1 ? 1200 : 800, n == 0 ? words[3] : ""), album: 9_000 + Int64(index), seed: index) }
            case 3: add(chat, ago, photo(id, 1280, 720, words[3]), seed: index)
            case 5: add(chat, ago, ["@type": "messageDocument", "caption": text(words[5]), "document": ["@type": "document", "file_name": "release-notes-\(index).pdf", "mime_type": "application/pdf", "document": file(id, "", 482_000)] as [String: Any]], seed: index)
            case 6: add(chat, ago, photo(id, 800, 1100, words[6]), seed: index)
            case 7: add(chat, ago, ["@type": "messageText", "text": text(words[7] + " https://example.com/compositor"), "link_preview": ["@type": "linkPreview", "url": "https://example.com/compositor", "display_url": "example.com/compositor", "site_name": "example.com",
                "title": "A compositor in 400 lines", "description": text("Damage, buffers and one honest frame clock, explained with pictures.")] as [String: Any]], seed: index)
            default: add(chat, ago, ["@type": "messageText", "text": text(words[index % 8])], seed: index)
            }
        }
        posts.reverse()
        let feed = posts.filter { post in Self.joined.contains { $0.0 == post.int("chat_id") } }
        mark = Self.position(feed[min(4, feed.count - 1)])
        answer(server)
    }

    private static func position(_ message: TDObject) -> [String: Any] {
        ["@type": "newsfeedPosition", "date": Int(message.int("date") ?? 0), "chat_id": message.int("chat_id") ?? 0, "message_id": message.int("id") ?? 0]
    }
    private static func order(_ position: TDObject) -> (Int64, Int64, Int64) { (position.int("date") ?? 0, position.int("chat_id") ?? 0, position.int("message_id") ?? 0) }

    private func answer(_ server: FakeTDServer) {
        server.on("getNewsfeed") { [unowned self] request in
            let folder = request.int("chat_folder_id") ?? 0
            let feed = posts.filter { post in
                guard let chat = post.int("chat_id"), Self.joined.contains(where: { $0.0 == chat }) else { return false }
                return folder == 0 || account.store.order(chat, in: .folder(folder)) != 0
            }
            let from = request.object("from_position") ?? (request.bool("from_read_position") ? TDObject(mark) : nil)
            let start = from.map { from in feed.firstIndex { Self.order(TDObject(Self.position($0))) < Self.order(from) } ?? feed.count } ?? 0
            let first = max(0, start + Int(request.int("offset") ?? 0)), page = feed.dropFirst(first).prefix(Int(request.int("limit") ?? 20))
            if request.bool("from_read_position") { DispatchQueue.main.async { server.push(TDObject("updateNewsfeedReadPosition", ["chat_folder_id": folder, "read_position": self.mark])) } }
            return TDObject("messages", ["total_count": feed.count, "messages": page.map(\.fields)])
        }
        server.on("readNewsfeed") { [unowned self] in mark = $0.object("position")?.fields ?? mark; return TDObject("ok") }
        server.on("getRecommendedNewsfeed") { [unowned self] request in
            recommend(posts.filter { !given.contains($0.int("id") ?? 0) }, limit: request.bool("refresh") && !given.isEmpty ? 3 : min(24, Int(request.int("limit") ?? 24)), topics: given.isEmpty)
        }
        server.on("searchRecommendedNewsfeed") { [unowned self] request in
            let query = request.string("query") ?? ""
            return recommend(posts.filter { HistoryMessage($0).text.localizedCaseInsensitiveContains(query) }, limit: 30, topics: false, keeps: false)
        }
        server.on("getMessages", when: { ($0.int("chat_id") ?? 0) > 4000 }) { [unowned self] request in
            let ids = Set(request.ints("message_ids"))
            return TDObject("messages", ["messages": posts.filter { ids.contains($0.int("id") ?? 0) }.map(\.fields)])
        }
        server.on("getNewsfeedInterestCategories") { [unowned self] _ in
            let all = [("Technology", "💻"), ("Design", "🎨"), ("Science", "🔬"), ("Travel", "✈️"), ("Music", "🎧"), ("Photography", "📷"), ("Cycling", "🚲"), ("Cooking", "🍳"), ("Space", "🪐")]
            return TDObject("newsfeedInterestCategories", ["categories": all.enumerated().map { ["@type": "newsfeedInterestCategory", "id": $0.offset + 1, "title": $0.element.0, "emoji": $0.element.1, "custom_emoji_id": "0"] as [String: Any] },
                                                           "selected_category_ids": topics])
        }
        server.on("setNewsfeedInterestCategories") { [unowned self] in topics = $0.ints("category_ids").map { Int($0) }; return TDObject("ok") }
        server.on("setNewsfeedMessageInterest", TDObject("ok"))
        server.on("toggleChatIsHiddenFromChatLists") { [unowned self] request in
            join(request.int("chat_id") ?? 0, member: true, hidden: request.bool("is_hidden_from_chat_lists"), server)
            return TDObject("chatJoinResultSuccess", ["chat_id": request.int("chat_id") ?? 0])
        }
        server.on("leaveChat", when: { ($0.int("chat_id") ?? 0) > 4100 }) { [unowned self] request in
            join(request.int("chat_id") ?? 0, member: false, hidden: false, server)
            return TDObject("ok")
        }
    }

    private func join(_ chat: Int64, member: Bool, hidden: Bool, _ server: FakeTDServer) {
        guard var group = account.store.supergroups[chat]?.fields else { return }
        group["status"] = ["@type": member ? "chatMemberStatusMember" : "chatMemberStatusLeft"]
        group["is_hidden_from_chat_lists"] = hidden
        server.push(TDObject("updateSupergroup", ["supergroup": group]))
    }

    /// Each post is recommended once; an album comes whole.
    private func recommend(_ from: [TDObject], limit: Int, topics: Bool, keeps: Bool = true) -> TDObject {
        batch += 1
        var items: [[String: Any]] = [], albums: Set<Int64> = []
        for post in from where items.count < limit {
            let id = post.int("id") ?? 0, album = post.int("media_album_id") ?? 0
            if keeps { given.insert(id) }
            guard album != 0 else { items.append(["@type": "newsfeedItemMessage", "message": post.fields, "recommendation_rank": items.count]); continue }
            guard albums.insert(album).inserted else { continue }
            let all = posts.filter { $0.int("media_album_id") == album }
            if keeps { given.formUnion(all.compactMap { $0.int("id") }) }
            items.append(["@type": "newsfeedItemMessageAlbum", "messages": all.map(\.fields), "first_recommendation_rank": items.count])
        }
        if topics, items.count > 2 { items.insert(["@type": "newsfeedItemInterestCategories"], at: 2) }
        return TDObject("newsfeedRecommendations", ["recommendation_id": String(batch), "items": items])
    }
}

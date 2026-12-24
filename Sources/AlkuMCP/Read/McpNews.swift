import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// The News tab: its two feeds, its search, and what For You recommends by. Nothing here marks a post as read or counts a view.
@MainActor
enum McpNews {
    nonisolated static let reading = McpToolGroup(["news_feed", "search_news"]) { context, arguments in
        let reader = context.reader
        try available(reader)
        if context.tool.name == "search_news" { return try await search(reader, arguments) }
        guard arguments.text("feed") == "for_you" else { return try await added(reader, arguments) }
        guard !arguments.flag("unread_only") else { throw McpError("unread_only works with feed “added”: For you has no read mark.") }
        return try await forYou(reader, arguments)
    }

    nonisolated static let changing = McpToolGroup(changes: ["news_feedback": feedback, "news_interests": interests])

    private static func available(_ reader: McpReader) throws {
        let news = reader.service.account.news
        guard news.isOffered else { throw McpError("Telegram doesn't offer News to this account.") }
        guard news.isAvailable else { throw McpError("Telegram gives News only to Premium users.") }
    }

    // MARK: Posts

    private static func link(_ reader: McpReader, _ chat: Int64, _ number: Int) -> String? {
        if let name = reader.username(chat) { return "https://t.me/\(name)/\(number)" }
        return reader.channelOrSupergroup(chat).map { "https://t.me/c/\($0)/\(number)" }
    }

    /// One entry for a post; an album is known by its message with a caption, like in the tab.
    private static func json(_ reader: McpReader, _ messages: [TDObject], limit: Int) async -> [[String: Any]] {
        var albums = Set<String>(), order: [String] = [], posts: [String: [TDObject]] = [:]
        for message in messages where !HistoryMessage(message).isService {
            let chat = message.int("chat_id") ?? 0, album = message.int("media_album_id") ?? 0
            let key = album != 0 ? "a\(chat):\(album)" : "m\(chat):\(message.int("id") ?? 0)"
            if album != 0 { albums.insert(key) }
            if posts[key] == nil { order.append(key) }
            posts[key, default: []].append(message)
        }
        var found: [[String: Any]] = []
        for key in order where found.count < limit {
            let parts = (posts[key] ?? []).sorted { ($0.int("id") ?? 0) < ($1.int("id") ?? 0) }
            guard let main = parts.first(where: { !McpFilter.text($0).isEmpty }) ?? parts.first, let chat = main.int("chat_id"), await reader.known(chat) != nil, var item = reader.json(main) else { continue }
            item["channel"] = reader.plain(chat)
            item["outgoing"] = nil
            if let number = item["id"] as? Int { item["link"] = link(reader, chat, number) }
            if albums.contains(key), parts.count > 1 { item["album"] = parts.count }
            found.append(item)
        }
        return found
    }

    private static func messages(_ result: TDObject) -> [TDObject] {
        result.objects("items").flatMap { $0.type == "newsfeedItemMessageAlbum" ? $0.objects("messages") : $0.object("message").map { [$0] } ?? [] }
    }

    private static func place(_ message: TDObject) -> NewsPosition {
        NewsPosition(date: Int(message.int("date") ?? 0), chat: message.int("chat_id") ?? 0, message: message.int("id") ?? 0)
    }

    private static func added(_ reader: McpReader, _ arguments: McpArguments) async throws -> Any {
        let limit = arguments.number("limit", 20), onlyUnread = arguments.flag("unread_only")
        func page(_ from: NewsPosition?, atReadMark: Bool = false, _ count: Int) async throws -> [TDObject] {
            let position: Any = from.map { ["@type": "newsfeedPosition", "date": $0.date, "chat_id": $0.chat, "message_id": $0.message] as [String: Any] } ?? NSNull()
            return try await reader.request("getNewsfeed", ["chat_folder_id": 0, "from_position": position, "from_read_position": atReadMark, "offset": 0, "limit": count]).objects("messages")
        }
        // The newest post at or below the mark is the last one the user has read.
        let mark = onlyUnread ? try await page(nil, atReadMark: true, 1).first.map(place) : nil
        var all: [TDObject] = [], seen = Set<String>(), from: NewsPosition?, found: [[String: Any]] = []
        for _ in 0..<5 {
            let batch = try await page(from, 100), fresh = batch.filter { seen.insert("\($0.int("chat_id") ?? 0):\($0.int("id") ?? 0)").inserted }
            guard let last = batch.map(place).min(), !fresh.isEmpty else { break }
            all += fresh.filter { message in mark.map { place(message) > $0 } ?? true }
            found = await json(reader, all, limit: limit + 1)
            if found.count > limit || mark.map({ last <= $0 }) == true { break }
            from = last
        }
        return ["feed": "added", "posts": Array(found.prefix(limit)), "has_more": found.count > limit, "note": McpReader.note]
    }

    /// Telegram gives each recommendation once, so they are taken through the tab's own feed: what a program reads stays there for the user.
    private static func forYou(_ reader: McpReader, _ arguments: McpArguments) async throws -> Any {
        let news = reader.service.account.news, limit = arguments.number("limit", 20)
        func settle() async throws {
            for _ in 0..<300 where news.forYou.isLoading || news.forYou.isRefreshing { try await Task.sleep(nanoseconds: 100_000_000) }
        }
        news.openForYou()
        try await settle()
        if news.forYou.posts.count < limit { news.loadForYou(); try await settle() }
        let posts = Array(news.forYou.posts.prefix(limit))
        if posts.isEmpty, news.forYou.hasError { throw McpError("Telegram didn't give the recommendations. Try again later.") }
        var raw: [String: TDObject] = [:]
        for (chat, ids) in Dictionary(grouping: posts.flatMap { $0.messages }, by: \.chatId) where !reader.access.isClosed(chat) {
            for message in try await reader.request("getMessages", ["chat_id": chat, "message_ids": ids.map(\.id)]).objects("messages") { raw["\(chat):\(message.int("id") ?? 0)"] = message }
        }
        let list = await json(reader, posts.flatMap { post in post.messages.compactMap { raw["\(post.chatId):\($0.id)"] } }, limit: limit)
        return ["feed": "for_you", "posts": list, "note": McpReader.note]
    }

    private static func search(_ reader: McpReader, _ arguments: McpArguments) async throws -> Any {
        guard let query = arguments.text("query") else { throw McpError("query is required.") }
        let limit = arguments.number("limit", 20), found = try await reader.request("searchRecommendedNewsfeed", ["query": query, "limit": limit])
        return ["posts": await json(reader, messages(found), limit: limit), "note": McpReader.note]
    }

    // MARK: What For You recommends by

    static func feedback(_ change: McpChange) async throws -> Any {
        try available(change.reader)
        let post = try await change.target(), like = change.arguments.flag("like")
        guard change.reader.kind(post.chat) == "channel" else { throw McpError("chat must be the post's channel, from news_feed.") }
        let approved = try await change.confirm(like ? alkuL("Показывать больше таких постов?", "Show More Posts Like This?") : alkuL("Показывать меньше таких постов?", "Show Fewer Posts Like This?"),
                                                like ? alkuL("Больше", "Show More") : alkuL("Меньше", "Show Fewer"), chats: [post.chat], [change.place(post.chat), change.about(post.message)],
                                                note: alkuL("Telegram учтёт это в ленте «Для вас».", "Telegram uses this for the For You feed."))
        try await approved.send("setNewsfeedMessageInterest", ["chat_id": post.chat, "message_id": post.id, "is_interesting": like])
        return ["like": like, "message_id": post.number, "chat": change.reader.json(post.chat)]
    }

    static func interests(_ change: McpChange) async throws -> Any {
        try available(change.reader)
        let result = try await change.read("getNewsfeedInterestCategories"), chosen = result.ints("selected_category_ids").map { Int($0) }
        let topics = result.objects("categories").map { (id: Int($0.int("id") ?? 0), title: $0.string("title") ?? "", emoji: $0.string("emoji") ?? "") }
        func json(_ chosen: [Int]) -> [String: Any] {
            ["topics": topics.map { ["id": $0.id, "title": $0.title, "emoji": $0.emoji, "chosen": chosen.contains($0.id)] as [String: Any] }]
        }
        guard change.arguments.has("set") else { return json(chosen) }
        var wanted: [Int] = []
        for name in change.arguments.texts("set") {
            guard let topic = topics.first(where: { String($0.id) == name }) ?? topics.first(where: { $0.title.lowercased() == name.lowercased() }) else { throw McpError("There is no topic “\(name)”: news_interests without set lists them.") }
            if !wanted.contains(topic.id) { wanted.append(topic.id) }
        }
        guard Set(wanted) != Set(chosen) else { return json(chosen) }
        func names(_ ids: [Int]) -> String { ids.isEmpty ? alkuL("нет", "none") : ids.map { id in topics.first { $0.id == id }.map { McpText.line($0.title) } ?? String(id) }.joined(separator: ", ") }
        let approved = try await change.confirm(alkuL("Изменить темы новостей?", "Change the News Topics?"), alkuL("Изменить", "Change"), chats: [],
                                                [McpChange.fact("Сейчас", "Now", names(chosen)), McpChange.fact("Станет", "New", names(wanted))])
        try await approved.send("setNewsfeedInterestCategories", ["category_ids": wanted])
        change.service.account.news.loadInterests()
        return json(wanted)
    }
}

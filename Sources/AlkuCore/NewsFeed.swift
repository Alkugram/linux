import Foundation
import TDClient

/// A place in the feed of the user's channels (`newsfeedPosition`): a post's time, then its channel and id.
public struct NewsPosition: Comparable, Hashable, Codable {
    public var date: Int, chat: Int64, message: Int64
    public init(date: Int, chat: Int64, message: Int64) { self.date = date; self.chat = chat; self.message = message }
    init?(_ object: TDObject?) {
        guard let object, let chat = object.int("chat_id"), let message = object.int("message_id") else { return nil }
        self.init(date: Int(object.int("date") ?? 0), chat: chat, message: message)
    }
    var td: [String: Any] { ["@type": "newsfeedPosition", "date": date, "chat_id": chat, "message_id": message] }
    public static func < (a: NewsPosition, b: NewsPosition) -> Bool { (a.date, a.chat, a.message) < (b.date, b.chat, b.message) }
}

/// A post of a feed: one message, or the messages of an album.
public struct NewsPost: Equatable {
    /// Oldest first.
    public private(set) var messages: [HistoryMessage]
    /// For You: which list of recommendations it came with, and each message's place there.
    public var recommendation: Int64?
    public var ranks: [Int64: Int] = [:]

    public init(_ messages: [HistoryMessage], recommendation: Int64? = nil, ranks: [Int64: Int] = [:]) {
        self.messages = messages.sorted { $0.id < $1.id }
        self.recommendation = recommendation
        self.ranks = ranks
    }

    public var chatId: Int64 { messages[0].chatId }
    /// The message a post is known by: its first with a text, as a chat shows an album's caption.
    public var message: HistoryMessage { messages.first { !$0.caption.isEmpty } ?? messages[0] }
    public var albumId: Int64? { messages.count > 1 ? messages[0].albumId : messages[0].albumId }
    public var identity: String {
        albumId.map { "album_\(chatId)_\($0)" } ?? "post_\(chatId)_\(messages[0].id)"
    }
    public var position: NewsPosition {
        let newest = messages.max { ($0.date, $0.id) < ($1.date, $1.id) }!
        return NewsPosition(date: newest.date, chat: chatId, message: newest.id)
    }

    func joins(_ other: NewsPost) -> Bool {
        guard chatId == other.chatId else { return false }
        if let albumId, albumId == other.albumId { return true }
        return !Set(messages.map(\.id)).isDisjoint(with: other.messages.map(\.id))
    }
    mutating func add(_ other: NewsPost) {
        let known = Set(messages.map(\.id))
        messages = (messages + other.messages.filter { !known.contains($0.id) }).sorted { $0.id < $1.id }
        if recommendation == nil { recommendation = other.recommendation }
        ranks.merge(other.ranks) { own, _ in own }
    }
    public mutating func replace(_ message: HistoryMessage) {
        guard let index = messages.firstIndex(where: { $0.id == message.id }) else { return }
        messages[index] = message
    }
    /// Without these messages; nil when none is left.
    func without(_ ids: Set<Int64>) -> NewsPost? {
        let left = messages.filter { !ids.contains($0.id) }
        return left.isEmpty ? nil : NewsPost(left, recommendation: recommendation, ranks: ranks)
    }

    /// Joins the messages of one album and drops repeated ones, in the order of each post's first message.
    static func grouped(_ posts: [NewsPost]) -> [NewsPost] {
        var result: [NewsPost] = []
        for post in posts {
            if let index = result.firstIndex(where: { $0.joins(post) }) { result[index].add(post) } else { result.append(post) }
        }
        return result
    }
}

public enum NewsItem: Equatable {
    case post(NewsPost)
    /// The block where the user chooses topics (`newsfeedItemInterestCategories`).
    case interests
    public var post: NewsPost? { if case let .post(post) = self { return post }; return nil }
}

public struct NewsInterest: Equatable {
    public var id: Int, title: String, emoji: String, customEmojiId: Int64?
}

/// Telegram's News: the feed of the channels the user joined (Added, `getNewsfeed`) and the recommended posts (For You,
/// `getRecommendedNewsfeed`), as the Mac's AddedFeedContext and ForYouFeedContext keep them. Reading is reported only by
/// `readNewsfeed`, and only when `TDClient` lets it out (Spy Mode, shots, demo mode).
/// On the main thread.
public final class NewsFeed {
    public struct Added: Equatable {
        /// Newest first.
        public var posts: [NewsPost] = []
        public var readMark: NewsPosition?
        public var newestKnown: NewsPosition?
        public var isLoaded = false, isLoading = false, hasError = false
        public var hasNewer = false, hasOlder = false
        /// Grows when the window is replaced: the list then scrolls to `opensAtUnread` or its top.
        public var generation = 0
        public var opensAtUnread = false

        /// The oldest post that is newer than the read mark.
        public var firstUnread: NewsPost? { readMark.flatMap { mark in posts.last { $0.position > mark } } }
        public func isUnread(_ post: NewsPost) -> Bool { readMark.map { post.position > $0 } ?? false }
    }
    public struct ForYou: Equatable {
        public var items: [NewsItem] = []
        public var isLoading = false, isRefreshing = false, hasError = false, isExhausted = false, isLoaded = false
        public var posts: [NewsPost] { items.compactMap(\.post) }
    }

    let client: TDClient, store: Store
    /// Which posts For You showed, so it opens with them again: TDLib never gives a recommendation twice.
    let keptURL: URL?
    public private(set) var added = Added()
    public private(set) var forYou = ForYou()
    public private(set) var interests: [NewsInterest] = []
    public private(set) var selectedInterests: [Int] = []
    public private(set) var interestsLoaded = false, interestsFailed = false
    /// After the feeds or the interests changed.
    public var onChange: (() -> Void)?
    /// TDLib's feed is of one chat folder or of all channels (0).
    public private(set) var folder: Int64 = 0

    static let pageLimit = 40, firstLimit = 100, keptCount = 300
    /// The read mark goes out once, this long after the last one was asked for.
    var readDelay = 0.5
    var later: (Double, @escaping () -> Void) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }
    private var loadingNewer = false, loadingOlder = false, probing = false
    private var pendingRead: NewsPosition?, readScheduled = false
    private var isKeptLoaded = false

    public init(client: TDClient, store: Store, keptURL: URL? = nil) {
        self.client = client
        self.store = store
        self.keptURL = keptURL
    }

    /// Whether this account has News at all, as TDLib's options say; `needsPremium` when only Premium users do.
    public var isOffered: Bool { store.options["is_newsfeed_available"] as? Bool ?? false }
    public var needsPremium: Bool { store.options["need_premium_for_newsfeed"] as? Bool ?? false }
    public var isAvailable: Bool {
        guard isOffered else { return false }
        guard needsPremium else { return true }
        return store.myId.flatMap { store.users[$0]?.isPremium } ?? (store.options["is_premium"] as? Bool ?? false)
    }

    private func changed() { onChange?() }
    private static func isError(_ result: TDObject) -> Bool { result.type == "error" }
    private static func posts(_ messages: [TDObject]) -> [NewsPost] {
        NewsPost.grouped(messages.map { NewsPost([HistoryMessage($0)]) }.filter { !$0.messages[0].isService })
    }

    // MARK: - Added

    private func request(from position: NewsPosition?, atReadMark: Bool = false, offset: Int, limit: Int, _ completion: @escaping ([TDObject]?) -> Void) {
        let generation = added.generation, folder = folder
        client.send(TDObject("getNewsfeed", [
            "chat_folder_id": folder, "from_position": position?.td ?? NSNull(), "from_read_position": atReadMark, "offset": offset, "limit": limit,
        ])) { [weak self] result in
            guard let self, self.folder == folder, self.added.generation == generation else { return }
            completion(Self.isError(result) ? nil : result.objects("messages"))
        }
    }

    /// The channels of another folder, or all (0).
    public func setFolder(_ id: Int64) {
        guard folder != id else { return }
        folder = id
        reset()
    }

    private func reset() {
        let generation = added.generation + 1
        added = Added()
        added.generation = generation
        (loadingNewer, loadingOlder, probing) = (false, false, false)
        pendingRead = nil
    }

    /// The posts around the read mark; the newest one is asked for besides, to know whether there is more above.
    public func loadAdded() {
        guard isAvailable, !added.isLoading else { return }
        reset()
        added.isLoading = true
        request(from: nil, atReadMark: true, offset: -50, limit: Self.firstLimit) { [weak self] messages in
            guard let self else { return }
            self.added.isLoading = false
            self.added.isLoaded = true
            guard let messages else { self.added.hasError = true; return self.changed() }
            self.added.posts = Self.posts(messages).sorted { $0.position > $1.position }
            self.added.hasOlder = !self.added.posts.isEmpty
            self.added.opensAtUnread = true
            self.noteNewest(self.added.posts.first?.position)
            self.changed()
            self.probe()
        }
        changed()
    }

    private func noteNewest(_ position: NewsPosition?) {
        if let position { added.newestKnown = max(added.newestKnown ?? position, position) }
        added.hasNewer = added.newestKnown.map { newest in added.posts.first.map { $0.position < newest } ?? false } ?? false
    }

    private func probe() {
        guard !probing else { return }
        probing = true
        request(from: nil, offset: 0, limit: 1) { [weak self] messages in
            guard let self else { return }
            self.probing = false
            let before = self.added
            self.noteNewest(messages.flatMap { Self.posts($0).first?.position })
            if self.added != before { self.changed() }
        }
    }

    /// Adds a page to the window; false when it brought nothing new.
    private func merge(_ messages: [TDObject]) -> Bool {
        let count = added.posts.reduce(0) { $0 + $1.messages.count }
        added.posts = NewsPost.grouped(added.posts + Self.posts(messages)).sorted { $0.position > $1.position }
        return added.posts.reduce(0) { $0 + $1.messages.count } > count
    }

    public func loadNewer(force: Bool = false) {
        guard isAvailable, !loadingNewer, added.isLoaded, added.hasNewer || force, let top = added.posts.first?.position else { return }
        loadingNewer = true
        request(from: top, offset: -Self.pageLimit, limit: Self.pageLimit) { [weak self] messages in
            guard let self else { return }
            self.loadingNewer = false
            guard let messages else { return self.changed() }
            let grew = self.merge(messages)
            self.noteNewest(self.added.posts.first?.position)
            // The server gave no more: what it named as newest is not in the feed any longer.
            if !grew { self.added.hasNewer = false; self.added.newestKnown = self.added.posts.first?.position }
            self.changed()
        }
    }

    public func loadOlder() {
        guard isAvailable, !loadingOlder, added.isLoaded, added.hasOlder, let bottom = added.posts.last?.position else { return }
        loadingOlder = true
        request(from: bottom, offset: 0, limit: Self.pageLimit) { [weak self] messages in
            guard let self else { return }
            self.loadingOlder = false
            guard let messages else { return self.changed() }
            self.added.hasOlder = self.merge(messages)
            self.changed()
        }
    }
    public var isLoadingOlder: Bool { loadingOlder }

    /// The newest posts in place of the window ("New Posts" when they are not loaded).
    public func jumpToNewest() {
        guard isAvailable else { return }
        request(from: nil, offset: 0, limit: Self.pageLimit) { [weak self] messages in
            guard let self, let messages else { return }
            let mark = self.added.readMark
            self.reset()
            self.added.posts = Self.posts(messages).sorted { $0.position > $1.position }
            self.added.readMark = mark
            self.added.isLoaded = true
            self.added.hasOlder = !self.added.posts.isEmpty
            self.noteNewest(self.added.posts.first?.position)
            self.changed()
        }
    }

    /// The page was opened again, or AlkuGram came to the front.
    public func revalidate() {
        guard isAvailable, !added.isLoading else { return }
        if added.posts.isEmpty { return loadAdded() }
        probe()
        if !added.hasNewer { loadNewer(force: true) }
    }

    /// The user saw this post: the mark only moves forward.
    public func markRead(_ position: NewsPosition) {
        // Refused by TDClient too; asked here so that the mark on screen stays where the server's is.
        guard client.lets(readRequest(position)) else { return }
        guard added.readMark.map({ position > $0 }) ?? true else { return }
        added.readMark = position
        pendingRead = max(pendingRead ?? position, position)
        changed()
        guard !readScheduled else { return }
        readScheduled = true
        later(readDelay) { [weak self] in
            guard let self else { return }
            self.readScheduled = false
            guard let position = self.pendingRead else { return }
            self.pendingRead = nil
            self.client.send(self.readRequest(position))
        }
    }
    private func readRequest(_ position: NewsPosition) -> TDObject {
        TDObject("readNewsfeed", ["chat_folder_id": folder, "position": position.td])
    }

    public func markAllRead() {
        if let newest = added.newestKnown ?? added.posts.first?.position { markRead(newest) }
    }

    // MARK: - For You

    /// The posts For You showed last time, then new ones if there were none.
    public func openForYou() {
        guard isAvailable else { return }
        guard !isKeptLoaded else { if forYou.items.isEmpty { loadForYou() }; return }
        isKeptLoaded = true
        guard let keptURL, let data = try? Data(contentsOf: keptURL), let kept = try? JSONDecoder().decode([Kept].self, from: data), !kept.isEmpty else { return loadForYou() }
        let ids = Dictionary(grouping: kept.flatMap { item in item.messages.map { (item.chat, $0) } }, by: \.0)
        var found: [String: HistoryMessage] = [:], waiting = ids.count
        forYou.isLoading = true
        for (chat, list) in ids {
            client.send(TDObject("getMessages", ["chat_id": chat, "message_ids": list.map(\.1)])) { [weak self] result in
                guard let self else { return }
                for message in result.objects("messages") { found["\(chat):\(message.int("id") ?? 0)"] = HistoryMessage(message) }
                waiting -= 1
                guard waiting == 0 else { return }
                self.forYou.isLoading = false
                self.forYou.items = kept.compactMap { item in
                    if item.messages.isEmpty { return .interests }
                    let messages = item.messages.compactMap { found["\(item.chat):\($0)"] }
                    guard !messages.isEmpty else { return nil }
                    return .post(NewsPost(messages, recommendation: item.recommendation, ranks: Dictionary(zip(item.messages, item.ranks)) { a, _ in a }))
                }
                self.forYou.isLoaded = !self.forYou.posts.isEmpty
                self.changed()
                if self.forYou.posts.isEmpty { self.loadForYou() }
            }
        }
        changed()
    }

    /// What is written of a shown recommendation: TDLib's database has the messages.
    struct Kept: Codable { var chat: Int64, messages: [Int64], ranks: [Int], recommendation: Int64? }
    private func keep() {
        guard let keptURL else { return }
        let kept = forYou.items.prefix(Self.keptCount).map { item -> Kept in
            guard let post = item.post else { return Kept(chat: 0, messages: [], ranks: [], recommendation: nil) }
            let ids = post.messages.map(\.id)
            return Kept(chat: post.chatId, messages: ids, ranks: ids.map { post.ranks[$0] ?? 0 }, recommendation: post.recommendation)
        }
        if let data = try? JSONEncoder().encode(kept) { try? SafeFile.write(data, to: keptURL) }
    }

    /// Takes the posts of chats that were hidden out of both feeds, and their ids out of the file.
    func drop(_ concealed: (Int64) -> Bool) {
        let posts = added.posts.filter { !concealed($0.chatId) }, items = forYou.items.filter { $0.post.map { concealed($0.chatId) } != true }
        if posts.count != added.posts.count || items.count != forYou.items.count {
            added.posts = posts
            forYou.items = items
            changed()
        }
        // The file may not have been read yet in this run.
        guard let keptURL, let data = try? Data(contentsOf: keptURL), let kept = try? JSONDecoder().decode([Kept].self, from: data) else { return }
        let left = kept.filter { !concealed($0.chat) }
        if left.count != kept.count, let data = try? JSONEncoder().encode(left) { try? SafeFile.write(data, to: keptURL) }
    }

    static func items(_ result: TDObject) -> [NewsItem] {
        let id = result.int("recommendation_id")
        var items: [NewsItem] = []
        for item in result.objects("items") {
            var messages: [HistoryMessage] = [], rank = 0
            switch item.type {
            case "newsfeedItemMessage":
                messages = item.object("message").map { [HistoryMessage($0)] } ?? []
                rank = Int(item.int("recommendation_rank") ?? 0)
            case "newsfeedItemMessageAlbum":
                messages = item.objects("messages").map(HistoryMessage.init)
                rank = Int(item.int("first_recommendation_rank") ?? 0)
            case "newsfeedItemInterestCategories":
                if !items.contains(.interests) { items.append(.interests) }
                continue
            default: continue
            }
            messages.removeAll(where: \.isService)
            guard !messages.isEmpty else { continue }
            let ranks = Dictionary(messages.enumerated().map { ($1.id, rank + $0) }) { a, _ in a }
            append(NewsPost(messages, recommendation: id, ranks: ranks), to: &items)
        }
        return items
    }
    /// An album's part joins the album, a known post is skipped.
    @discardableResult
    private static func append(_ post: NewsPost, to items: inout [NewsItem]) -> Bool {
        if let index = items.firstIndex(where: { $0.post?.joins(post) == true }), var known = items[index].post {
            known.add(post)
            items[index] = .post(known)
            return false
        }
        items.append(.post(post))
        return true
    }

    /// More recommendations at the end (or the first ones). TDLib has no cursor: each call brings others.
    public func loadForYou() {
        guard isAvailable, !forYou.isLoading, !forYou.isRefreshing, !forYou.isExhausted else { return }
        forYou.isLoading = true
        forYou.hasError = false
        client.send(TDObject("getRecommendedNewsfeed", ["limit": forYou.posts.isEmpty ? Self.firstLimit : Self.pageLimit, "refresh": false])) { [weak self] result in
            guard let self else { return }
            self.forYou.isLoading = false
            self.forYou.isLoaded = true
            guard !Self.isError(result) else { self.forYou.hasError = true; return self.changed() }
            let batch = Self.items(result)
            // Only the newest block of topics stays.
            if batch.contains(.interests) { self.forYou.items.removeAll { $0 == .interests } }
            var grew = false
            for item in batch {
                if let post = item.post { if Self.append(post, to: &self.forYou.items) { grew = true } } else { self.forYou.items.append(item) }
            }
            self.forYou.isExhausted = !grew
            self.keep()
            self.changed()
        }
        changed()
    }

    /// New recommendations on top, for a user who asked for them (or came back after a while). `done` gets the new posts.
    public func refreshForYou(_ done: (([NewsPost]) -> Void)? = nil) {
        guard isAvailable, !forYou.isLoading, !forYou.isRefreshing else { done?([]); return }
        forYou.isRefreshing = true
        forYou.hasError = false
        client.send(TDObject("getRecommendedNewsfeed", ["limit": Self.firstLimit, "refresh": true])) { [weak self] result in
            guard let self else { return }
            self.forYou.isRefreshing = false
            self.forYou.isLoaded = true
            guard !Self.isError(result) else {
                self.forYou.hasError = self.forYou.items.isEmpty
                self.changed()
                done?([])
                return
            }
            self.forYou.isExhausted = false
            var fresh: [NewsItem] = []
            for item in Self.items(result) {
                guard let post = item.post else { fresh.append(item); continue }
                if let index = self.forYou.items.firstIndex(where: { $0.post?.joins(post) == true }), var known = self.forYou.items[index].post {
                    known.recommendation = post.recommendation
                    known.ranks.merge(post.ranks) { _, new in new }
                    known.add(post)
                    self.forYou.items[index] = .post(known)
                } else { fresh.append(item) }
            }
            // The block of topics never moves in a refresh, nor stands between the new posts.
            if fresh.contains(.interests) {
                let first = fresh.first == .interests
                fresh.removeAll { $0 == .interests }
                if !self.forYou.items.contains(.interests) { fresh.insert(.interests, at: first ? 0 : fresh.count) }
            }
            self.forYou.items = fresh + self.forYou.items
            self.keep()
            self.changed()
            done?(fresh.compactMap(\.post))
        }
        changed()
    }

    /// Recommendations about something; nil when it failed.
    public func search(_ query: String, limit: Int = 100, _ done: @escaping ([NewsPost]?) -> Void) {
        guard isAvailable, !query.isEmpty else { return done([]) }
        client.send(TDObject("searchRecommendedNewsfeed", ["query": query, "limit": limit])) { result in
            done(Self.isError(result) ? nil : Self.items(result).compactMap(\.post))
        }
    }

    // MARK: - Topics, votes and events

    public func loadInterests() {
        guard isAvailable else { return }
        interestsFailed = false
        client.send(TDObject("getNewsfeedInterestCategories")) { [weak self] result in
            guard let self else { return }
            self.interestsFailed = Self.isError(result)
            if !self.interestsFailed {
                self.interests = result.objects("categories").map {
                    NewsInterest(id: Int($0.int("id") ?? 0), title: $0.string("title") ?? "", emoji: $0.string("emoji") ?? "",
                                 customEmojiId: $0.int("custom_emoji_id").flatMap { $0 == 0 ? nil : $0 })
                }
                self.selectedInterests = result.ints("selected_category_ids").map { Int($0) }
                self.interestsLoaded = true
            }
            self.changed()
        }
    }

    /// Chosen but not saved yet.
    public func showInterests(_ ids: [Int]) {
        savedInterests = savedInterests ?? selectedInterests
        selectedInterests = ids
        changed()
    }
    private var savedInterests: [Int]?

    public func setInterests(_ ids: [Int], _ done: ((Bool) -> Void)? = nil) {
        let before = savedInterests ?? selectedInterests
        savedInterests = nil
        selectedInterests = ids
        changed()
        client.send(TDObject("setNewsfeedInterestCategories", ["category_ids": ids])) { [weak self] result in
            guard let self else { return }
            if Self.isError(result), self.selectedInterests == ids { self.selectedInterests = before; self.changed() }
            done?(!Self.isError(result))
        }
    }

    private var votes: [(NewsPost, Bool)] = [], voting = false
    /// Whether posts like this one are wanted; one vote is sent at a time, so the last one counts.
    public func vote(_ post: NewsPost, interesting: Bool) {
        votes.append((post, interesting))
        nextVote()
    }
    private func nextVote() {
        guard !voting, !votes.isEmpty else { return }
        voting = true
        let (post, interesting) = votes.removeFirst()
        client.send(TDObject("setNewsfeedMessageInterest", ["chat_id": post.chatId, "message_id": post.messages[0].id, "is_interesting": interesting])) { [weak self] _ in
            self?.voting = false
            self?.nextVote()
        }
    }

    public enum Event: String {
        case share = "newsfeedActionShareMessage", copyLink = "newsfeedActionCopyMessageLink", hideChat = "newsfeedActionHideChat"
        case openChat = "newsfeedActionOpenChat", openMessage = "newsfeedActionOpenMessage"
    }
    /// What the server cannot see itself and recommends by. Refused like a read receipt in Spy Mode, shots and demo mode.
    public func report(_ event: Event, _ post: NewsPost) {
        let id = post.messages[0].id
        client.send(TDObject("sendNewsfeedEvent", [
            "chat_id": post.chatId, "message_id": event == .hideChat || event == .openChat ? 0 : id, "action": ["@type": event.rawValue],
            "duration_ms": 0, "source": ["@type": "messageSourceNewsfeed"],
            "recommendation": post.recommendation.map { ["@type": "newsfeedRecommendation", "recommendation_id": String($0), "rank": post.ranks[id] ?? 0] as [String: Any] } ?? NSNull(),
        ]))
    }

    private var viewed: Set<String> = []
    /// Counts views of posts on screen; it does not mark their channels read.
    public func view(_ posts: [NewsPost]) {
        var ids: [Int64: [Int64]] = [:]
        for message in posts.flatMap(\.messages) where !viewed.contains("\(message.chatId):\(message.id)") { ids[message.chatId, default: []].append(message.id) }
        for (chat, list) in ids.sorted(by: { $0.key < $1.key }) {
            let request = TDObject("viewMessages", ["chat_id": chat, "message_ids": list, "force_read": false, "source": ["@type": "messageSourceNewsfeed"]])
            guard client.lets(request) else { continue }
            for id in list { viewed.insert("\(chat):\(id)") }
            client.send(request)
        }
    }

    /// A channel of For You joined for the feed only: it stays out of the chat lists (`toggleChatIsHiddenFromChatLists`).
    public func setOnlyInNews(_ chat: Int64, _ only: Bool, _ done: ((TDObject) -> Void)? = nil) {
        client.send(TDObject("toggleChatIsHiddenFromChatLists", ["chat_id": chat, "is_hidden_from_chat_lists": only])) { done?($0) }
    }

    // MARK: - Updates

    public func post(_ identity: String) -> NewsPost? {
        added.posts.first { $0.identity == identity } ?? forYou.posts.first { $0.identity == identity }
    }

    func apply(_ update: TDObject) {
        switch update.type {
        case "updateNewsfeedReadPosition":
            guard update.int("chat_folder_id") ?? 0 == folder, let mark = NewsPosition(update.object("read_position")),
                  added.readMark.map({ mark > $0 }) ?? true else { return }
            added.readMark = mark
            changed()
        case "updateMessageContent", "updateMessageInteractionInfo", "updateMessageEdited":
            guard let chat = update.int("chat_id"), let id = update.int("message_id"), holds(chat, id) else { return }
            client.send(TDObject("getMessage", ["chat_id": chat, "message_id": id])) { [weak self] result in
                guard result.type == "message" else { return }
                self?.replace(HistoryMessage(result))
            }
        case "updateDeleteMessages":
            guard update.bool("is_permanent"), let chat = update.int("chat_id") else { return }
            remove(chat, Set(update.ints("message_ids")))
        default: break
        }
    }

    /// Posts the user does not want, out of For You for good.
    public func drop(_ identities: Set<String>) {
        guard !identities.isEmpty else { return }
        forYou.items.removeAll { $0.post.map { identities.contains($0.identity) } ?? false }
        keep()
        changed()
    }

    private func holds(_ chat: Int64, _ id: Int64) -> Bool {
        (added.posts + forYou.posts).contains { $0.chatId == chat && $0.messages.contains { $0.id == id } }
    }
    private func replace(_ message: HistoryMessage) {
        func new(_ post: NewsPost) -> NewsPost { var post = post; if post.chatId == message.chatId { post.replace(message) }; return post }
        added.posts = added.posts.map(new)
        forYou.items = forYou.items.map { $0.post.map { .post(new($0)) } ?? $0 }
        changed()
    }
    private func remove(_ chat: Int64, _ ids: Set<Int64>) {
        let before = (added, forYou)
        added.posts = added.posts.compactMap { $0.chatId == chat ? $0.without(ids) : $0 }
        forYou.items = forYou.items.compactMap { item in item.post.map { $0.chatId == chat ? $0.without(ids).map(NewsItem.post) : item } ?? item }
        if before.0 != added || before.1 != forYou { changed() }
    }
}

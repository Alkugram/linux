import AlkuCore
import Foundation
import LoomCore
import LoomUICore
import TDClient

/// The tabs over the list search (SearchTags.SelectedSearchTag.list): Chats, Channels, Apps, Posts and the shared media.
public enum SearchTab: String, CaseIterable {
    case chats, downloads, channels, apps, posts, photos, videos, links, music, voice, gifs, files
    /// A hashtag's tabs: the chat it was clicked in, all chats, and public channels' posts (free, unlike `posts`).
    case thisChat, myMessages, publicPosts

    /// The tab's title: the string's key and its English text.
    public var title: (key: String, text: String) {
        switch self {
        case .chats: return ("ChatList.ChatsTag", "Chats")
        case .downloads: return ("ChatList.DownloadsTag", "Downloads")
        case .channels: return ("ChatList.ChannelsTag", "Channels")
        case .apps: return ("ChatList.AppsTag", "Apps")
        case .posts: return ("Search.Filter.Posts", "Posts")
        case .photos: return ("Search.Filter.Photos", "Photos")
        case .videos: return ("Search.Filter.Videos", "Videos")
        case .links: return ("Search.Filter.Links", "Links")
        case .music: return ("Search.Filter.Music", "Music")
        case .voice: return ("Search.Filter.Voice", "Voice")
        case .gifs: return ("Search.Filter.GIFs", "GIFs")
        case .files: return ("Search.Filter.Files", "Files")
        case .thisChat: return ("Chat.Hashtag.ThisChat", "This Chat")
        case .myMessages: return ("Chat.Hashtag.MyMessages", "My Messages")
        case .publicPosts: return ("Chat.Hashtag.PublicPosts", "Public Posts")
        }
    }

    /// TDLib's SearchMessagesFilter; nil where the tab does not filter messages by media.
    var filter: String? {
        switch self {
        case .chats, .downloads, .channels, .apps, .posts, .thisChat, .myMessages, .publicPosts: return nil
        case .photos: return "searchMessagesFilterPhoto"
        case .videos: return "searchMessagesFilterVideo"
        case .links: return "searchMessagesFilterUrl"
        case .music: return "searchMessagesFilterAudio"
        case .voice: return "searchMessagesFilterVoiceAndVideoNote"
        case .gifs: return "searchMessagesFilterAnimation"
        case .files: return "searchMessagesFilterDocument"
        }
    }
}

/// Where the found messages come from (the "messages" header's menu, Search.Filter.From).
public enum SearchSource: String, CaseIterable {
    case all, `private`, groups, channels

    public var title: (key: String, text: String) {
        switch self {
        case .all: return ("Search.Filter.AllChats", "All Chats")
        case .private: return ("Search.Filter.PrivateChats", "Private Chats")
        case .groups: return ("Search.Filter.GroupChats", "Group Chats")
        case .channels: return ("Search.Filter.Channels", "Channels")
        }
    }

    var type: String? {
        switch self {
        case .all: return nil
        case .private: return "searchMessagesChatTypeFilterPrivate"
        case .groups: return "searchMessagesChatTypeFilterGroup"
        case .channels: return "searchMessagesChatTypeFilterChannel"
        }
    }
}

/// The chat list's search, as Telegram for macOS's SearchController fills `chatlist.search.loom` and the tabs of
/// `chatlist.search-tabs.loom`. With no text: people the user writes to most and recent searches, the user's channels
/// and recommended ones, mini apps, or the newest shared media, by tab. With text: known chats, then what TDLib finds
/// ("contacts and chats"), public chats ("global search") and messages, page by page. Everything asked of TDLib here is
/// a read, except the recent searches' own list (`recordsRecents`) and a post search the user has confirmed.
public final class ChatSearch {
    private let account: Account
    private let avatars: Avatars
    private let strings: Strings
    /// Told the rows (the document's `results` state) whenever they change.
    public var onRows: ((Value) -> Void)?
    /// Told when the search opens or closes, or its tab changes.
    public var onState: (() -> Void)?
    /// Asked about every typed text before it goes anywhere (HiddenChats): false means that it opens a hidden space, and then no
    /// request may name it. Texts too short to be a phrase are answered at once.
    public var gate: ((String, @escaping (Bool) -> Void) -> Void)?
    /// Off: only the store is searched.
    public var loadsFromServer = true
    /// Whether opened chats go into Telegram's recent searches and rows leave them; off in shots and checks.
    public var recordsRecents = false
    /// The rows' width in points; the message rows measure against it.
    public var width: Double = 350 { didSet { if width != oldValue { refresh() } } }
    public var now: () -> Date = Date.init

    public private(set) var query = ""
    /// The search is on: its field has the keyboard, or there is a query.
    public private(set) var isActive = false
    public private(set) var tab = SearchTab.chats
    public private(set) var source = SearchSource.all
    /// There is something for the Downloads tab, which has a view of its own (Downloads.swift).
    public var hasDownloads = false { didSet { if hasDownloads != oldValue { onState?() } } }

    /// The chat a hashtag was clicked in, while a hashtag is looked for.
    public private(set) var tagChat: Int64?
    /// The first public posts with a typed hashtag, over the chats' messages.
    private var posts: [TDObject] = []

    private var generation = 0
    private var pending = 0
    private var found: [Int64] = []
    private var global: [Int64] = []
    /// Paid places over the global results (SponsoredPlaces.swift).
    public var sponsored: ((String) async -> [SponsoredChat])?
    public private(set) var ads: [SponsoredChat] = []
    private var showsAllGlobal = false
    private var showsAllChannels = false
    private(set) var messages: [TDObject] = []
    private var nextOffset = ""
    private var loadingMessages = false
    // With no text.
    private(set) var top: [Int64] = []
    private(set) var recents: [Int64] = []
    private var recommended: [Int64] = []
    private var recentApps: [Int64] = []
    private var popularApps: [Int64] = []
    // The Posts tab.
    private var postLimits: TDObject?
    private var approvedPosts = ""

    public init(account: Account, avatars: Avatars, strings: Strings) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
    }

    // MARK: - State

    /// Opens the search with no text yet (its field got the keyboard).
    public func activate() {
        guard !isActive else { return }
        isActive = true
        onState?()
        reload()
    }

    /// Closes the search and forgets its text and tab.
    public func close() {
        generation += 1
        query = ""
        isActive = false
        tab = .chats
        source = .all
        tagChat = nil
        clear()
        onState?()
        onRows?(.list([]))
    }

    /// Starts a search for `text`.
    public func search(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != query else { return }
        let had = isTag
        query = trimmed
        if had != isTag {
            // The hashtag's own tabs come and go with it.
            if !isTag {
                tagChat = nil
                if [.thisChat, .myMessages, .publicPosts].contains(tab) { tab = .chats }
            }
            onState?()
        }
        if !isActive, !trimmed.isEmpty { isActive = true; onState?() }
        if isActive { reload() }
    }

    /// "#news" or "$TON" is being looked for.
    public var isTag: Bool { query.hasPrefix("#") || query.hasPrefix("$") }

    /// A hashtag clicked in a chat: its messages there first, then the other tabs.
    public func searchTag(_ tag: String, chat: Int64?) {
        query = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isTag else { return }
        isActive = true
        tagChat = chat
        source = .all
        tab = chat == nil ? .chats : .thisChat
        onState?()
        reload()
    }

    public func select(_ tab: SearchTab) {
        guard tab != self.tab else { return }
        self.tab = tab
        onState?()
        reload()
    }

    public func setSource(_ source: SearchSource) {
        guard source != self.source else { return }
        self.source = source
        reload()
    }

    public func tabRecords() -> Value {
        var tabs = SearchTab.allCases.filter { ![.thisChat, .myMessages, .publicPosts].contains($0) && ($0 != .downloads || hasDownloads || tab == .downloads) }
        if tagChat != nil { tabs = [.thisChat, .myMessages, .publicPosts] } else if isTag { tabs.insert(.publicPosts, at: 1) }
        return .list(tabs.map { tab in
            let chat = tab == .thisChat ? tagChat.flatMap { $0 == account.store.myId ? strings("Peer.SavedMessages") : account.store.chats[$0]?.title } : nil
            return .record(["id": .string(tab.rawValue), "title": .string(chat ?? strings(tab.title.key, fallback: tab.title.text))])
        })
    }

    /// "Show as messages": the room with what this tab of a hashtag found (`chatShowHashtagSearchMessages`).
    public func roomOfTag() -> Int64? {
        guard isTag, [.myMessages, .publicPosts].contains(tab), !messages.isEmpty else { return nil }
        return account.replies.room(tag: query, onlyMy: tab == .myMessages, found: messages, next: nextOffset)
    }

    /// The rows' own header buttons: "show more" of the public chats or joined channels.
    public func toggleMore(_ separator: String) {
        if separator == "sep.global" { showsAllGlobal.toggle() }
        if separator == "sep.publicPosts" { select(.publicPosts); return }
        if separator == "sep.joined" { showsAllChannels.toggle() }
        onRows?(rows())
    }

    private func clear() {
        pending = 0
        found = []
        global = []
        ads = []
        posts = []
        messages = []
        nextOffset = ""
        loadingMessages = false
        showsAllGlobal = false
        showsAllChannels = false
        approvedPosts = ""
        shortPages = 0
    }

    private func reload() {
        generation += 1
        clear()
        let current = generation
        guard !query.isEmpty else {
            gate?("", { _ in })
            if loadsFromServer, tab != .downloads { loadStart(current) } else { onRows?(rows()) }
            return
        }
        guard loadsFromServer, tab != .downloads else {
            onRows?(rows())
            // Only to open the space.
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in if let self, self.generation == current { self.pass { } } }
            return
        }
        if tab == .posts {
            onRows?(rows())
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
                guard let self, self.generation == current else { return }
                self.pass { [weak self] in self?.loadPostLimits(current) }
            }
            return
        }
        let searchesPeers = tab.filter == nil && !isTag
        // Contacts without a chat too: searchChats knows only chats (mac7-chats).
        let searchesContacts = searchesPeers && tab != .channels && tab != .apps
        pending = (searchesPeers ? 3 : 0) + (searchesContacts ? 1 : 0) + (tab == .apps ? 0 : 1)
        loadingMessages = tab != .apps
        onRows?(rows())
        // A short pause so typing does not send a request per key.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
            guard let self, self.generation == current else { return }
            self.pass { [weak self] in self?.ask(current, peers: searchesPeers, contacts: searchesContacts) }
        }
    }

    /// Goes on unless the text is the phrase of a hidden space or another one came.
    private func pass(_ body: @escaping () -> Void) {
        guard let gate else { body(); return }
        let current = generation
        gate(query) { [weak self] passes in if passes, self?.generation == current { body() } }
    }

    private func ask(_ current: Int, peers searchesPeers: Bool, contacts searchesContacts: Bool) {
        if searchesPeers {
            var fields: [String: Any] = ["query": self.query]
            if self.tab == .channels { fields["type_filter"] = ["@type": "searchChatTypeFilterChannel"] }
            if self.tab == .apps { fields["type_filter"] = ["@type": "searchChatTypeFilterBot"] }
            self.askChats("searchChats", fields.merging(["limit": 50]) { a, _ in a }, current) { $0.found += $1 }
            self.askChats("searchChatsOnServer", fields.merging(["limit": 50]) { a, _ in a }, current) { $0.found += $1 }
            if searchesContacts { self.askContacts(current) }
            // AlkuGram: a number also finds the person with that id.
            if searchesContacts { Task { @MainActor in
                guard let id = await self.account.person(byId: self.query), self.generation == current else { return }
                self.found.insert(id, at: 0)
                self.onRows?(self.rows())
            } }
            if self.tab == .chats, self.source == .all, let sponsored = self.sponsored { Task { @MainActor in
                let ads = await sponsored(self.query)
                guard self.generation == current, !ads.isEmpty else { return }
                self.ads = ads
                self.onRows?(self.rows())
            } }
            self.askChats("searchPublicChats", fields, current) { search, ids in
                search.global += ids
                search.describeGroups(ids)
            }
        }
        if self.tab != .apps { self.loadMessages(current) }
        if self.tab == .chats, let tag = self.wholeTag {
            self.ask("searchPublicMessagesByTag", ["tag": tag, "offset": "", "limit": 3], current) { search, result in search.posts = Array((result?.objects("messages") ?? []).prefix(3)) }
        }
    }

    private var scheduled = false

    /// Re-sends the rows on the next turn of the main loop (an avatar or a chat changed).
    public func refresh() {
        guard isActive else { return }
        if ResizePass.takes(self, { [weak self] in
            guard let self, self.isActive else { return }
            self.scheduled = false
            self.onRows?(self.rows())
        }) { return }
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in
            guard let self, self.scheduled else { return }
            self.scheduled = false
            if self.isActive { self.onRows?(self.rows()) }
        }
    }

    public func ad(_ chat: Int64) -> SponsoredChat? { ads.first { $0.chatId == chat } }
    /// One advertisement is gone, or (nil) all of them.
    public func removeAd(_ chat: Int64?) {
        ads.removeAll { chat == nil || $0.chatId == chat }
        onRows?(rows())
    }

    // MARK: - Requests

    private func askContacts(_ current: Int) {
        ask("searchContacts", ["query": query, "limit": 50], current) { search, result in
            let ids = ChatSearch.ids(result?["user_ids"])
            Task { @MainActor in
                // Makes the missing chats known to this client only.
                for id in ids.prefix(20) where search.generation == current { _ = await search.account.privateChat(id) }
                guard search.generation == current else { return }
                search.found += ids
                search.pending -= 1
                search.onRows?(search.rows())
            }
        }
    }

    private func askChats(_ method: String, _ fields: [String: Any], _ current: Int, _ add: @escaping (ChatSearch, [Int64]) -> Void) {
        ask(method, fields, current) { search, result in
            add(search, ChatSearch.ids(result?["chat_ids"]))
            search.pending -= 1
        }
    }

    private func ask(_ method: String, _ fields: [String: Any], _ current: Int, _ done: @escaping (ChatSearch, TDObject?) -> Void) {
        Task { @MainActor in
            let result = try? await self.account.client.request(TDObject(method, fields))
            guard self.generation == current else { return }
            done(self, result)
            self.onRows?(self.rows())
        }
    }

    /// The rows' ids that open something, top to bottom (the arrow keys go through them).
    public var openable: [String] {
        guard case let .list(rows) = rows() else { return [] }
        return rows.compactMap { row in
            guard ["peer", "message"].contains(ChatSearch.kind(row)), case let .record(fields) = row else { return nil }
            return fields["id"]?.asString
        }
    }

    /// The next page of messages (`searchMessages`, or a confirmed post search).
    private func loadMessages(_ current: Int) {
        loadingMessages = true
        if tab == .posts {
            ask("searchPublicPosts", ["query": approvedPosts, "offset": nextOffset, "limit": 40, "star_count": 0], current) { search, result in
                search.postLimits = result?.object("search_limits") ?? search.postLimits
                if result?.bool("are_limits_exceeded") == true { search.approvedPosts = "" }
                search.add(result)
            }
            return
        }
        if tab == .publicPosts || tab == .thisChat {
            let first = nextOffset.isEmpty
            var name = "searchPublicMessagesByTag", fields: [String: Any] = ["tag": wholeTag ?? "", "offset": nextOffset, "limit": 40]
            if tab == .thisChat {
                let chat = tagChat ?? 0
                if HistoryStore.isSecret(chat) {
                    (name, fields) = ("searchSecretMessages", ["chat_id": chat, "query": query, "offset": nextOffset, "limit": 40])
                } else {
                    (name, fields) = ("searchChatMessages", ["chat_id": chat, "query": query, "from_message_id": Int64(nextOffset) ?? 0, "offset": 0, "limit": 40])
                }
            } else if wholeTag == nil {
                // Several words are no hashtag: nothing to ask for.
                pending = 0
                add(nil)
                onRows?(rows())
                return
            }
            ask(name, fields, current) { search, result in
                if first { search.pending -= 1 }
                search.add(result)
            }
            return
        }
        var fields: [String: Any] = ["query": query, "offset": nextOffset, "limit": 40, "min_date": 0, "max_date": 0]
        if let filter = tab.filter { fields["filter"] = ["@type": filter] }
        if let type = tab == .channels ? SearchSource.channels.type : source.type { fields["chat_type_filter"] = ["@type": type] }
        let first = nextOffset.isEmpty
        ask("searchMessages", fields, current) { search, result in
            if first { search.pending -= 1 }
            search.add(result)
        }
    }

    private func add(_ result: TDObject?) {
        loadingMessages = false
        nextOffset = result?.string("next_offset") ?? result?.int("next_from_message_id").flatMap { $0 == 0 ? nil : String($0) } ?? ""
        var known = Set(messages.map(ChatSearch.key(message:)))
        messages += (result?.objects("messages") ?? []).filter { known.insert(ChatSearch.key(message: $0)).inserted }
        // Short pages do not fill the list, and a list that cannot scroll never asks for the next one.
        shortPages = messages.count < 12 ? shortPages + 1 : 0
        if messages.count < 12, shortPages < 6, !nextOffset.isEmpty { loadMessages(generation) }
    }
    private var shortPages = 0

    /// The query, when it is one hashtag or cashtag and nothing else.
    private var wholeTag: String? { isTag && query.count > 1 && !query.contains(where: \.isWhitespace) ? query : nil }

    /// The list is near its end: the next page, when there is one.
    public func loadMore() {
        guard loadsFromServer, isActive, tab != .downloads, !loadingMessages, !nextOffset.isEmpty else { return }
        loadMessages(generation)
    }

    private func loadStart(_ current: Int) {
        switch tab {
        case .chats:
            pending = 2
            askChats("getTopChats", ["category": ["@type": "topChatCategoryUsers"], "limit": 15], current) { $0.top = $1 }
            askChats("searchRecentlyFoundChats", ["query": "", "limit": 50], current) { $0.recents = $1 }
        case .channels:
            pending = 1
            askChats("getRecommendedChats", [:], current) { $0.recommended = $1; $0.describeGroups($1) }
        case .apps:
            pending = 2
            askChats("getTopChats", ["category": ["@type": "topChatCategoryWebAppBots"], "limit": 30], current) { $0.recentApps = $1 }
            ask("getGrossingWebAppBots", ["offset": "", "limit": 30], current) { search, result in
                search.popularApps = ChatSearch.ids(result?["user_ids"])
                search.pending -= 1
            }
        case .posts:
            loadPostLimits(current)
        default:
            pending = 1
            loadMessages(current)
        }
        onRows?(rows())
    }

    private func loadPostLimits(_ current: Int) {
        ask("getPublicPostSearchLimits", ["query": query], current) { $0.postLimits = $1 }
    }

    /// The Posts tab's button: searches public posts while free searches are left; one paid with stars is never sent.
    public func approvePosts() {
        guard tab == .posts, !query.isEmpty, loadsFromServer, let postLimits,
              postLimits.bool("is_current_query_free") || (postLimits.int("remaining_free_query_count") ?? 0) > 0 else { return }
        approvedPosts = query
        messages = []
        nextOffset = ""
        loadMessages(generation)
        onRows?(rows())
    }

    // MARK: - Recent searches

    /// Notes a chat opened from the results, as the Mac does for peers (not for messages).
    public func opened(_ chatId: Int64) {
        guard recordsRecents else { return }
        recents = [chatId] + recents.filter { $0 != chatId }
        account.client.send(TDObject("addRecentlyFoundChat", ["chat_id": chatId]))
    }

    public func removeRecent(_ chatId: Int64) {
        guard recordsRecents else { return }
        recents.removeAll { $0 == chatId }
        account.client.send(TDObject("removeRecentlyFoundChat", ["chat_id": chatId]))
        onRows?(rows())
    }

    /// After the user confirmed it (Search.Confirm.ClearHistory).
    public func clearRecents() {
        guard recordsRecents else { return }
        recents = []
        account.client.send(TDObject("clearRecentlyFoundChats"))
        onRows?(rows())
    }

    /// Takes a person out of the frequent contacts (Search.Popular.Delete).
    public func removeTop(_ chatId: Int64) {
        guard recordsRecents else { return }
        top.removeAll { $0 == chatId }
        account.client.send(TDObject("removeTopChat", ["category": ["@type": "topChatCategoryUsers"], "chat_id": chatId]))
        onRows?(rows())
    }

    // MARK: - Matching

    func localMatches() -> [Int64] { ChatSearch.matches(query, account: account, strings: strings) }

    /// Chats in the store whose title (or "Saved Messages") has a word starting with every word of the query, typed in
    /// either keyboard layout.
    static func matches(_ query: String, account: Account, strings: Strings) -> [Int64] {
        let store = account.store
        let queries = ([query] + otherLayouts(query)).map(words).filter { !$0.isEmpty }
        guard !queries.isEmpty else { return [] }
        var seen = Set<Int64>()
        let known = (store.list(.main) + store.list(.archive) + store.chats.keys.sorted()).filter { seen.insert($0).inserted }
        return known.filter { id in
            guard let chat = store.chats[id] else { return false }
            let title = id == store.myId ? strings("Peer.SavedMessages") : chat.title
            var titleWords = words(title)
            if let user = chat.userId.flatMap({ store.users[$0] }), let username = user.username { titleWords.append(username.lowercased()) }
            return queries.contains { words in words.allSatisfy { word in titleWords.contains { $0.hasPrefix(word) } } }
        }
    }

    private static let latin = Array("qwertyuiop[]asdfghjkl;'zxcvbnm,.`"), cyrillic = Array("йцукенгшщзхъфывапролджэячсмитьбюё")

    /// The same keys in the other layout: "ghbdtn" is "привет" (the Mac's String.transformKeyboard).
    static func otherLayouts(_ text: String) -> [String] {
        let lower = text.lowercased()
        return [(latin, cyrillic), (cyrillic, latin)].map { from, to in
            String(lower.map { character in from.firstIndex(of: character).map { to[$0] } ?? character })
        }.filter { $0 != lower }
    }

    /// A TDLib list of ids (JSON numbers arrive as Int, Int64, Double or NSNumber).
    static func ids(_ value: Any?) -> [Int64] {
        (value as? [Any] ?? []).compactMap { item in
            switch item {
            case let v as Int: return Int64(v)
            case let v as Int64: return v
            case let v as Double: return Int64(v)
            case let v as NSNumber: return v.int64Value
            case let v as String: return Int64(v)
            default: return nil
            }
        }
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    // MARK: - Rows

    static func key(message: TDObject) -> String { "m\(message.int("chat_id") ?? 0).\(message.int("id") ?? 0)" }

    /// The chat and message a result row stands for.
    public static func target(_ key: String) -> (chat: Int64, message: Int64?)? {
        if key.hasPrefix("m") {
            let parts = key.dropFirst().split(separator: ".").compactMap { Int64($0) }
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
        return ChatListLibrary.chatId(.string(key)).map { ($0, nil) }
    }

    private func isChannel(_ id: Int64) -> Bool { account.store.chats[id]?.raw.object("type")?.bool("is_channel") == true }
    private func isBot(_ id: Int64) -> Bool { account.store.chats[id]?.userId.flatMap { account.store.users[$0] }?.type == "userTypeBot" }

    public func rows() -> Value {
        guard isActive, tab != .downloads else { return .list([]) }
        if tab == .posts { return .list(postRows()) }
        if query.isEmpty, tab.filter == nil { return .list(startRows()) }
        var rows: [Value] = []
        var seen = Set<Int64>()
        func known(_ ids: [Int64]) -> [Int64] {
            ids.filter { id in
                account.store.chats[id] != nil && (tab != .channels || isChannel(id)) && (tab != .apps || isBot(id)) && seen.insert(id).inserted
            }
        }
        if tab.filter == nil, !isTag {
            let local = known(localMatches() + found)
            if !local.isEmpty {
                rows.append(separator("sep.local", strings("Search.Separator.ChatsAndContacts", fallback: "contacts and chats")))
                rows += peers(local)
            }
            // One that the list above has already is not shown again.
            let paid = ads.map(\.chatId).filter { account.store.chats[$0] != nil && !local.contains($0) && seen.insert($0).inserted }
            let publicIds = paid + known(global)
            if !publicIds.isEmpty {
                rows.append(separator("sep.global", strings("Search.Separator.GlobalPeers", fallback: "global search"), button: moreButton(publicIds.count, showsAllGlobal)))
                rows += peers(showsAllGlobal ? publicIds : Array(publicIds.prefix(5)), global: true)
            }
        }
        // What the chats have themselves is not shown twice.
        let own = Set(messages.map(ChatSearch.key(message:)))
        let preview = tab == .chats ? posts.filter { !own.contains(ChatSearch.key(message: $0)) } : []
        if !preview.isEmpty {
            rows.append(separator("sep.publicPosts", strings("Chat.Hashtag.PublicPosts", fallback: "Public Posts"), button: strings("Separator.ShowMore", fallback: "show more")))
            rows += preview.compactMap(message)
        }
        if !messages.isEmpty || source != .all {
            // The source menu belongs to a search of all chats' messages.
            let choosesSource = ![.channels, .thisChat, .myMessages, .publicPosts].contains(tab)
            let button = strings("Search.Filter.From", fallback: "From %@").replacingOccurrences(of: "%@", with: strings(source.title.key, fallback: source.title.text))
            let asChat = [.myMessages, .publicPosts].contains(tab) ? strings("Search.Separator.ShowAsMessages", fallback: "show as messages") : ""
            rows.append(separator("sep.messages", strings("Search.Separator.Messages", fallback: "messages"), button: choosesSource ? button : asChat, dropdown: choosesSource))
            rows += messages.compactMap(message)
        }
        if pending > 0 || (messages.isEmpty && loadingMessages) {
            rows.append(loadingRow())
        } else if messages.isEmpty, !rows.contains(where: { ["peer", "message"].contains(ChatSearch.kind($0)) }) {
            rows.append(emptyRow())
        }
        return .list(rows)
    }

    static func kind(_ row: Value) -> String {
        guard case let .record(fields) = row else { return "" }
        return fields["kind"]?.text ?? ""
    }

    private func loadingRow() -> Value { .record(["id": .string("loading"), "kind": .string("loading"), "height": .int(350), "token": .int(0)]) }

    private func emptyRow(_ title: String = "", _ status: String = "") -> Value {
        .record(["id": .string("empty"), "kind": .string("empty"), "title": .string(title), "status": .string(status), "emptyIcon": .string("icon.emptySearch"),
                 "height": .int(title.isEmpty ? 100 : 220), "token": .int(0)])
    }

    private func moreButton(_ count: Int, _ all: Bool) -> String {
        guard count > 5 else { return "" }
        return all ? strings("Separator.ShowLess", fallback: "show less") : strings("Separator.ShowMore", fallback: "show more")
    }

    /// The rows before anything is typed.
    private func startRows() -> [Value] {
        let store = account.store
        var rows: [Value] = []
        switch tab {
        case .channels:
            let joined = (store.list(.main) + store.list(.archive)).filter { isChannel($0) }
            if joined.count > 5 {
                rows.append(separator("sep.joined", strings("Search.Separator.ChannelsJoined", fallback: "CHANNELS YOU JOINED"), button: moreButton(joined.count, showsAllChannels)))
            }
            rows += peers(showsAllChannels ? joined : Array(joined.prefix(5)), status: subscribers)
            let more = recommended.filter { store.chats[$0] != nil && !joined.contains($0) }
            if !more.isEmpty {
                rows.append(separator("sep.recommended", strings("Search.Separator.Recommended", fallback: "SIMILAR CHANNELS")))
                rows += peers(more, status: subscribers)
            }
            if rows.isEmpty, pending == 0 {
                rows.append(emptyRow(strings("ChatList.ChannelSearch.Empty.Title", fallback: "No channels yet..."),
                                     strings("ChatList.ChannelSearch.Empty.Info", fallback: "You are not currently subscribed to any channel.")))
            }
        case .apps:
            let used = recentApps.filter { store.chats[$0] != nil }
            if !used.isEmpty {
                rows.append(separator("sep.apps", strings("Search.Separator.Apps.YouUse", fallback: "APPS YOU USE")))
                rows += peers(used, status: appStatus)
            }
            let popular = popularApps.filter { store.users[$0] != nil && !used.contains($0) }
            if !popular.isEmpty {
                rows.append(separator("sep.popularApps", strings("Search.Separator.Apps.Popular", fallback: "Grossing Apps")))
                rows += popular.enumerated().map { app($1, divider: $0 + 1 < popular.count) }
                rows.append(.record(["id": .string("disclaimer"), "kind": .string("disclaimer"), "height": .int(50), "token": .int(0),
                                     "title": .string(ChatSearch.plain(strings("Bot.Grossing.Disclaimer", fallback: "Which apps are included here?")))]))
            }
            if rows.isEmpty, pending == 0 {
                rows.append(emptyRow(strings("ChatList.AppsSearch.Empty.Title", fallback: "No apps yet..."),
                                     strings("ChatList.AppsSearch.Empty.Info", fallback: "You are not currently using any app.")))
            }
        default:
            let people = top.filter { store.chats[$0] != nil && $0 != store.myId }
            if !people.isEmpty || !recents.isEmpty { rows.append(popular(people)) }
            let recent = recents.filter { store.chats[$0] != nil }
            if !recent.isEmpty {
                rows.append(separator("sep.recent", strings("Search.Separator.Recent", fallback: "Recent"), button: strings("Separator.Clear", fallback: "clear")))
                rows += peers(recent, status: status, control: "remove")
            }
            if rows.isEmpty, pending == 0 { rows.append(emptyRow()) }
        }
        if rows.isEmpty { rows.append(loadingRow()) }
        return rows
    }

    /// The strip of people the user writes to most, Saved Messages first.
    private func popular(_ people: [Int64]) -> Value {
        let store = account.store
        var tiles: [Value] = []
        if let me = store.myId {
            tiles.append(.record(["id": .string(ChatListLibrary.key(me)), "title": .string(strings("Search.Popular.SavedMessages", fallback: "Saved")),
                                  "avatar": .string("avatar:saved:45"), "online": .bool(false), "muted": .bool(false), "badge": .string("")]))
        }
        for id in people {
            guard let chat = store.chats[id] else { continue }
            let user = chat.userId.flatMap { store.users[$0] }
            tiles.append(.record([
                "id": .string(ChatListLibrary.key(id)), "title": .string(user.map { $0.firstName.isEmpty ? $0.name : $0.firstName } ?? chat.title),
                "avatar": .string(avatars.name(for: chat, size: 45)), "online": .bool(user?.statusType == "userStatusOnline"),
                "muted": .bool(chat.muted), "badge": .string(chat.unreadCount > 0 ? String(chat.unreadCount) : ""),
            ]))
        }
        return .record(["id": .string("popular"), "kind": .string("popular"), "height": .int(84), "token": .int(0), "tiles": .list(tiles)])
    }

    private func postRows() -> [Value] {
        if !approvedPosts.isEmpty, approvedPosts == query {
            if messages.isEmpty { return [loadingMessages ? loadingRow() : emptyRow()] }
            return [separator("sep.posts", strings("Search.Separator.Messages", fallback: "messages"))] + messages.compactMap(message)
        }
        var fields: [String: Value] = ["id": .string("approve"), "kind": .string("approve"), "height": .int(220), "token": .int(0), "query": .string(query)]
        let free = Int(postLimits?.int("remaining_free_query_count") ?? 0)
        if let postLimits, free <= 0, !postLimits.bool("is_current_query_free") {
            // The Mac offers a search for stars here. This client does not pay: the button stays off (an empty query).
            fields["query"] = .string("")
            fields["title"] = .string(strings("GlobalSearch.Empty.Title.LimitReached", fallback: "Limit Reached"))
            fields["status"] = .string(strings.plural("GlobalSearch.Empty.Info.LimitReached", Int(postLimits.int("daily_free_query_count") ?? 0)))
            fields["button"] = .string(strings("GlobalSearch.Empty.Title.SearchWithPrice", fallback: "Search for %@ %@")
                .replacingFirst("%@", with: "★").replacingFirst("%@", with: Strings.separated(Int(postLimits.int("star_count") ?? 0))))
        } else {
            let prefix = strings("GlobalSearch.Empty.Title.SearchPrefix", fallback: "Search")
            fields["title"] = .string(strings("GlobalSearch.Empty.Title.Premium", fallback: "Global Search"))
            fields["status"] = .string(strings("GlobalSearch.Empty.Info.Premium", fallback: "Type a keyword to search for posts from public channels."))
            fields["button"] = .string(postLimits == nil ? strings("GlobalSearch.Empty.Title.PremiumRequired", fallback: "Premium Required") : query.isEmpty ? prefix : prefix + " " + query)
            if postLimits != nil { fields["searchPrefix"] = .string(prefix) } else { fields["query"] = .string("") }
            fields["description"] = .string(postLimits == nil ? strings("GlobalSearch.Empty.Desc.PremiumRequired", fallback: "Global search is a Premium feature.")
                : strings.plural("GlobalSearch.Empty.Desc.Remaining", free))
        }
        return [.record(LoomRecord(fields))]
    }

    private static func plain(_ text: String) -> String {
        // A Markdown link's text alone.
        text.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
    }

    private func separator(_ id: String, _ title: String, button: String = "", dropdown: Bool = false) -> Value {
        .record(["id": .string(id), "kind": .string("separator"), "title": .string(title.uppercased()), "height": .int(20), "token": .int(0),
                 "button": .string(button), "dropdown": .bool(dropdown)])
    }

    /// The line under a recent search's title: presence, members or "bot".
    private func status(_ id: Int64) -> String {
        guard let chat = account.store.chats[id], id != account.store.myId else { return "" }
        if let user = chat.userId {
            if isBot(id) { return strings("Presence.bot", fallback: "bot") }
            return PeerStatus.presence(account.store.statuses[user], strings: strings, now: now()).0
        }
        if chat.type == "chatTypeSupergroup" || chat.type == "chatTypeBasicGroup" { return subscribers(id) }
        return ""
    }

    private func subscribers(_ id: Int64) -> String {
        let type = account.store.chats[id]?.raw.object("type")
        let count = type?.int("supergroup_id").flatMap { account.store.memberCounts["s\($0)"] } ?? type?.int("basic_group_id").flatMap { account.store.memberCounts["b\($0)"] }
        return PeerStatus.members(count ?? groups[id]?.members ?? 0, online: 0, channel: isChannel(id), strings: strings)
    }

    private func appStatus(_ id: Int64) -> String {
        let users = Int(account.store.chats[id]?.userId.flatMap { account.store.users[$0] }?.raw.object("type")?.int("active_user_count") ?? 0)
        return users > 0 ? strings.plural("Peer.Status.Users", users, separated: true) : strings("Presence.bot", fallback: "bot")
    }

    private func peers(_ ids: [Int64], global: Bool = false, status: ((Int64) -> String)? = nil, control: String = "") -> [Value] {
        ids.enumerated().map { peer($1, global: global, divider: $0 + 1 < ids.count, status: status?($1), control: control) }
    }

    /// A mini app the user may not have a chat with yet; its row opens the bot.
    private func app(_ id: Int64, divider: Bool) -> Value {
        let user = account.store.users[id]
        let users = Int(user?.raw.object("type")?.int("active_user_count") ?? 0)
        let status = users > 0 ? strings.plural("Peer.Status.Users", users, separated: true) : strings("Presence.bot", fallback: "bot")
        return .record(["id": .string(ChatListLibrary.key(id)), "token": .int(0), "kind": .string("peer"), "height": .int(50), "title": .string(user?.name ?? ""),
                        "avatar": .string(avatars.name(forUser: user, id: id, size: 36)), "status": .string(status), "divider": .bool(divider),
                        "label": .string("\(user?.name ?? ""), \(status)")])
    }

    private func peer(_ id: Int64, global: Bool, divider: Bool, status given: String? = nil, control: String = "") -> Value {
        let store = account.store
        guard let chat = store.chats[id] else { return .null }
        let isSelf = id == store.myId
        let title = isSelf ? strings("Peer.SavedMessages") : chat.title
        let user = chat.userId.flatMap { store.users[$0] }
        var status = given ?? ""
        if global {
            let username = user?.username ?? groups[id]?.username
            if let username, !username.isEmpty {
                status = "@" + username
                if let members = groups[id]?.members, members > 0 {
                    let key = isChannel(id) ? "Search.Global.Channel1" : "Search.Global.Group1"
                    status = strings.pluralTemplate(key, members).replacingOccurrences(of: "%@", with: status).replacingOccurrences(of: "%d", with: Strings.separated(members))
                }
            }
        }
        var fields: [String: Value] = [
            "id": .string(ChatListLibrary.key(id)), "token": .int(0), "kind": .string("peer"), "height": .int(50),
            "title": .string(ColorEmoji.drawn(title)), "avatar": .string(avatars.name(for: chat, size: 36)), "status": .string(status),
            "titleColor": .string(chat.type == "chatTypeSecret" ? "accent" : "text"), "divider": .bool(divider),
        ]
        if global { fields["titleSize"] = .int(14) }
        if global, ad(id) != nil { fields["ad"] = .string(strings("Search.Ad", fallback: "Ad")) }
        if user?.statusType == "userStatusOnline", given != nil { fields["statusColor"] = .string("accent") }
        if !global, chat.unreadCount > 0 {
            fields["badge"] = .string(String(chat.unreadCount))
            fields["muted"] = .bool(chat.muted)
        }
        if !control.isEmpty {
            fields["control"] = .string(control)
            fields["controlLabel"] = .string(strings("Search.RemoveFromRecent", fallback: "Remove From Recent"))
        }
        if let mark = verification(id, user) { fields["verification"] = .string(mark) }
        let unread = chat.unreadCount > 0 && !global ? ", \(chat.unreadCount)" : ""
        fields["label"] = .string([title, status].filter { !$0.isEmpty }.joined(separator: ", ") + unread)
        return .record(LoomRecord(fields))
    }

    private func verification(_ id: Int64, _ user: UserSummary?) -> String? {
        if id == account.store.myId { return nil }
        let group = account.store.chats[id]?.raw.object("type")?.int("supergroup_id").flatMap { account.store.supergroups[$0] }
        // The Mac's search shows no emoji statuses (ChatListSearchLoomResults.verification).
        let icon = PeerMarks(id, raw: user?.raw ?? group, status: "").icon
        return !icon.isEmpty ? icon : groups[id]?.verified == true ? "icon.peerVerified" : nil
    }

    static let titleFont = LoomShapedFont.systemFont(ofSize: 14, weight: .medium)
    static let dateFont = LoomShapedFont.systemFont(ofSize: 12)
    static let textFont = LoomShapedFont.systemFont(ofSize: 13)

    /// A found message as ChatListSearchLoomResults.messageRecord lays it out: the chat's row with this message.
    private func message(_ message: TDObject) -> Value? {
        let store = account.store
        guard let chatId = message.int("chat_id"), let chat = store.chats[chatId] else { return nil }
        let isSelf = chatId == store.myId
        let title = isSelf ? strings("Peer.SavedMessages") : chat.title
        let date = ChatListLibrary.formatDate(Int(message.int("date") ?? 0), now: now())
        let user = chat.userId.flatMap { store.users[$0] }
        var fields: [String: Value] = [
            "id": .string(ChatSearch.key(message: message)), "token": .int(0), "kind": .string("message"), "height": .int(70), "inset": .int(70),
            "title": .string(ColorEmoji.drawn(title)), "date": .string(date), "avatar": .string(avatars.name(for: chat, size: 50)), "divider": .bool(true), "previewRTL": .bool(false),
        ]
        var state = 0.0
        if message.bool("is_outgoing"), !isSelf, !isChannel(chatId) {
            fields["messageState"] = .string((message.int("id") ?? 0) <= chat.lastReadOutboxId ? "icon.chatListRead" : "icon.chatListSent")
            state = 19
        }
        let mark = verification(chatId, user)
        if let mark { fields["verification"] = .string(mark) }
        let dateWidth = Double(ChatPaneLibrary.width(date, ChatSearch.dateFont))
        fields["titleWidth"] = .double(max(20, width - 70 - 9 - 8 - dateWidth - state - (mark == nil ? 0 : 18)))
        let textWidth = max(20, width - 70 - 10)
        fields["previewWidth"] = .double(textWidth)
        let author = author(message, chat)
        if !author.isEmpty {
            fields["author"] = .list([.record(["text": .string(author)])])
            fields["authorWidth"] = .double(min(textWidth, Double(ChatPaneLibrary.width(author, ChatSearch.textFont)) + 1))
            fields["authorTop"] = .int(28)
        }
        fields["previewTop"] = .int(author.isEmpty ? 27 : 46)
        let words = MessagePreview.words([message], isPrivate: chat.userId != nil, reveal: HiddenMessages.preview), text = words.text
        fields["preview"] = .list(CustomEmoji.styledSpans(words))
        fields["label"] = .string([title, author, text, date].filter { !$0.isEmpty }.joined(separator: ", "))
        return .record(LoomRecord(fields))
    }

    /// The sender's line of a group's message.
    private func author(_ message: TDObject, _ chat: ChatSummary) -> String {
        guard chat.type == "chatTypeBasicGroup" || chat.type == "chatTypeSupergroup" && !isChannel(chat.id) else { return "" }
        if message.bool("is_outgoing") { return strings("ChatList.You") }
        let sender = message.object("sender_id")
        if let user = sender?.int("user_id").flatMap({ account.store.users[$0] }) { return user.name }
        return sender?.int("chat_id").flatMap { account.store.chats[$0]?.title } ?? ""
    }

    /// Public groups' and channels' usernames and member counts (getSupergroup, a read), for the global rows.
    private var groups: [Int64: (username: String?, members: Int, verified: Bool)] = [:]

    private func describeGroups(_ ids: [Int64]) {
        for id in ids where groups[id] == nil {
            guard let chat = account.store.chats[id], chat.type == "chatTypeSupergroup",
                  let group = chat.raw.object("type")?.int("supergroup_id") else { continue }
            groups[id] = (nil, 0, false)
            Task { @MainActor in
                guard let info = try? await self.account.client.request(TDObject("getSupergroup", ["supergroup_id": group])) else { return }
                let names = info.object("usernames")
                let active = (names?["active_usernames"] as? [Any])?.first as? String
                let verified = info.object("verification_status")?.bool("is_verified") ?? false
                self.groups[id] = (active ?? names?.string("editable_username"), Int(info.int("member_count") ?? 0), verified)
                self.refresh()
            }
        }
    }
}

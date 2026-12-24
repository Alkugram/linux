import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// Telegram for macOS's News section over TDLib's feeds (AlkuCore's NewsFeed): `news.home.loom` in the list's column and,
/// while the chat's column is there, `news.reader.loom` in it, as NewsHomeController and NewsReaderController pair them.
/// This is the state both share; each document's rows and scrolling are a NewsPane.
public final class NewsScreen {
    public let account: Account
    public var feed: NewsFeed { account.news }
    let strings: Strings, avatars: Avatars
    /// Of its own: only its pictures and texts are used, no chat is ever open in it.
    public let pictures: ChatHistoryLibrary
    public let local: NewsLocal
    public private(set) var home: NewsPane!, reader: NewsPane!

    // The host's part.
    public enum Action {
        case open(NewsPost), channel(NewsPost), viewer(NewsPost, Int), forward(NewsPost), copyLink(String), comments(NewsPost)
        case link(String), file(HistoryMessage), react(HistoryMessage, String), addToChats(Int64), addToNews(Int64), removeFromNews(Int64)
        case toast(String), settings
        /// The channel list asked for a post: the reader comes back over an open chat.
        case reader
    }
    public var perform: (Action) -> Void = { _ in }
    /// Whether the user looks at News now: only then is a post read.
    public var isWatching: () -> Bool = { false }
    /// AlkuGram's locked chats keep their posts out of the feeds.
    public var shows: (Int64) -> Bool = { _ in true }
    /// A shot of a real account asks the server for nothing: For You never gives the same posts twice.
    public var loads = true
    /// Asking for new recommendations tells Telegram that the user came back.
    var after: (Double, @escaping () -> Void) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }
    var clock: () -> Double = { LoomCACurrentMediaTime() }
    var time: () -> Date = Date.init

    public private(set) var tab: Int
    /// The posts found, while a search is open.
    public private(set) var search: Search?
    public struct Search { var query = "", posts: [NewsPost] = [], isLoading = false, hasFailed = false }

    /// Rows whose mode is not their list's, by the list (0 For You, 1 Added, 2 the search).
    var rowModes: [[String: Bool]] = [[:], [:], [:]]
    var opened: Set<String> = []
    var selected: String?
    struct Feedback {
        enum Phase { case leaving, asking, done }
        var post: NewsPost, phase = Phase.leaving, at: Double, doneAt = 0.0, fadeAt = 0.0
        var hidesChannel = false
    }
    var feedback: [String: Feedback] = [:]
    /// The other posts of a channel just hidden, going one by one.
    var leaving: [String: Double] = [:]
    var appeared: [String: Double] = [:], bursts: [String: NewsRowBuilder.Look.Burst] = [:], pulses: [String: NewsRowBuilder.Look.Pulse] = [:]
    /// Came with the last refresh.
    var fresh: [String: Double] = [:]
    /// For You's posts put above what the user was reading.
    var unseen: Set<String> = []
    var interestTaps: [Int: (at: Double, origin: CGPoint?)] = [:]
    var interestSparks: [Int: Value] = [:]
    private var interestSave = 0
    private var refreshedAt: Date?
    var refreshing: NewsPane.Refresh?
    private var translations: [String: TDObject?] = [:], translating = 0
    var viewedVersion = 0, viewedObservers: [Int: (Value) -> Void] = [:], stateObservers: [Int: (Value) -> Void] = [:], nextObserver = 0
    var settingsObservers: [Int: () -> Void] = [:]
    private var scheduled = false
    private var keys: [String: Int] = [:]

    public init(account: Account, palette: Palette, avatars: Avatars, strings: Strings, local: NewsLocal) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
        self.local = local
        pictures = ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: strings)
        tab = local.state.tab
        account.news.setFolder(local.state.folder)
        home = NewsPane(self, isReader: false)
        reader = NewsPane(self, isReader: true)
        pictures.onPublished = { [weak self] in self?.setNeedsUpdate() }
        account.news.onChange = { [weak self] in self?.feedChanged() }
        account.files.onChange { [weak self] _ in self?.setNeedsUpdate() }
    }

    public func setPalette(_ palette: Palette) {
        pictures.palette = palette
        home.forgetRows(); reader.forgetRows()
        setNeedsUpdate()
    }
    public func languageChanged() { home.forgetRows(); reader.forgetRows(); setNeedsUpdate() }

    /// Whether the chat's column shows the reader: the home is then a list of channels.
    public var showsReader = false {
        didSet {
            guard showsReader != oldValue else { return }
            emitState()
            update()
        }
    }

    /// The pictures of a post, as its tiles stand.
    public static func pictures(_ post: NewsPost) -> [HistoryMessage] { NewsRowBuilder.pictures(post) }

    // MARK: - What the lists hold

    func key(_ name: String) -> Int {
        if let key = keys[name] { return key }
        keys[name] = keys.count + 1
        return keys.count
    }

    private func isArchived(_ chat: Int64) -> Bool { account.store.order(chat, in: .archive) != 0 }
    var addedPosts: [NewsPost] {
        feed.added.posts.filter { shows($0.chatId) && !(local.state.excludesArchive && isArchived($0.chatId)) }
    }
    /// For You without the channels hidden here; those on their way out stay until they are gone.
    var forYouItems: [NewsItem] {
        feed.forYou.items.filter { item in
            guard let post = item.post else { return true }
            guard shows(post.chatId) else { return false }
            return !local.hides(post.chatId) || leaving[post.identity] != nil || feedback[post.identity] != nil
        }
    }
    var foundPosts: [NewsPost] { search?.posts.filter { !local.hides($0.chatId) && shows($0.chatId) } ?? [] }
    func posts(_ scope: Int) -> [NewsPost] { scope == 2 ? foundPosts : scope == 1 ? addedPosts : forYouItems.compactMap(\.post) }

    func isExpanded(_ post: NewsPost, scope: Int, reader: Bool) -> Bool {
        reader ? local.state.readerMode == 1 : rowModes[scope][post.identity] ?? (local.state.mode == 1)
    }

    // MARK: - Opening

    /// The News tab came on screen.
    public func appear() {
        guard loads else { return update() }
        if !feed.interestsLoaded, !feed.interestsFailed { feed.loadInterests() }
        opened(tab)
        update()
    }
    private func opened(_ tab: Int) {
        guard loads else { return }
        if tab == 1 { return feed.revalidate() }
        let now = time()
        guard !feed.forYou.posts.isEmpty else { refreshedAt = refreshedAt ?? now; return feed.openForYou() }
        // Back after ten minutes: new posts go on top of the ones being read.
        if let at = refreshedAt, now.timeIntervalSince(at) > 600 { refreshForYou(keepsPlace: true) }
        refreshedAt = refreshedAt ?? now
    }

    /// A click on a tab, or a swipe to its page; the tab already shown scrolls to its newest posts.
    public func select(_ index: Int) {
        guard (0...1).contains(index) else { return }
        guard index != tab else { shownPane.scrollToTop(index); return }
        tab = index
        local.state.tab = index
        unseen = index == 0 ? unseen : []
        opened(index)
        emitState()
        update()
        reader.showTab(animated: true)
        home.showTab(animated: false)
    }
    var shownPane: NewsPane { showsReader ? reader : home }

    public func setMode(_ mode: Int) {
        // The post being read stays where it is.
        let places = [home!, reader!].map { ($0, $0.place(tab)) }
        if showsReader { local.state.readerMode = mode } else { local.state.mode = mode; rowModes = [[:], [:], [:]] }
        emitState()
        update()
        for (pane, place) in places { if let place { pane.hold(place, tab) } }
        for observer in settingsObservers.values { observer() }
    }

    public func reload() {
        guard loads else { return }
        shownPane.scrollToTop(tab, animated: false)
        if tab == 1 { feed.loadAdded() } else { refreshForYou(keepsPlace: false) }
    }

    func refreshForYou(keepsPlace: Bool, _ done: (() -> Void)? = nil) {
        guard loads else { done?(); return }
        refreshedAt = time()
        guard !feed.forYou.posts.isEmpty else {
            feed.refreshForYou { [weak self] posts in if posts.isEmpty { self?.feed.loadForYou() }; done?() }
            return
        }
        feed.refreshForYou { [weak self] posts in
            guard let self else { return }
            let now = self.clock()
            let shown = posts.filter { !self.local.hides($0.chatId) }
            for post in shown { self.fresh[post.identity] = now }
            if keepsPlace, self.shownPane.offset(0) > 1 { self.unseen.formUnion(shown.map(\.identity)) }
            self.after(NewsMotion.freshDuration + 1) { [weak self] in
                guard let self else { return }
                self.fresh = self.fresh.filter { $0.value != now }
                self.setNeedsUpdate()
            }
            self.update()
            if !keepsPlace, !shown.isEmpty { self.shownPane.scrollToTop(0) }
            done?()
        }
    }

    /// "New Posts" over the list.
    func openNewPosts(_ tab: Int) {
        unseen = []
        if tab == 1, feed.added.hasNewer {
            feed.jumpToNewest()
            shownPane.scrollToTop(1, animated: false)
        } else { shownPane.scrollToTop(tab) }
        update()
    }

    private func feedChanged() {
        if search == nil, tab == 1 { home.noteGeneration(); reader.noteGeneration() }
        setNeedsUpdate()
        for observer in settingsObservers.values { observer() }
    }

    // MARK: - Search

    func setSearch(_ open: Bool) {
        guard open != (search != nil) else { return }
        search = open ? Search() : nil
        rowModes[2] = [:]
        if !open { updateReaderFeed() }
        update()
    }
    /// The reader has a field of its own; the home document asks through newsSearch.results.
    func find(_ query: String, delay: Double = 0.3, done: (([NewsPost]?) -> Void)? = nil) {
        guard search != nil, search?.query != query || search?.hasFailed == true else { return }
        search?.query = query
        guard !query.isEmpty else { search?.posts = []; return update() }
        search?.isLoading = true
        search?.hasFailed = false
        after(delay) { [weak self] in
            guard let self, self.search?.query == query, self.loads else { return }
            self.feed.search(query) { [weak self] posts in
                guard let self, self.search?.query == query else { return }
                self.search?.isLoading = false
                self.search?.hasFailed = posts == nil
                self.search?.posts = posts ?? []
                done?(posts)
                self.reader.scrollToTop(0, animated: false)
                self.update()
            }
        }
        update()
    }
    private func updateReaderFeed() { reader.showTab(animated: false) }

    // MARK: - Votes

    /// The heart: a second press only takes it back here, since a vote cannot be withdrawn.
    func like(_ post: NewsPost) {
        let id = post.identity, liked = !local.likes(id)
        local.setLiked(id, liked)
        guard liked else { return setNeedsUpdate() }
        bursts[id] = .init(kind: "interesting", at: clock())
        feed.vote(post, interesting: true)
        perform(.toast(strings("News.Controller.MoreSimilar", fallback: "More posts like this in For You.")))
        after(1.2) { [weak self] in self?.bursts[id] = nil; self?.setNeedsUpdate() }
        update()
    }

    func dislike(_ post: NewsPost, at once: Bool = false) {
        let id = post.identity, now = clock()
        guard feedback[id] == nil else { return }
        local.setLiked(id, false)
        feed.vote(post, interesting: false)
        feedback[id] = Feedback(post: post, phase: once ? .asking : .leaving, at: now)
        appeared[id] = nil
        update()
        guard !once else { return }
        after(NewsMotion.fadeOut) { [weak self] in
            guard let self, self.feedback[id]?.phase == .leaving else { return }
            self.feedback[id]?.phase = .asking
            self.feedback[id]?.at = self.clock()
            self.update()
        }
    }

    func undo(_ id: String, morphs: Bool) {
        guard let entry = feedback[id], entry.phase != .done, entry.fadeAt == 0 else { return }
        feed.vote(entry.post, interesting: true)
        guard !morphs else { feedback[id] = nil; return update() }
        feedback[id]?.fadeAt = clock()
        update()
        after(NewsMotion.fadeOut) { [weak self] in
            guard let self else { return }
            self.feedback[id] = nil
            self.appeared[id] = self.clock()
            self.update()
            self.after(1) { [weak self] in self?.appeared[id] = nil; self?.setNeedsUpdate() }
        }
    }

    func choose(_ id: String, hidesChannel: Bool) {
        guard let entry = feedback[id], entry.phase == .asking, entry.fadeAt == 0 else { return }
        let now = clock(), chat = entry.post.chatId
        feedback[id]?.phase = .done
        feedback[id]?.doneAt = now
        feedback[id]?.hidesChannel = hidesChannel
        var others: [String] = []
        if hidesChannel {
            others = posts(0).filter { $0.chatId == chat && $0.identity != id && feedback[$0.identity] == nil }.map(\.identity)
            // Marked before the channel is hidden, else they would be gone at once.
            for (index, other) in others.enumerated() { leaving[other] = now + 0.45 + 0.12 * Double(index) }
            hideChannel(entry.post, true)
            for (index, other) in others.enumerated() {
                after(0.45 + 0.12 * Double(index) + NewsMotion.fadeOut) { [weak self] in self?.leaving[other] = nil; self?.feed.drop([other]) }
            }
        }
        update()
        after(max(1.7, 0.45 + 0.12 * Double(others.count) + 0.6)) { [weak self] in
            guard let self, self.feedback[id] != nil else { return }
            self.feedback[id]?.fadeAt = self.clock()
            self.update()
            self.after(NewsMotion.fadeOut) { [weak self] in
                self?.feed.drop([id])
                self?.feedback[id] = nil
                self?.setNeedsUpdate()
            }
        }
    }

    private func hideChannel(_ post: NewsPost, _ reports: Bool) {
        setChannelHidden(post.chatId, true)
        if reports { feed.report(.hideChat, post) }
    }
    public func setChannelHidden(_ chat: Int64, _ hidden: Bool) {
        local.setHidden(chat, title: account.store.chats[chat]?.title ?? "", hidden)
        setNeedsUpdate()
        for observer in settingsObservers.values { observer() }
    }

    // MARK: - Topics

    func toggleInterest(_ id: Int, origin: CGPoint? = nil) {
        var ids = feed.selectedInterests
        let on = !ids.contains(id)
        if on { ids.append(id) } else { ids.removeAll { $0 == id } }
        interestTaps[id] = (clock(), origin)
        interestSparks[id] = NewsMotion.sparks()
        setInterests(ids)
    }
    /// Shown at once and saved a second after the last change.
    var pendingInterests: [Int]?
    func setInterests(_ ids: [Int]) {
        pendingInterests = ids
        feed.showInterests(ids)
        interestSave += 1
        let turn = interestSave
        after(1) { [weak self] in
            guard let self, self.interestSave == turn, let ids = self.pendingInterests else { return }
            self.pendingInterests = nil
            self.feed.setInterests(ids) { [weak self] saved in
                guard let self, saved, self.feed.forYou.posts.isEmpty else { return }
                self.refreshForYou(keepsPlace: false)
            }
        }
    }

    // MARK: - A post's actions

    /// "https://t.me/<channel>/<post>", when the channel is public.
    func link(_ post: NewsPost) -> String? {
        pictures.newsRows.username(post.chatId).map { "https://t.me/\($0)/\(post.messages[0].id >> 20)" }
    }
    public func isMember(_ chat: Int64) -> Bool {
        guard let id = account.store.chats[chat]?.raw.object("type")?.int("supergroup_id"), let status = account.store.supergroups[id]?.object("status")?.type else { return false }
        return !["chatMemberStatusLeft", "chatMemberStatusBanned"].contains(status)
    }
    /// Joined for News only: in no chat list (`supergroup.is_hidden_from_chat_lists`).
    func isOnlyInNews(_ chat: Int64) -> Bool {
        guard isMember(chat), let id = account.store.chats[chat]?.raw.object("type")?.int("supergroup_id") else { return false }
        return account.store.supergroups[id]?.bool("is_hidden_from_chat_lists") ?? false
    }

    func menu(_ post: NewsPost, key: Int, scope: Int, isReader: Bool) -> [Value] {
        func item(_ title: String, _ fallback: String, _ action: String, icon: String? = nil, image: String? = nil, destructive: Bool = false) -> Value {
            var fields: [String: Value] = ["title": .string(strings(title, fallback: fallback)), "id": .list([.string(action), .int(key)])]
            if let icon { fields["icon"] = .string(icon) }
            if let image { fields["image"] = .string(image) }
            if destructive { fields["destructive"] = .bool(true) }
            return .record(LoomRecord(fields))
        }
        let separator = Value.record(["separator": .bool(true)]), isProtected = pictures.newsRows.isProtected(post), link = link(post)
        var items: [Value] = []
        if !isReader {
            let expanded = isExpanded(post, scope: scope, reader: false)
            items.append(expanded ? item("News.PostRowItem.Collapse", "Collapse", "displayMode", image: "icon.newsMenuCompact") : item("News.PostRowItem.Expand", "Expand", "displayMode", image: "icon.newsMenuExpanded"))
        }
        if !isReader { items.append(item("News.PostRowItem.ShowInChat", "Show in Chat", "open")) }
        if !isProtected {
            items.append(item("Message.Context.Forward", "Forward", "forward", icon: "menu_forward"))
        }
        items.append(separator)
        if scope == 0 {
            items.append(item("News.PostRowItem.Interesting", "Interesting", "interesting", image: "icon.newsMenuInteresting"))
            items.append(item("News.PostRowItem.NotInterested", "Not Interested", "notInterested", image: "icon.newsMenuNotInterested"))
            items.append(separator)
        }
        items.append(item("StoryList.Context.OpenChannel", "Open Channel", "openChannel", icon: "menu_channel"))
        if scope == 0 { items.append(item("News.PostRowItem.HideFromForYou", "Hide Channel from For You", "hideFromForYou", icon: "menu_eye_slash")) }
        if link != nil { items.append(item("Modal.CopyLink", "Copy Link", "copyLink", icon: "menu_copy_link")) }
        if !isMember(post.chatId) || isOnlyInNews(post.chatId) {
            items.append(separator)
            items.append(item("News.PostRowItem.AddToChats", "Add to Chats", "addToChats", icon: "menu_message"))
            items.append(isOnlyInNews(post.chatId) ? item("News.PostRowItem.RemoveFromNews", "Remove from News", "removeFromNews", icon: "menu_delete", destructive: true)
                : item("News.PostRowItem.AddToNews", "Add to News", "addToNews", icon: "menu_add"))
        }
        return items
    }

    func act(_ action: String, _ post: NewsPost, scope: Int, isReader: Bool) {
        let id = post.identity, value = action.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        switch action {
        case "displayMode":
            rowModes[scope][id] = !isExpanded(post, scope: scope, reader: false)
            update()
        case "open":
            selected = id
            feed.report(.openMessage, post)
            perform(.open(post))
            setNeedsUpdate()
        case "openChannel":
            feed.report(.openChat, post)
            perform(.channel(post))
        case "forward": if !pictures.newsRows.isProtected(post) { perform(.forward(post)) }
        case "copyLink": if let link = link(post) { feed.report(.copyLink, post); perform(.copyLink(link)) }
        case "interesting": if scope == 0 { like(post) }
        case "notInterested": if scope == 0 { dislike(post, at: isReader) }
        case "swipeNotInterested": if scope == 0 { dislike(post, at: true) }
        case "hideFromForYou": hideChannel(post, true)
        case "comments": perform(.comments(post))
        case "addToChats": perform(.addToChats(post.chatId))
        case "addToNews": perform(.addToNews(post.chatId))
        case "removeFromNews": perform(.removeFromNews(post.chatId))
        case "stars:send", "stars:sheet": perform(.react(post.message, MessageReactions.paid))
        case _ where action.hasPrefix("link:"): perform(.link(value))
        case _ where action.hasPrefix("preview:"): if let url = post.message.content?.object("link_preview")?.string("url") { perform(.link("url:" + url)) }
        case _ where action.hasPrefix("file:"):
            let files = NewsFile.list(post.messages, strings: strings)
            if let index = Int(value), files.indices.contains(index) { perform(.file(files[index].message)) }
        case _ where action.hasPrefix("react:"):
            pulses[id] = .init(id: value, at: clock())
            perform(.react(post.message, value))
            after(1) { [weak self] in self?.pulses[id] = nil; self?.setNeedsUpdate() }
            update()
        default: break
        }
    }

    // MARK: - Translation (For You)

    private func translationKey(_ message: HistoryMessage, _ to: String) -> String { "\(message.chatId):\(message.id):\(message.editDate):\(to)" }
    func display(_ post: NewsPost) -> NewsPost {
        guard let to = local.state.translateTo, !translations.isEmpty, let text = translations[translationKey(post.message, to)] ?? nil else { return post }
        var post = post
        post.replace(post.message.withText(text))
        return post
    }
    /// The posts on screen are asked for, a few at a time.
    func translate(_ posts: [NewsPost]) {
        guard loads, let to = local.state.translateTo else { return }
        for message in posts.map(\.message) where translating < 6 {
            let key = translationKey(message, to)
            guard translations[key] == nil, let text = message.formattedText?.string("text"), text.contains(where: \.isLetter) else { continue }
            let language = Language.detect(text)
            guard language.map({ found in !Language.same(found, to) && !local.state.doNotTranslate.contains { Language.same($0, found) } }) ?? true else { continue }
            translations[key] = .some(nil)
            translating += 1
            account.client.send(TDObject("translateMessageText", ["chat_id": message.chatId, "message_id": message.id, "to_language_code": to, "tone": ""])) { [weak self] result in
                guard let self else { return }
                self.translating -= 1
                if result.type == "formattedText" { self.translations[key] = .some(result) }
                self.setNeedsUpdate()
            }
        }
    }

    // MARK: - Reading

    /// Looked at for a second: read, for the channel list's counts (kept here only).
    func viewed(_ identity: String) {
        guard local.view(identity) else { return }
        viewedVersion += 1
        for observer in viewedObservers.values { observer(.int(viewedVersion)) }
    }

    // MARK: - Publishing

    /// `newsHome.state()`.
    var state: Value {
        .record(["mode": .int(local.state.mode), "readerMode": .int(local.state.readerMode), "hasReader": .bool(showsReader), "settingsInline": .bool(showsReader),
                 "now": .int(Int(time().timeIntervalSince1970) / 60 * 60), "tz": .int(TimeZone.current.secondsFromGMT())])
    }
    func emitState() { let state = state; for observer in stateObservers.values { observer(state) } }

    public func setNeedsUpdate() {
        if ResizePass.takes(self, { [weak self] in self?.update() }) { return }
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.scheduled else { return }
            self.update()
        }
    }
    /// Lays the rows out again and gives them to the documents.
    public func update() {
        scheduled = false
        home.update()
        reader.update()
    }
    /// Once a minute: the times.
    public func tick() { emitState(); setNeedsUpdate() }
}

extension ChatHistoryLibrary {
    var newsRows: NewsRowBuilder { NewsRowBuilder(account: account, strings: strings, avatars: avatars, history: self, texts: texts) }
}

import AlkuCore
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// One of News's two documents (news.home.loom, news.reader.loom): the `newsList` library with its rows, the pill, the
/// edge and the refresh drop, and where its lists are scrolled. In the reader the found posts take For You's list.
public final class NewsPane {
    unowned let screen: NewsScreen
    public let isReader: Bool
    public weak var view: LoomView?
    /// The document's size and what covers its lists (the home's header; the tab bar).
    public var size = CGSize.zero { didSet { if size != oldValue { screen.setNeedsUpdate() } } }
    public var topInset: CGFloat = 0 { didSet { if topInset != oldValue { publishChrome() } } }
    public var bottomInset: CGFloat = 0 { didSet { if bottomInset != oldValue { publishChrome() } } }

    struct Row { var key: Int, kind: String, post: NewsPost?, height: CGFloat, value: Value }
    /// Where a list is: the row at its top edge, and how far that row's top is from the list's.
    struct Place { var key: Int, offset: CGFloat }
    struct Refresh: Equatable { var phase = "idle", gap: CGFloat = 0, at = 0.0 }
    final class Page {
        var rows: [Row] = [], pill: Value = .null, edge: CGFloat = 0, far = false, refresh = Refresh()
        var sinks: [String: [Int: (Value) -> Void]] = [:]
        var generation = -1, wantsUnread = false
    }
    let pages = [Page(), Page(), Page()]
    private struct Cached { var look: NewsRowBuilder.Look, post: NewsPost, time: String, avatar: String, mark: String, value: Value, height: CGFloat, isDone: Bool }
    private var cache: [Int: Cached] = [:]
    private var nextSink = 0, trackScheduled = false, dwell: (id: String, turn: Int) = ("", 0)
    var searchSession = 0, response = (attempt: 0, version: 0), presented: Int?
    var reading: Value = .null, readingSinks: [Int: (Value) -> Void] = [:]
    var readingEdge: Value = .null, readingEdgeSinks: [Int: (Value) -> Void] = [:]

    init(_ screen: NewsScreen, isReader: Bool) { self.screen = screen; self.isReader = isReader }

    func forgetRows() { cache = [:] }

    /// The list a tab's posts are in: the reader shows what was found in the first one.
    var shownPage: Int { screen.search != nil ? (isReader ? 0 : 2) : screen.tab }
    private func scope(_ page: Int) -> Int { page == 0 && isReader && screen.search != nil ? 2 : page }
    private func scrollId(_ page: Int) -> String { page == 2 ? "posts" : "feed\(page)" }
    func scroll(_ page: Int) -> Element? { view?.scrollElement(id: scrollId(page)) }
    func offset(_ page: Int) -> CGFloat { scroll(page)?.scrollOffset.y ?? 0 }
    private func top(_ page: Int) -> CGFloat { page == 2 ? 0 : topInset }

    /// The rows' width: the reader's card is at most 640 wide, with 2 points on either side.
    var rowWidth: CGFloat { isReader ? min(600, size.width - 40) + 40 - 4 : size.width }

    // MARK: - Rows

    func update() {
        guard size.width > 60 else { return }
        for page in 0..<(isReader ? 2 : 3) { layOut(page) }
        if isReader { publishReading() }
        publishPills()
        for page in 0...1 where pages[page].wantsUnread { openAtUnread(page) }
        trackSoon()
    }

    private func layOut(_ index: Int) {
        let page = pages[index], scope = scope(index)
        let rows: [Row]
        if !isReader, screen.showsReader, index < 2 {
            rows = stubs(index)
        } else if isReader, !screen.showsReader || index != 0 && screen.search != nil {
            rows = []
        } else if index == 2, screen.search == nil || presented == nil {
            rows = []
        } else { rows = build(scope, index) }
        let changed = rows.count != page.rows.count || zip(rows, page.rows).contains { $0.key != $1.key || $0.value != $1.value }
        guard changed else { page.rows = rows; return }
        // What is read stays where it is when posts come or change over it; at For You's top the new ones are to be seen.
        let holds = index < 2 && rows.first?.kind != "stub" && (offset(index) > 1 || scope == 1 && page.refresh.phase == "idle" && scroll(index) != nil)
        let places = holds ? self.places(index) : []
        page.rows = rows
        emit(index, "rows", .list(rows.map(\.value)))
        let keys = Set(rows.map(\.key))
        if let place = places.first(where: { keys.contains($0.key) }) { hold(place, index) }
    }

    private func build(_ scope: Int, _ page: Int) -> [Row] {
        var rows: [Row] = []
        let feed = screen.feed, prefix = isReader ? "r\(scope):" : "h\(scope):"
        switch scope {
        case 0:
            for item in screen.forYouItems {
                switch item {
                case .interests: if let row = interests(screen.key(prefix + "interests")) { rows.append(row) }
                case let .post(post): rows.append(row(post, scope, prefix))
                }
            }
            if !rows.contains(where: { $0.post != nil }) {
                if feed.forYou.hasError { rows.append(empty(prefix, "News.Controller.LoadFailed", action: "News.Controller.Retry")) }
                else if feed.forYou.isLoaded, !feed.forYou.isLoading, !feed.forYou.isRefreshing { rows.append(empty(prefix, "News.Controller.NoPosts", action: "News.Controller.Refresh")) }
                else { rows.append(shimmer(prefix)) }
            }
        case 1:
            let posts = screen.addedPosts
            rows = posts.map { row($0, scope, prefix) }
            if posts.isEmpty {
                if feed.added.hasError { rows = [empty(prefix, "News.Controller.LoadFailed", action: "News.Controller.Retry")] }
                else if feed.added.isLoaded, !feed.added.isLoading { rows = [empty(prefix, "News.Controller.ChannelsEmpty", action: nil)] }
                else { rows = [shimmer(prefix)] }
            }
        default:
            rows = screen.foundPosts.map { row($0, scope, prefix) }
            // The home's panel says these itself (news.search.loom).
            if isReader, rows.isEmpty, let search = screen.search {
                if search.hasFailed { rows = [empty(prefix, "News.SearchController.LoadFailed", action: "News.Controller.Retry")] }
                else if search.isLoading { rows = [shimmer(prefix)] }
                else if !search.query.isEmpty { rows = [empty(prefix, "News.SearchController.NoResults", action: nil)] }
            }
        }
        return rows
    }

    private func row(_ post: NewsPost, _ scope: Int, _ prefix: String) -> Row {
        let id = post.identity, key = screen.key(prefix + id)
        if scope == 0, let entry = screen.feedback[id], entry.phase != .leaving { return panel(key, entry) }
        let shown = screen.display(post), builder = screen.pictures.newsRows, now = Int(screen.time().timeIntervalSince1970)
        var look = NewsRowBuilder.Look(key: key, width: rowWidth, reader: isReader, expanded: screen.isExpanded(post, scope: scope, reader: isReader))
        look.opened = screen.opened.contains(id)
        look.active = !isReader && screen.selected == id
        look.liked = screen.local.likes(id)
        look.forYou = scope == 0
        look.fadeAt = screen.feedback[id]?.at ?? screen.leaving[id].flatMap { $0 <= screen.clock() ? $0 : nil } ?? 0
        look.fading = look.fadeAt > 0
        look.appearAt = screen.appeared[id] ?? 0
        look.freshAt = scope == 0 ? screen.fresh[id] ?? 0 : 0
        look.burst = screen.bursts[id]
        look.pulse = screen.pulses[id]
        let time = builder.timeText(shown.message.date, now: now), marks = PeerMarks(post.chatId, screen.account.store).any
        let avatar = screen.account.store.chats[post.chatId].map { screen.avatars.name(for: $0, size: 36) + $0.title } ?? ""
        if let known = cache[key], known.isDone, known.look == look, known.time == time, known.avatar == avatar, known.mark == marks, known.post == shown {
            return Row(key: key, kind: "post", post: post, height: known.height, value: known.value)
        }
        look.now = now
        let made = builder.record(shown, look)
        look.now = 0
        // Rows whose picture or file is still on its way are made again.
        let isDone = !NewsRowBuilder.pictures(shown).contains { screen.pictures.pictureImage($0)?.hasPrefix("media:visual:m:") ?? true }
            && !shown.messages.contains { screen.account.files.state($0.file).isActive }
        cache[key] = Cached(look: look, post: shown, time: time, avatar: avatar, mark: marks, value: made.value, height: made.height, isDone: isDone)
        return Row(key: key, kind: "post", post: post, height: made.height, value: made.value)
    }

    /// What the list of channels in the home column needs of a post.
    private func stubs(_ index: Int) -> [Row] {
        let builder = screen.pictures.newsRows, now = Int(screen.time().timeIntervalSince1970)
        return screen.posts(index).filter { screen.feedback[$0.identity] == nil }.map { post in
            let key = screen.key("h\(index):" + post.identity), chat = screen.account.store.chats[post.chatId], marks = PeerMarks(post.chatId, screen.account.store)
            return Row(key: key, kind: "stub", post: post, height: 0, value: .record([
                "key": .int(key), "kind": .string("stub"), "identity": .string(post.identity), "avatar": .string(chat.map { screen.avatars.name(for: $0, size: 36) } ?? screen.avatars.name(letters: "?")),
                "name": .string(chat?.title ?? ""), "time": .string(builder.timeText(post.message.date, now: now)), "date": .int(post.message.date), "height": .double(0),
                "status": .string(marks.mark), "statusIcon": .string(marks.mark.isEmpty ? marks.badge : ""), "statusW": .int(marks.any.isEmpty ? 0 : marks.width), "statusH": .int(marks.any.isEmpty ? 0 : 16),
            ]))
        }
    }

    private func empty(_ prefix: String, _ text: String, action: String?) -> Row {
        let key = screen.key(prefix + text)
        return Row(key: key, kind: "empty", post: nil, height: action == nil ? 80 : 120,
                   value: .record(["key": .int(key), "kind": .string("empty"), "text": .string(screen.strings(text)), "action": action.map { .string(screen.strings($0)) } ?? .null]))
    }
    private func shimmer(_ prefix: String) -> Row {
        let key = screen.key(prefix + "shimmer"), height = max(200, size.height - topInset - bottomInset)
        let header = NewsRowBuilder.lineHeight(.systemFont(ofSize: 13, weight: .medium)), line = NewsRowBuilder.lineHeight(.systemFont(ofSize: ChatFont.size)), head = max(18, header)
        return Row(key: key, kind: "shimmer", post: nil, height: height, value: .record(["key": .int(key), "kind": .string("shimmer"), "skeleton": .record([
            "width": .num(rowWidth), "height": .num(height), "inset": .double(14), "top": .double(12), "avatar": .double(18), "header": .num(head), "line": .num(line), "name": .double(120),
            "step": .num(24 + head + 4 + line * 3),
        ])]))
    }

    private func panel(_ key: Int, _ entry: NewsScreen.Feedback) -> Row {
        let chat = screen.account.store.chats[entry.post.chatId], title = chat?.title ?? "", strings = screen.strings
        func filled(_ key: String) -> String { strings(key).replacingOccurrences(of: "%1$@", with: title).replacingOccurrences(of: "%@", with: title) }
        let isDone = entry.phase == .done
        var post = Value.null
        if isReader {
            var look = NewsRowBuilder.Look(key: key, width: rowWidth, reader: true, expanded: screen.isExpanded(entry.post, scope: 0, reader: true))
            look.forYou = true
            look.now = Int(screen.time().timeIntervalSince1970)
            post = screen.pictures.newsRows.record(screen.display(entry.post), look).value
        }
        return Row(key: key, kind: "feedback", post: nil, height: 138, value: .record([
            "key": .int(key), "kind": .string("feedback"), "phase": .string(isDone ? "done" : "asking"), "title": .string(strings("News.PostFeedbackRowItem.PostHidden")), "undo": .string(strings("Chat.UndoManager.Undo", fallback: "Undo")),
            "choices": .list([
                .record(["id": .string("hideChannel"), "title": .string(filled("News.PostFeedbackRowItem.HideChannel")), "avatar": .string(chat.map { screen.avatars.name(for: $0, size: 22) } ?? screen.avatars.name(letters: "?")), "icon": .null]),
                .record(["id": .string("fewerLikeThis"), "title": .string(strings("News.PostFeedbackRowItem.HideSimilar")), "avatar": .null, "icon": .string("icon.newsFeedbackDislike")]),
            ]),
            "confirmation": .string(entry.hidesChannel ? filled("News.PostFeedbackRowItem.ChannelHidden") : strings("News.PostFeedbackRowItem.FewerSimilar")),
            "slim": .bool(false), "cardMatch": isReader ? .string("news_card_\(key)") : .null, "post": post, "motion": NewsMotion.feedback, "cascade": .null,
            "appearAt": .double(entry.at), "doneAt": .double(entry.doneAt), "fading": .bool(entry.fadeAt > 0), "fadeAt": .double(entry.fadeAt),
        ]))
    }

    private func interests(_ key: Int) -> Row? {
        let feed = screen.feed
        guard !feed.interests.isEmpty else { return nil }
        let font = LoomShapedFont.systemFont(ofSize: 13, weight: .medium), room = rowWidth - 28
        var x: CGFloat = 0, lines: CGFloat = 1
        let chips = feed.interests.map { topic -> Value in
            let on = feed.selectedInterests.contains(topic.id), w = NewsRowBuilder.width(topic.title, font) + 24 + (topic.emoji.isEmpty ? 0 : 26)
            if x > 0, x + w > room { x = 0; lines += 1 }
            x += w + 6
            let size = CGSize(width: w, height: 28), tap = screen.interestTaps[topic.id]
            return .record([
                "id": .int(topic.id), "title": .string(topic.title), "emoji": topic.emoji.isEmpty ? .null : .string(topic.emoji), "image": .null, "w": .num(w), "on": .bool(on), "selected": .bool(on), "at": .double(tap?.at ?? 0),
                "spark": topic.emoji.isEmpty ? .null : .string(topic.emoji), "sparks": on ? screen.interestSparks[topic.id] ?? .list([]) : .list([]),
                "ink": NewsMotion.ink(size, tap?.origin), "shine": NewsMotion.shine(size), "ripple": NewsMotion.ripple(w),
            ])
        }
        let title = feed.selectedInterests.isEmpty ? "News.InterestsRowItem.Interests" : "News.InterestsRowItem.Acknowledged"
        return Row(key: key, kind: "interests", post: nil, height: 12 + 18 + 11 + lines * 28 + (lines - 1) * 6 + 12, value: .record([
            "key": .int(key), "kind": .string("interests"), "icon": .string("📰"), "title": .string(screen.strings(title)), "header": .double(18), "chips": .list(chips), "motion": NewsMotion.interests, "cascade": .null,
        ]))
    }

    // MARK: - The document's sources

    /// A source of the library: what it has now, then each change.
    private func source(_ page: Int, _ name: String, _ now: Value, _ emit: @escaping (Value) -> Void) -> () -> Void {
        guard pages.indices.contains(page) else { return {} }
        nextSink += 1
        let id = nextSink
        pages[page].sinks[name, default: [:]][id] = emit
        emit(now)
        return { [weak self] in self?.pages[page].sinks[name]?[id] = nil }
    }
    private func emit(_ page: Int, _ name: String, _ value: Value) { for sink in pages[page].sinks[name]?.values.map({ $0 }) ?? [] { sink(value) } }

    private var chrome: Value {
        .record(["top": .num(topInset), "bottom": .num(bottomInset), "blur": .bool(topInset > 0), "jump": .null, "fades": .list([]), "offset": .double(0)])
    }
    func publishChrome() { for page in 0...1 { emit(page, "chrome", chrome) } }
    private func edge(_ page: Int, _ previous: CGFloat) -> Value {
        .record(["distance": .num(pages[page].edge), "previous": .num(previous), "extent": .double(20), "canAnimate": .bool(true)])
    }
    private func refreshValue(_ page: Int) -> Value {
        let refresh = pages[page].refresh
        return .record(["phase": .string(refresh.phase), "gap": .num(refresh.gap), "threshold": .num(Self.pullThreshold), "at": .double(refresh.at), "bob": .bool(true), "wobble": .bool(true)])
    }

    /// Unread posts above the ones on screen: a number, 0 when there are newer ones that are not loaded, nil for none.
    func unreadAbove(_ page: Int) -> Int? {
        let scope = scope(page), rows = pages[page].rows
        guard let first = visible(page).first(where: { $0.bottom > 1 })?.index else { return nil }
        if scope == 1 {
            if screen.feed.added.hasNewer { return 0 }
            let count = rows.prefix(first).filter { $0.post.map(screen.feed.added.isUnread) ?? false }.count
            return count > 0 ? count : nil
        }
        guard scope == 0, !screen.unseen.isEmpty else { return nil }
        return rows.prefix(first).contains { $0.post.map { screen.unseen.contains($0.identity) } ?? false } ? 0 : nil
    }
    private func publishPills() {
        for index in 0...1 {
            let page = pages[index]
            let value = Value.record(["unreadAbove": unreadAbove(index).map(Value.int) ?? .null, "far": .bool(page.far), "phase": .string(page.refresh.phase), "animated": .bool(true)])
            guard value != page.pill else { continue }
            page.pill = value
            emit(index, "pill", value)
        }
    }

    // MARK: - Scrolling

    /// The rows on screen, by the row at the list's top edge and the rows' own heights.
    func visible(_ page: Int) -> [(index: Int, top: CGFloat, bottom: CGFloat)] {
        guard let view, let scroll = scroll(page), let place = view.scrollPosition(of: scroll), let key = place.key.asInt,
              let first = pages[page].rows.firstIndex(where: { $0.key == key }) else { return [] }
        var result: [(Int, CGFloat, CGFloat)] = [], y = place.offset - top(page)
        let height = viewport(page)
        for index in first..<pages[page].rows.count where y < height {
            let bottom = y + pages[page].rows[index].height
            if bottom > 0 { result.append((index, y, bottom)) } // else it is under the header
            y = bottom
        }
        return result.map { (index: $0.0, top: $0.1, bottom: $0.2) }
    }
    private func viewport(_ page: Int) -> CGFloat { (scroll(page)?.frame.height ?? 0) - top(page) - bottomInset }

    /// `LoomView.onScroll`.
    public func scrolled(_ element: Element) {
        guard let page = (0..<pages.count).first(where: { scroll($0) === element }) else { return publishReadingEdge() }
        let offset = element.scrollOffset.y
        if page < 2 {
            let distance = min(20, max(0, offset)), previous = pages[page].edge
            if distance != previous { pages[page].edge = distance; emit(page, "edge", edge(page, previous)) }
            pages[page].far = offset > max(1, element.frame.height) * 3
            if offset <= 1, scope(page) == 0 { screen.unseen = [] }
            publishPills()
            if element.maxScrollOffset - offset < element.frame.height * 1.5 { loadMore(page) }
            if offset < element.frame.height, scope(page) == 1, screen.loads { screen.feed.loadNewer() }
        }
        if isReader, page == shownPage { publishReading() }
        trackSoon()
    }
    private func loadMore(_ page: Int) {
        guard screen.loads, page == shownPage else { return }
        switch scope(page) {
        case 0: if !screen.feed.forYou.posts.isEmpty { screen.feed.loadForYou() }
        case 1: screen.feed.loadOlder()
        default: break
        }
    }

    func scrollToTop(_ page: Int, animated: Bool = true) { _ = view?.scroll(id: scrollId(page), toOffset: 0, animated: animated) }

    private func places(_ page: Int) -> [Place] { visible(page).map { Place(key: pages[page].rows[$0.index].key, offset: $0.top) } }
    func place(_ page: Int) -> Place? { places(page).first }
    /// Puts a row back where it was after the rows changed their heights.
    func hold(_ place: Place, _ page: Int) {
        guard let view, let index = pages[page].rows.firstIndex(where: { $0.key == place.key }) else { return }
        // The rows' heights are the library's own, so the place is known before the rows are laid out.
        let above = pages[page].rows[..<index].reduce(0) { $0 + $1.height }
        view.updateNow()
        guard let scroll = scroll(page) else { return }
        view.scroll(scroll, toOffset: min(max(0, above - place.offset), scroll.maxScrollOffset), animated: false)
    }

    /// Added was loaded anew: its list opens at the first unread post.
    func noteGeneration() {
        let added = screen.feed.added, page = pages[1]
        guard added.isLoaded, page.generation != added.generation else { return }
        page.generation = added.generation
        page.wantsUnread = added.opensAtUnread
    }
    private func openAtUnread(_ page: Int) {
        // The read mark is an update of its own and may come after the posts.
        guard scroll(page) != nil, !pages[page].rows.isEmpty, pages[page].rows[0].kind == "post", screen.feed.added.readMark != nil else { return }
        pages[page].wantsUnread = false
        guard let post = screen.feed.added.firstUnread, let row = pages[page].rows.first(where: { $0.post?.identity == post.identity }) else { return }
        view?.updateNow()
        hold(Place(key: row.key, offset: 0), page)
    }

    /// The reader turns to the tab's list, or to the found posts.
    public func showTab(animated: Bool) {
        guard let view else { return }
        if isReader {
            view.runtime.set("feed", .int(screen.search != nil ? 2 : screen.tab))
            _ = view.handle("showFeedPage", [.int(screen.search != nil ? 0 : screen.tab), .bool(animated)])
        } else if view.runtime.value(of: "page")?.asInt != screen.tab {
            picking = screen.tab
            _ = view.handle("pick", [.int(screen.tab)])
        }
    }
    /// The home's `pick` answers with selectTab: that is not another click.
    private var picking: Int?
    private func select(_ index: Int) {
        if picking == index { picking = nil; return }
        screen.select(index)
    }

    // MARK: - Pulling down

    static let pullThreshold: CGFloat = 13.5
    /// The list is at its top and the touchpad pulls further down: `delta` in points, `ended` with the fingers up. True
    /// when the pull took the event.
    @discardableResult
    public func pull(_ delta: CGFloat, ended: Bool) -> Bool {
        let index = shownPage
        guard index < 2, screen.search == nil, screen.loads else { return false }
        let page = pages[index]
        guard page.refresh.phase == "idle" || page.refresh.phase == "pull" else { return false }
        if ended {
            guard page.refresh.phase == "pull" else { return false }
            if page.refresh.gap >= Self.pullThreshold { startRefresh(index) } else { setRefresh(index, Refresh()) }
            return true
        }
        guard offset(index) <= 0 else { return false }
        let gap = max(0, page.refresh.gap + delta * 0.15)
        guard gap > 0 || page.refresh.phase == "pull" else { return false }
        setRefresh(index, gap == 0 ? Refresh() : Refresh(phase: "pull", gap: gap))
        return true
    }
    private func setRefresh(_ index: Int, _ refresh: Refresh) {
        pages[index].refresh = refresh
        emit(index, "refresh", refreshValue(index))
        publishPills()
    }
    private func startRefresh(_ index: Int) {
        let started = screen.clock()
        setRefresh(index, Refresh(phase: "loading", at: started))
        var isOver = false
        let finish = { [weak self] in
            guard let self, !isOver else { return }
            isOver = true
            // The drop shows for 1.2 s at least.
            self.screen.after(max(0, 1.2 - (self.screen.clock() - started))) { [weak self] in
                guard let self else { return }
                self.setRefresh(index, Refresh(phase: "finishing", at: self.screen.clock()))
                self.screen.after(0.2) { [weak self] in self?.setRefresh(index, Refresh()) }
            }
        }
        screen.after(8, finish)
        if index == 0 { screen.refreshForYou(keepsPlace: false, finish) } else { screen.feed.loadNewer(force: true); finish() }
    }

    // MARK: - Reading

    func trackSoon() {
        guard !trackScheduled else { return }
        trackScheduled = true
        screen.after(0.15) { [weak self] in
            self?.trackScheduled = false
            self?.track()
        }
    }

    /// The posts on screen: translated, seen, and in Added read up to the newest one that is there whole. Nothing goes out
    /// unless the user is looking, and TDClient still has the last word (Spy Mode, shots).
    public func track() {
        guard screen.showsReader == isReader else { return }
        if isReader { publishReading() }
        publishPills()
        let page = shownPage, scope = scope(page), rows = pages[page].rows, shown = visible(page), height = viewport(page)
        let posts = shown.compactMap { rows[$0.index].post }
        if scope != 1 { screen.translate(posts) }
        guard screen.isWatching() else { return }
        screen.feed.view(posts)
        if scope == 1, let newest = shown.first(where: { rows[$0.index].post != nil && ($0.top >= -1 && $0.bottom <= height + 1 || $0.top <= 0 && $0.bottom >= height) }).flatMap({ rows[$0.index].post }) {
            screen.feed.markRead(newest.position)
        }
        let line = min(height / 3, offset(page))
        let atLine = shown.first { $0.bottom > line && rows[$0.index].post != nil }.flatMap { rows[$0.index].post?.identity }
        guard let id = jumped?.identity ?? atLine, id != dwell.id else { return }
        dwell = (id, dwell.turn + 1)
        let turn = dwell.turn
        screen.after(1) { [weak self] in
            guard let self, self.dwell.turn == turn else { return }
            if self.screen.isWatching() { self.screen.viewed(id) } else { self.dwell.id = "" }
        }
    }

    /// The post the channel list was clicked for: it counts as the one being read until the user scrolls on, although a
    /// short post's end is above the reading line.
    private var jumped: (identity: String, page: Int, at: Double, offset: CGFloat)?

    /// Which post is at the reading line, for the channel list beside the reader.
    private func publishReading(jump: Bool = false) {
        guard isReader else { return }
        let page = shownPage, rows = pages[page].rows
        var value = Value.null
        let line = min(viewport(page) / 3, offset(page))
        if let target = jumped {
            if screen.clock() - target.at < 0.8 { jumped?.offset = offset(page) } // still on its way
            else if target.page != page || abs(target.offset - offset(page)) > 1 { jumped = nil }
        }
        let shown = visible(page), pinned = jumped.flatMap { target in shown.first { rows[$0.index].post?.identity == target.identity } }
        if screen.search == nil, let at = pinned ?? shown.first(where: { $0.bottom > line && rows[$0.index].post != nil }), let post = rows[at.index].post {
            let avatar = screen.account.store.chats[post.chatId].map { screen.avatars.name(for: $0, size: 36) } ?? screen.avatars.name(letters: "?")
            value = .record(["identity": .string(post.identity), "avatar": .string(avatar), "fraction": .num(min(1, max(0, (line - at.top) / max(1, at.bottom - at.top)))), "page": .int(page),
                             "jump": .bool(jump), "snap": .bool(false)])
        }
        guard value != reading else { return }
        reading = value
        for sink in readingSinks.values { sink(value) }
        screen.home.publishReadingEdge()
    }

    /// The channel list asked for a post: its top goes under the reader's top.
    func jump(to identity: String) {
        let page = shownPage
        guard let row = pages[page].rows.first(where: { $0.post?.identity == identity }) else { return }
        jumped = (identity, page, screen.clock(), offset(page))
        _ = view?.handle("focusPost", [.int(row.key)])
        publishReading(jump: true)
    }

    // MARK: - A row's clicks

    private func post(_ key: Int) -> (post: NewsPost, scope: Int, row: Row, page: Int)? {
        for (page, entry) in pages.enumerated() { if let row = entry.rows.first(where: { $0.key == key }), let post = row.post { return (post, scope(page), row, page) } }
        return nil
    }
    private func identity(_ key: Int) -> String? { screen.feedback.keys.first { screen.key((isReader ? "r0:" : "h0:") + $0) == key } }

    func open(_ key: Int) {
        guard let (post, scope, row, _) = post(key), screen.feedback[post.identity] == nil else { return }
        if case let .record(record) = row.value, case let .record(x)? = record["x"], x["hasMore"] == .bool(true) {
            screen.opened.insert(post.identity)
            screen.update()
        } else { screen.act("open", post, scope: scope, isReader: isReader) }
    }
    func menu(_ key: Int) -> [Value] { post(key).map { screen.menu($0.post, key: key, scope: $0.scope, isReader: isReader) } ?? [] }
    func pick(_ key: Int, _ action: String) {
        guard let (post, scope, _, _) = post(key) else { return }
        if action == "showMenu" { _ = view?.handle("postMenuShow", [.list(menu(key))]); return }
        screen.act(action, post, scope: scope, isReader: isReader)
    }

    // MARK: - Libraries

    public func install(into libraries: LoomLibraries) {
        func int(_ args: [Value], _ index: Int = 0) -> Int { args.indices.contains(index) ? args[index].asInt ?? 0 : 0 }
        func string(_ args: [Value], _ index: Int) -> String { args.indices.contains(index) ? args[index].asString ?? "" : "" }
        func flag(_ args: [Value], _ index: Int) -> Bool { args.indices.contains(index) && args[index] == .bool(true) }
        func action(_ name: String, _ body: @escaping (NewsPane, [Value]) -> Void) {
            libraries.implementAction(name) { [weak self] args, call in
                if let self { body(self, args) }
                call.reply()
            }
        }
        func source(_ name: String, _ value: @escaping (NewsPane, Int) -> Value) {
            libraries.implementSource("newsList." + name) { [weak self] args, _, emit in
                guard let self else { return {} }
                return self.source(int(args), name, value(self, int(args)), emit)
            }
        }
        source("rows") { .list($0.pages[$1].rows.map(\.value)) }
        source("avatars") { _, _ in .list([]) }
        source("pill") { pane, page in pane.pages[page].pill.isNull ? .record(["unreadAbove": .null, "far": .bool(false), "phase": .string("idle"), "animated": .bool(false)]) : pane.pages[page].pill }
        source("chrome") { pane, _ in pane.chrome }
        source("edge") { $0.edge($1, $0.pages[$1].edge) }
        source("refresh") { $0.refreshValue($1) }
        libraries.implement("newsList.menu") { [weak self] args in .list(self?.menu(int(args)) ?? []) }
        libraries.implement("newsList.pillAccessibilityLabel") { args in .string(string(args, 0).replacingOccurrences(of: "↑", with: "").trimmingCharacters(in: .whitespaces)) }
        action("newsList.open") { $0.open(int($1)) }
        action("newsList.openPeer") { $0.pick(int($1), "openChannel") }
        action("newsList.openTile") { pane, args in if let post = pane.post(int(args))?.post { pane.screen.perform(.viewer(post, int(args, 1))) } }
        action("newsList.menuPick") { $0.pick(int($1), string($1, 1)) }
        action("newsList.swipe") { $0.pick(int($1), string($1, 1)) }
        action("newsList.rowAction") { pane, _ in
            if pane.screen.search?.hasFailed == true { pane.screen.find(pane.screen.search?.query ?? "", delay: 0) }
            else if pane.screen.tab == 1 { pane.screen.feed.loadAdded() }
            else if pane.screen.feed.forYou.hasError { pane.screen.feed.loadForYou() }
            else { pane.screen.refreshForYou(keepsPlace: false) }
        }
        action("newsList.interest") { pane, args in
            let key = int(args), id = int(args, 1)
            var origin: CGPoint?
            if let view = pane.view, let element = view.element(id: "news_interest_\(key)_\(id)"), let at = view.menuEvent?.locationInWindow {
                let rect = view.rect(of: element), point = view.convert(at, from: nil)
                if rect.contains(point) { origin = CGPoint(x: point.x - rect.minX, y: point.y - rect.minY) }
            }
            pane.screen.toggleInterest(id, origin: origin)
        }
        action("newsList.feedback") { pane, args in
            guard let id = pane.identity(int(args)) else { return }
            switch string(args, 1) {
            case "undo": pane.screen.undo(id, morphs: false)
            case "undoMorph": pane.screen.undo(id, morphs: true)
            case "hideChannel": pane.screen.choose(id, hidesChannel: true)
            case "fewerLikeThis": pane.screen.choose(id, hidesChannel: false)
            default: break
            }
        }
        action("newsList.openNewPosts") { pane, args in pane.screen.openNewPosts(int(args)) }
        installHome(libraries)
        installSearch(libraries)
    }

    private func installHome(_ libraries: LoomLibraries) {
        func observe(_ name: String, _ sinks: ReferenceWritableKeyPath<NewsPane, [Int: (Value) -> Void]>, _ value: @escaping (NewsPane) -> Value) {
            libraries.implementSource("newsHome." + name) { [weak self] _, _, emit in
                guard let self else { return {} }
                self.nextSink += 1
                let id = self.nextSink + (self.isReader ? 1_000_000 : 0)
                self[keyPath: sinks][id] = emit
                emit(value(self))
                return { [weak self] in self?[keyPath: sinks][id] = nil }
            }
        }
        func action(_ name: String, _ body: @escaping (NewsPane, [Value]) -> Void) {
            libraries.implementAction("newsHome." + name) { [weak self] args, call in
                if let self { body(self, args) }
                call.reply()
            }
        }
        observe("state", \.screen.stateObservers) { $0.screen.state }
        observe("viewedVersion", \.screen.viewedObservers) { .int($0.screen.viewedVersion) }
        // What the reader shows, for the home's list.
        observe("reading", \.screen.reader.readingSinks) { $0.screen.reader.reading }
        observe("readingEdge", \.readingEdgeSinks) { $0.readingEdge }
        libraries.implement("newsHome.pinchMath") { args in
            guard let ratio = args.first?.asDouble, ratio > 0 else { return .null }
            let progress = log(ratio) / -log(0.8)
            return .record(["progress": .double(progress), "tangent": .double(tanh(progress)), "reduceMotion": .bool(PlatformAccessibilitySettings.reduceMotion)])
        }
        libraries.implement("newsHome.unreadCounts") { [weak self] args in
            guard let self else { return .null }
            return .list((args.first?.asList ?? []).map { run in
                .int((run.asList?.last?.asList ?? []).filter { $0.asString.map { !self.screen.local.viewed.contains($0) } ?? false }.count)
            })
        }
        action("selectTab") { $0.select($1.first?.asInt ?? 0) }
        action("reloadFeed") { pane, _ in pane.screen.reload() }
        action("markAllRead") { pane, _ in pane.screen.feed.markAllRead() }
        action("setMode") { $0.screen.setMode($1.first?.asInt ?? 0) }
        action("prepareMode") { _, _ in }
        action("prepareChannel") { _, _ in }
        action("searchResponder") { _, _ in }
        action("revealReading") { pane, _ in pane.revealReading() }
        action("openSettings") { pane, _ in pane.screen.perform(.settings) }
        action("jumpToPost") { pane, args in if let id = args.first?.asString { pane.screen.perform(.reader); pane.screen.reader.jump(to: id) } }
        action("jumpToChannel") { _, _ in }
        action("search") { pane, args in
            let text = (args.first?.asString ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if pane.isReader { pane.screen.find(text) } else { _ = pane.view?.handle("search", [.string(text)]) }
        }
        action("searchState") { pane, args in pane.showSearch(args.first == .bool(true), animated: args.last == .bool(true)) }
    }

    /// Where the channel being read is in the home's list: the document's own rows and their places.
    private var readingRow: (top: CGFloat, height: CGFloat)? {
        guard !isReader, case let .record(record) = screen.reader.reading, let id = record["identity"]?.asString, let view,
              let runs = view.runtime.value(of: "channelList")?.asList, let places = view.runtime.value(of: "itemY")?.asList,
              let index = runs.firstIndex(where: { run in
                  guard case let .record(run) = run else { return false }
                  return run["identities"]?.asList?.contains(.string(id)) ?? false
              }), places.indices.contains(index), let y = places[index].asDouble else { return nil }
        return (CGFloat(y) + 4, 50)
    }
    /// "above" or "below" while that channel is out of sight: a chip leads back to it.
    func publishReadingEdge() {
        guard !isReader else { return }
        var value = Value.null
        if screen.showsReader, let row = readingRow, let scroll = view?.scrollElement(id: "channelsScroll") {
            let shown = scroll.frame.height - Self.wideHeader - bottomInset, top = row.top - scroll.scrollOffset.y
            value = top + row.height <= 0 ? .string("above") : top >= shown ? .string("below") : .null
        }
        guard value != readingEdge else { return }
        readingEdge = value
        for sink in readingEdgeSinks.values { sink(value) }
    }
    /// The list of channels begins under the title and the search field (`searchTop`).
    static let wideHeader: CGFloat = 90
    private func revealReading() {
        guard let row = readingRow, let scroll = view?.scrollElement(id: "channelsScroll") else { return }
        let shown = scroll.frame.height - Self.wideHeader - bottomInset
        _ = view?.scroll(id: "channelsScroll", toOffset: max(0, min(scroll.maxScrollOffset, row.top - (shown - row.height) / 2)), animated: true)
    }

    // MARK: - The search

    func showSearch(_ shown: Bool, animated: Bool) {
        guard shown != (screen.search != nil), let view else { return }
        if !shown { presented = nil }
        screen.setSearch(shown)
        if isReader { return showTab(animated: animated) }
        if shown {
            searchSession += 1
            _ = view.handle("searchOpen", [.int(searchSession)])
        } else { _ = view.handle("dismiss", []) }
        _ = view.handle("searching", [.bool(shown), .bool(animated)])
        _ = view.handle("searchMode", [.bool(animated)])
        _ = view.handle("searchPanel", [.bool(shown), .bool(animated)])
        if !shown { screen.after(0.4) { [weak view] in _ = view?.handle("searchClosed", []) } }
    }

    private func installSearch(_ libraries: LoomLibraries) {
        guard !isReader else { return }
        libraries.implementSource("newsSearch.rows") { [weak self] args, _, emit in
            guard let self, (args.first?.asInt ?? 0) != 0 else { emit(.list([])); return {} }
            return self.source(2, "rows", .list(self.pages[2].rows.map(\.value)), emit)
        }
        libraries.implementSource("newsSearch.avatars") { _, _, emit in emit(.list([])); return {} }
        libraries.implementSource("newsSearch.results") { [weak self] args, _, emit in
            guard let self, case let .record(request)? = args.first, let query = request["query"]?.asString else { return {} }
            let attempt = request["attempt"]?.asInt ?? 0
            var isOver = false
            self.screen.find(query, delay: args.last?.asDouble ?? 0.3) { [weak self] posts in
                guard let self, !isOver else { return }
                self.response = (attempt, self.response.version + 1)
                emit(.record(["attempt": .int(attempt), "version": .int(self.response.version), "postCount": posts.map { .int($0.count) } ?? .null]))
            }
            return { isOver = true }
        }
        libraries.implementAction("newsSearch.present") { [weak self] args, call in
            self?.presented = args.first?.asInt
            if args.first?.asInt == nil { self?.screen.find("") }
            self?.screen.update()
            self?.scrollToTop(2, animated: false)
            call.reply()
        }
        for name in ["layout", "track"] { libraries.implementAction("newsSearch." + name) { _, call in call.reply() } }
    }
}

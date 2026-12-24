import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The pane at the chat's right with a forum's topics, the people writing to a channel, or the chats of Saved Messages
/// (ForumSidebarController): the Mac's forum.sidebar.loom with forum.sidebar.rows.loom in its rows and results slots.
public final class ForumSidebar {
    let account: Account
    let strings: Strings
    let list: ChatListLibrary
    /// The pane, its rows and its search's results; made by the host.
    public private(set) var view: LoomView!
    public private(set) var rowsView: LoomView!
    public private(set) var resultsView: LoomView!
    /// A row was clicked: a topic (nil: the whole chat), and a message there that the search found.
    public var onOpen: ((SendOptions.Topic?, Int64?) -> Void)?
    public var onNewTopic: (() -> Void)?
    /// A row's menu is wanted, at a point of the window.
    public var onMenu: ((TopicSummary, CGPoint?) -> Void)?

    /// The chat whose topics are shown.
    public private(set) var chatId: Int64?
    public var selected: SendOptions.Topic? { didSet { if selected != oldValue { setNeedsUpdate() } } }
    public private(set) var query = ""
    private var found: (topics: [TopicSummary], messages: [TDObject]) = ([], [])
    private var searchTurn = 0
    private var scheduled = false
    static let rootKey = "root"

    public init(account: Account, strings: Strings, list: ChatListLibrary) {
        self.account = account
        self.strings = strings
        self.list = list
        account.topics.onChange { [weak self] chat in if chat == self?.chatId { self?.setNeedsUpdate() } }
    }

    public static let libraryNames = ["forumSidebar", "ui"]

    public func install(into libraries: LoomLibraries) {
        libraries.implementAction("forumSidebar.search") { [weak self] args, call in
            self?.search(args.first?.asString ?? "")
            call.reply()
        }
        libraries.implementAction("forumSidebar.newTopic") { [weak self] _, call in
            self?.onNewTopic?()
            call.reply()
        }
    }

    public func setViews(pane: LoomView, rows: LoomView, results: LoomView) {
        view = pane
        rowsView = rows
        resultsView = results
        let embedded = ["forum:rows": EmbeddedView(rows), "forum:search": EmbeddedView(results)]
        pane.media = { element, _ in embedded[element.style.image] }
        for rowsView in [rows, results] {
            rowsView.onEmit = { [weak self, weak rowsView] name, args in
                guard let self, let key = args.first?.asString else { return }
                switch name {
                case "open": self.open(key)
                case "menu":
                    guard let topic = self.topic(key) else { return }
                    self.onMenu?(topic, rowsView?.menuEvent?.locationInWindow)
                default: break
                }
            }
        }
        rows.onScroll = { [weak self] scroll in
            guard let self, let chatId = self.chatId, scroll.maxScrollOffset - scroll.scrollOffset.y < 500, self.account.topics.hasMore(chatId), !self.account.topics.isLoading(chatId) else { return }
            Task { @MainActor in await self.account.topics.loadMore(chatId) }
        }
    }

    // MARK: Contents

    /// Shows a chat's topics (nil: nothing is shown any more).
    public func show(_ chatId: Int64?) {
        guard chatId != self.chatId else { return }
        self.chatId = chatId
        selected = nil
        search("")
        _ = view?.handle("cancelSearch")
        guard let chatId else { return }
        setNeedsUpdate()
        Task { @MainActor [account] in await account.topics.open(chatId) }
    }

    public func setNeedsUpdate() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in
            self?.scheduled = false
            self?.update()
        }
    }

    /// Whether the user may add a topic (`can_create_topics`, or an administrator's right).
    public var canCreate: Bool {
        guard let chatId, account.topics.kind(chatId) == .forum else { return false }
        return TopicRights(account.store, chatId).canCreate
    }

    public func update() {
        guard let chatId, let view, let rowsView else { return }
        let kind = account.topics.kind(chatId)
        _ = view.handle("update", [.string(kind == .saved ? strings("Peer.SavedMessages") : account.store.chats[chatId]?.title ?? ""), .bool(canCreate)])
        for list in [rowsView, resultsView] { list?.setScrollInsets(top: 0, bottom: canCreate ? 88 : 0) }
        _ = rowsView.handle("update", [.list(rows()), .string(selected.map(Self.key) ?? Self.rootKey)])
        if !query.isEmpty { _ = resultsView.handle("update", [.list(results()), .string("")]) }
    }

    /// The whole chat, then its topics.
    public func rows() -> [Value] {
        guard let chatId else { return [] }
        let topics = account.topics.topics(chatId).filter { !$0.isHidden || TopicRights(account.store, chatId).canManage }
        let keys = topics.map { Self.key($0.topic) }
        return [list.allTopicsRecord(chatId, key: Self.rootKey, next: keys.first ?? "")]
            + topics.enumerated().map { list.topicRecord($1, key: keys[$0], next: $0 + 1 < keys.count ? keys[$0 + 1] : "") }
    }

    static func key(_ topic: SendOptions.Topic) -> String {
        switch topic {
        case .thread(let id): return "t.\(id)"
        case .forum(let id): return "t.\(id)"
        case .directMessages(let id), .savedMessages(let id): return "t.\(id)"
        }
    }

    private func topic(_ key: String) -> TopicSummary? {
        guard let chatId else { return nil }
        return (account.topics.topics(chatId) + found.topics).first { Self.key($0.topic) == key }
    }

    func open(_ key: String) {
        if key == Self.rootKey { onOpen?(nil, nil); return }
        if key.hasPrefix("m."), let id = Int64(key.dropFirst(2)), let message = found.messages.first(where: { $0.int("id") == id }) {
            onOpen?(SendOptions.Topic(message.object("topic_id")), id)
        } else if let topic = topic(key) { onOpen?(topic.topic, nil) }
    }

    /// Escape in the pane: its search ends.
    public func escape() -> Bool {
        guard !query.isEmpty || view.focusedFieldId != nil else { return false }
        _ = view.handle("cancelSearch")
        view.window?.makeFirstResponder(nil)
        return true
    }

    // MARK: Search

    /// Topics by name, then messages (forums: asked of the server; the others by what is loaded).
    func search(_ text: String) {
        query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        searchTurn += 1
        let turn = searchTurn, query = query
        guard let chatId, !query.isEmpty, let kind = account.topics.kind(chatId) else { found = ([], []); return }
        found = (account.topics.topics(chatId).filter { list.title($0).localizedCaseInsensitiveContains(query) }, [])
        update()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, turn == self.searchTurn else { return }
            let client = self.account.client
            if kind == .forum, let result = try? await client.request(TDObject("getForumTopics", ["chat_id": chatId, "query": query, "limit": 20])) {
                guard turn == self.searchTurn else { return }
                for item in result.objects("topics") { self.account.topics.insert(item, chatId) }
                let ids = Set(result.objects("topics").compactMap { $0.object("info")?.int("forum_topic_id") }.map { SendOptions.Topic.forum(Int($0)) })
                self.found.topics = self.account.topics.topics(chatId).filter { ids.contains($0.topic) || self.list.title($0).localizedCaseInsensitiveContains(query) }
                self.update()
            }
            let request = kind == .saved
                ? TDObject("searchSavedMessages", ["saved_messages_topic_id": 0, "query": query, "from_message_id": 0, "offset": 0, "limit": 50])
                : TDObject("searchChatMessages", ["chat_id": chatId, "query": query, "from_message_id": 0, "offset": 0, "limit": 50])
            guard let result = try? await client.request(request), turn == self.searchTurn else { return }
            self.found.messages = result.objects("messages")
            self.update()
        }
    }

    func results() -> [Value] {
        guard let chatId else { return [] }
        let keys = found.topics.map { Self.key($0.topic) } + found.messages.map { "m.\($0.int("id") ?? 0)" }
        func next(_ n: Int) -> String { n + 1 < keys.count ? keys[n + 1] : "" }
        return found.topics.enumerated().map { list.topicRecord($1, key: keys[$0], next: next($0)) }
            + found.messages.enumerated().map { n, message in
                let topic = SendOptions.Topic(message.object("topic_id")).flatMap { topic -> TopicSummary? in
                    if case let .forum(id) = topic { return account.topics.forumTopic(chatId, id) }
                    return account.topics.topic(chatId, topic)
                }
                return list.foundRecord(message, topic: topic, key: keys[found.topics.count + n], next: next(found.topics.count + n))
            }
    }
}

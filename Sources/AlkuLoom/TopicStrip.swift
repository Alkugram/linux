import AlkuCore
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// Where the open forum's topics are shown inside the chat (MonoforumUIState): a strip of glass at its left, or tabs in
/// the panels under the title. `none`: in the pane at the right (ForumSidebar), or nowhere.
public enum TopicsPlace: String {
    case none = "", strip = "vertical", tabs = "horizontal"

    /// A forum whose admins chose tabs has its topics in the chat, at any width; one that has the pane at the right
    /// (`has_forum_sidebar`) not. With the chat list narrowed to its photos every other forum's are there too, as the list
    /// has no room for them (Peer.displayForumAsTabs(splitState:)). `saved`: the choice made for this chat.
    public static func resolve(forum group: TDObject?, narrowList: Bool, saved: String?) -> TopicsPlace {
        guard let group, group.bool("is_forum"), !group.bool("has_forum_sidebar"), group.bool("has_forum_tabs") || narrowList else { return .none }
        return saved.flatMap(TopicsPlace.init(rawValue:)) == .tabs ? .tabs : .strip
    }

    /// The setting that keeps a chat's choice (FastSettings.monoforumState).
    public static func key(_ chat: Int64) -> String { "forum.topics.\(chat)" }
}

/// The topics of the open forum inside its chat: the strip's view (alkugram.chat.topics.loom, after the Mac's
/// chat.screen.monoforum.loom) and the record of the tabs (HeaderMonoforum).
public final class TopicStrip {
    let account: Account
    let strings: Strings
    public let view: LoomView
    public private(set) var chatId: Int64?
    public var place = TopicsPlace.none { didSet { if place != oldValue { setNeedsUpdate() } } }
    public var selected: SendOptions.Topic? { didSet { if selected != oldValue { setNeedsUpdate() } } }
    /// A topic was chosen (nil: the whole chat).
    public var onOpen: ((SendOptions.Topic?) -> Void)?
    public var onMenu: ((TopicSummary) -> Void)?
    /// The strip becomes tabs, or the tabs a strip.
    public var onToggle: (() -> Void)?
    /// The tabs' record changed.
    public var onTabs: (() -> Void)?
    /// The colour of a muted topic's count: white, and the accent's text colour on monochrome themes.
    public var mutedInk: () -> String = { "#ffffff" }
    private var scheduled = false
    /// The user's own order of the pinned topics until the server's arrives.
    private var moved: [SendOptions.Topic]?

    public init(account: Account, strings: Strings, view: LoomView) {
        self.account = account
        self.strings = strings
        self.view = view
        account.topics.onChange { [weak self] chat in if chat == self?.chatId { self?.moved = nil; self?.setNeedsUpdate() } }
        view.onEmit = { [weak self] name, args in self?.act(name, args) }
        view.onScroll = { [weak self] scroll in if scroll.maxScrollOffset - scroll.scrollOffset.y < 300 { self?.loadMore() } }
    }

    public func show(_ chat: Int64?) {
        guard chat != chatId else { return }
        chatId = chat
        moved = nil
        selected = nil
        setNeedsUpdate()
        guard let chat else { return }
        Task { @MainActor [account] in await account.topics.open(chat) }
    }

    func loadMore() {
        guard let chatId, account.topics.hasMore(chatId), !account.topics.isLoading(chatId) else { return }
        Task { @MainActor [account] in await account.topics.loadMore(chatId) }
    }

    /// A row's action, from the strip or the tabs: "select", "menu" (with the topic's key), "move" (from, to) or "toggle".
    public func act(_ name: String, _ args: [Value]) {
        switch name {
        case "toggle": onToggle?()
        case "select": if let key = args.first?.asString { onOpen?(topics().first { ForumSidebar.key($0.topic) == key }?.topic) }
        case "menu": if let key = args.first?.asString, let topic = topics().first(where: { ForumSidebar.key($0.topic) == key }) { onMenu?(topic) }
        case "move": if let from = args.first?.asInt, let to = args.dropFirst().first?.asInt { move(from, to) }
        case "more": loadMore()
        default: break
        }
    }

    /// Topics in their order; hidden ones only for who can show them again.
    func topics() -> [TopicSummary] {
        guard let chatId else { return [] }
        let list = account.topics.topics(chatId).filter { !$0.isHidden || TopicRights(account.store, chatId).canManage }
        guard let moved else { return list }
        let pinned = moved.compactMap { topic in list.first { $0.topic == topic } }
        return pinned + list.filter { topic in !moved.contains(topic.topic) }
    }

    /// A pinned topic was dragged to another place among them (`from` and `to` count from the first pinned one).
    func move(_ from: Int, _ to: Int) {
        guard let chatId else { return }
        var pinned = topics().filter(\.isPinned).map(\.topic)
        guard pinned.indices.contains(from), pinned.indices.contains(to), from != to else { return }
        pinned.insert(pinned.remove(at: from), at: to)
        moved = pinned
        setNeedsUpdate()
        let ids = pinned.compactMap { topic -> Int? in if case .forum(let id) = topic { return id }; return nil }
        account.client.send(TDObject("setPinnedForumTopics", ["chat_id": chatId, "forum_topic_ids": ids])) { [weak self] result in
            guard result.type == "error" else { return }
            self?.moved = nil
            self?.setNeedsUpdate()
        }
    }

    public func setNeedsUpdate() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.scheduled = false
            self?.update()
        }
    }

    public func update() {
        switch place {
        case .none: break
        case .strip: view.runtime.set("rows", .list(rows()))
        case .tabs: onTabs?()
        }
        if place == .strip { view.runtime.set("movable", .int(topics().prefix { $0.isPinned }.count)) }
    }

    static let titleFont = LoomShapedFont.systemFont(ofSize: 13)
    static let tabFont = LoomShapedFont.systemFont(ofSize: 14)
    static let badgeFont = LoomShapedFont.systemFont(ofSize: 12, weight: .medium)
    /// The room for a topic's name in the strip, on two lines at most.
    static let titleRoom = 70.0

    /// The whole chat's row first (its key empty), then the topics'. A row is 14 + 30 for the icon + 16 for each line.
    func rows() -> [Value] {
        let all = strings("Chat.MonoforumUI.AllTab", fallback: "All")
        var rows: [Value] = [.record(["key": .string(""), "title": .string(all), "media": .string(""), "h": .double(60), "th": .double(16), "badge": .string(""), "bw": .double(0), "ink": .string(""),
                                      "muted": .bool(false), "pin": .bool(false), "lock": .bool(false), "selected": .bool(selected == nil)])]
        for topic in topics() {
            let lines = Double(ChatPaneLibrary.width(topic.name, Self.titleFont)) > Self.titleRoom ? 2.0 : 1.0
            var record = fields(topic)
            record["h"] = .double(44 + lines * 16)
            record["th"] = .double(lines * 16)
            rows.append(.record(record))
        }
        return rows
    }

    /// Unread messages (or the mark) come before the pin and the lock.
    func fields(_ topic: TopicSummary) -> [String: Value] {
        let unread = topic.unread > 0 ? Self.short(topic.unread) : topic.isMarkedUnread ? " " : ""
        let width = unread.isEmpty ? 0 : max(19, ceil(Double(ChatPaneLibrary.width(unread, Self.badgeFont))) + 8)
        return ["key": .string(ForumSidebar.key(topic.topic)), "title": .string(topic.name), "media": .string("chatlist-topic:0" + TopicIcons.spec(topic)),
                "badge": .string(unread), "bw": .double(width), "muted": .bool(account.topics.isMuted(topic)), "ink": .string(mutedInk()),
                "pin": .bool(unread.isEmpty && topic.isPinned), "lock": .bool(unread.isEmpty && topic.isClosed), "selected": .bool(selected == topic.topic)]
    }

    /// `prettyNumber`: 1.2K, 3M.
    static func short(_ count: Int) -> String {
        for (size, name) in [(1_000_000, "M"), (1_000, "K")] where count >= size {
            let tenths = count * 10 / size
            return tenths % 10 == 0 || tenths >= 1000 ? "\(tenths / 10)\(name)" : "\(tenths / 10).\(tenths % 10)\(name)"
        }
        return "\(count)"
    }

    /// The tabs for the header: "All", then the topics, each with its icon, name and badge.
    public func tabs() -> Value {
        let all = strings("Chat.MonoforumUI.AllTab", fallback: "All")
        let topics = topics()
        let first: Value = .record(["key": .string(""), "title": .string(all), "media": .string(""), "badge": .string(""), "bw": .double(0), "muted": .bool(false), "ink": .string(""),
                                    "pin": .bool(false), "lock": .bool(false), "selected": .bool(selected == nil)])
        return .record(["items": .list([first] + topics.map { .record(fields($0)) }), "movable": .int(topics.prefix { $0.isPinned }.count),
                        "selected": .string(selected.map(ForumSidebar.key) ?? "")])
    }
}

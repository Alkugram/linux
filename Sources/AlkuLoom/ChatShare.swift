import AlkuCore
import Foundation
import LoomCore

/// The model of `alkugram.chat.share.loom`, the Mac's forward picker (share.modal.loom with ShareModalLoomLibrary's
/// rows): Saved Messages first, then the chats of the chosen folder that can be written to, filtered by the token
/// field's text; several can be picked (tokens), a comment goes with them, Send forwards.
public final class ChatShare {
    let account: Account
    let avatars: Avatars
    let strings: Strings
    let pane: ChatPaneLibrary

    public private(set) var isOpen = false
    /// The messages forwarded and their chat.
    public private(set) var messageIds: [Int64] = []
    public private(set) var fromChat: Int64 = 0
    public private(set) var query = ""
    /// The picked chats, in the order they were picked.
    public private(set) var picked: [Int64] = []
    /// The folder tab: 0 = All Chats, then the user's folders.
    public private(set) var folder = 0
    var revision = 0
    /// Bumped when the token field's text is cleared by the host.
    var clears = 0
    /// The forward options (ForwardPanelModel): without the senders' names, without the captions (which hides the names
    /// too: TDLib removes captions only from copies).
    public internal(set) var hidesNames = false
    public internal(set) var hidesCaptions = false
    /// Whether any of the messages has a caption.
    public private(set) var hasCaptions = false
    /// The options button was clicked.
    public var onOptions: (() -> Void)?
    /// Called with the document's `sm` record.
    public var onChange: ((Value) -> Void)?
    /// Forwards: the picked chats and the comment (the host sends, or logs in demo mode).
    public var onSend: (([Int64], String) -> Void)?

    init(account: Account, avatars: Avatars, strings: Strings, pane: ChatPaneLibrary) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
        self.pane = pane
    }

    /// A story's first row, "Repost Story"; not picked but done at once.
    private var repost: (() -> Void)?
    private var showsRepost: Bool { repost != nil && query.isEmpty && folder == 0 }

    public func open(_ ids: [Int64], from chatId: Int64, repost: (() -> Void)? = nil) {
        self.repost = repost
        messageIds = ids
        fromChat = chatId
        query = ""
        picked = []
        folder = 0
        hidesNames = false
        hidesCaptions = false
        let set = Set(ids)
        hasCaptions = account.history.messages(chatId).contains { set.contains($0.id) && !$0.caption.isEmpty }
        revision += 1
        isOpen = true
        publish()
    }

    static func linkText(_ link: String, comment: String) -> String {
        let plain = link.removingPercentEncoding ?? link
        return comment.isEmpty ? plain : plain + "\n" + comment
    }

    public func close() {
        guard isOpen else { return }
        isOpen = false
        publish()
    }

    /// The document's `share` events.
    public func handle(_ args: [Value]) {
        let arg = args.count > 1 ? args[1] : .null
        switch args.first?.asString {
        case "close": close()
        case "query": setQuery(arg.asString ?? arg.text)
        case "toggle" where arg.asString == "repost":
            let repost = repost
            close()
            repost?()
        case "toggle", "remove": if let id = Int64(arg.asString ?? arg.text) { toggle(id) }
        case "folder": folder = Int(arg.asDouble ?? 0); publish()
        case "options": onOptions?()
        case "send": send(arg.asString ?? "")
        default: break
        }
    }

    public func setQuery(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != query else { return }
        query = trimmed
        publish()
    }

    /// The options' menu, as the Mac's forward panel words it; the current ones are checked.
    public func optionItems() -> [MenuItem] {
        let one = messageIds.count == 1
        func item(_ id: String, _ key: String, _ fallback: String) -> MenuItem {
            MenuItem(id, "", strings.plural("Chat.Alert.Forward.Action." + key, one ? 1 : messageIds.count).nonEmpty ?? fallback)
        }
        var items = [item("names.show", "Show1", "Show Senders' Names"), item("names.hide", "Hide1", "Hide Senders' Names")]
        if hasCaptions { items += [.separator, item("captions.show", "ShowCaption", "Show Captions"), item("captions.hide", "HideCaption", "Hide Captions")] }
        for index in items.indices where checkedOptions.contains(items[index].id) { items[index].icon = "menu_check_selected" }
        return items
    }
    private var checkedOptions: Set<String> { [hidesNames ? "names.hide" : "names.show", hidesCaptions ? "captions.hide" : "captions.show"] }

    public func setOption(_ id: String) {
        switch id {
        case "names.show": hidesNames = false; hidesCaptions = false
        case "names.hide": hidesNames = true
        case "captions.show": hidesCaptions = false
        case "captions.hide": hidesCaptions = true; hidesNames = true
        default: return
        }
        publish()
    }

    /// Picks or unpicks a chat (a row's checkbox, or a token's ×); a pick clears the search, as the Mac's does.
    public func toggle(_ id: Int64) {
        if let index = picked.firstIndex(of: id) { picked.remove(at: index) } else {
            picked.append(id)
            if !query.isEmpty { query = ""; clears += 1 }
        }
        publish()
    }

    public func send(_ comment: String) {
        guard !picked.isEmpty else { return }
        let targets = picked
        close()
        onSend?(targets, comment)
    }

    var peers: PeerList { PeerList(store: account.store, strings: strings) }
    func title(_ chat: ChatSummary) -> String { peers.title(chat) }

    /// The rows: Saved Messages, then the folder's chats (all known chats when searching) the user can post in.
    func rowIds() -> [Int64] {
        let lists: [ChatListKind]
        if !query.isEmpty {
            lists = [.main, .archive]
        } else if folder > 0, folder <= account.store.folders.count {
            lists = [.folder(account.store.folders[folder - 1].id)]
        } else {
            lists = [.main]
        }
        let me = folder == 0 ? account.store.myId.map { [$0] } ?? [] : []
        let ids = peers.chats(in: lists, first: me, query: query, where: peers.canPost).map(\.id)
        return Array(ids.prefix(200))
    }

    func record() -> Value {
        guard isOpen else { return .record(["open": .bool(false), "rows": .list([]), "tokens": .list([]), "revision": .num(Double(revision))]) }
        let ids = rowIds()
        var rows: [Value] = []
        if showsRepost {
            rows.append(.record([
                "badge": .string(""), "mark": .string(""), "markWidth": .int(0), "leftMark": .string(""), "trust": .string(""), "id": .string("repost"), "avatar": .string("avatar:repost:36"),
                "title": .string(strings("Peer.ReportStory")), "status": .string(strings("Story.RepostToMy")), "statusColor": .string("secondary"), "picked": .bool(false), "separator": .bool(true),
            ]))
        }
        for (index, id) in ids.enumerated() {
            guard let chat = account.store.chats[id] else { continue }
            let isSelf = id == account.store.myId
            let (status, online) = isSelf ? ("", false) : pane.status(chat)
            let marks = PeerMarks(id, account.store)
            rows.append(.record([
                "badge": .string(marks.badge), "mark": .string(marks.mark), "markWidth": .int(marks.width), "leftMark": .string(marks.leftMark),
                "trust": .string(marks.trust.isEmpty ? "" : strings(marks.trust)),
                "id": .string(String(id)), "avatar": .string(avatars.name(for: chat, size: 36)), "title": .string(title(chat)),
                "status": .string(status), "statusColor": .string(online ? "accent" : "secondary"),
                "picked": .bool(picked.contains(id)), "separator": .bool(index + 1 < ids.count),
            ]))
        }
        let tokens: [Value] = picked.compactMap { id in
            account.store.chats[id].map { .record(["id": .string(String(id)), "title": .string(title($0))]) }
        }
        let folders = [strings("ChatList.Filter.AllChats", fallback: "All Chats")] + account.store.folders.map(\.title)
        return .record([
            "open": .bool(true), "rows": .list(rows), "tokens": .list(tokens), "canConfirm": .bool(!picked.isEmpty),
            "folders": .list(folders.map { .string($0) }), "folder": .num(Double(folder)),
            "showFolders": .bool(query.isEmpty && !account.store.folders.isEmpty),
            "empty": .string(strings("RequestJoin.List.SearchEmpty.Header", fallback: "No results")),
            "options": .bool(!messageIds.isEmpty), "optionsOn": .bool(hidesNames || hidesCaptions),
            "note": .string(hidesCaptions ? strings.plural("Chat.Alert.Forward.Action.HideCaption", messageIds.count)
                : hidesNames ? strings.plural("Chat.Alert.Forward.Action.Hide1", messageIds.count) : ""),
            "revision": .num(Double(revision)), "clear": .num(Double(clears)),
        ])
    }

    func publish() { onChange?(record()) }

    /// The titles of the rows shown (for the command line's checks).
    public var rowTitles: [String] { rowIds().compactMap { account.store.chats[$0].map(title) } }
}

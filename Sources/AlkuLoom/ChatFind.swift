import AlkuCore
import Foundation
import LoomCore
import LoomUICore
import TDClient

/// The open chat's search (ChatSearchController): the query, who wrote the messages, what was found so far and which
/// result the history shows. Results are newest first; "previous" goes to older ones.
public struct ChatFind {
    public struct Member: Equatable {
        /// A user's id, or a chat's (negative).
        public var id: Int64
        public var name: String
        var avatar: String
        var username: String
        var sender: [String: Any] {
            id < 0 ? ["@type": "messageSenderChat", "chat_id": id] : ["@type": "messageSenderUser", "user_id": id]
        }
    }

    public var query = ""
    public internal(set) var results: [HistoryMessage] = []
    public internal(set) var total = 0
    /// The shown result's index in `results`; -1 when there is none.
    public internal(set) var selected = -1
    public internal(set) var loading = false
    /// `from:` is in the field and a member has not been picked yet: the query looks for members.
    public internal(set) var choosesSender = false
    public internal(set) var sender: Member?
    /// A tag of Saved Messages, picked in the row under the field: only messages that carry it are found.
    public internal(set) var tag: Tag?
    public struct Tag: Equatable {
        /// `MessageReactions`' key.
        public var key: String
        public var label: String
        public init(key: String, label: String) { self.key = key; self.label = label }
    }
    var members: [Member] = []
    public var hasMembers: Bool { !members.isEmpty }
    /// Where the next page starts; 0 at the end.
    var next: Int64 = 0
    /// The list under the field is up: while typing, until a result was gone to.
    var showsList = false
    /// Step to the next older result once its page has arrived.
    var stepsWhenLoaded = false

    var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canGoOlder: Bool { !results.isEmpty && (selected < results.count - 1 || next != 0) }
    var canGoNewer: Bool { selected > 0 }
}

extension ChatPaneLibrary {
    public func openSearch() {
        guard chatId != nil else { return }
        if search == nil { search = ChatFind() }
        publishSearch(layout: true)
        onSearchOpen?()
    }

    public func closeSearch() {
        let tagged = search?.tag != nil
        search = nil
        if tagged { onSearchTag?(nil) }
        searchGeneration += 1
        searchField?("")
        publishSearch(layout: true)
    }

    /// Only groups have members to search by (ChatSearchController.fromAbility).
    public var searchesBySender: Bool {
        guard let type = chatId.flatMap({ account.store.chats[$0] })?.raw.object("type") else { return false }
        return type.type == "chatTypeBasicGroup" || type.type == "chatTypeSupergroup" && !type.bool("is_channel")
    }

    private var searchTarget: (chat: Int64, topic: [String: Any]?)? { searchPlace?() ?? chatId.map { ($0, nil) } }

    /// The field's text changed.
    public func setSearchQuery(_ query: String) {
        guard chatId != nil, var state = search, query != state.query || state.results.isEmpty else { return }
        searchGeneration += 1
        let token = strings("Chat.SearchFrom", fallback: "from:")
        if query.lowercased() == token.lowercased(), state.sender == nil, !state.choosesSender, searchesBySender { chooseSender(); return }
        state.query = query
        state.results = []
        state.total = 0
        state.selected = -1
        state.next = 0
        state.stepsWhenLoaded = false
        state.showsList = true
        if state.trimmed.isEmpty { state.members = [] }
        state.loading = !state.choosesSender && (!state.trimmed.isEmpty || state.sender != nil || state.tag != nil)
        search = state
        publishSearch(layout: true)
        let generation = searchGeneration
        Task { @MainActor [weak self] in
            // The Mac waits 0.3 s, so typing does not send a request per letter.
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, generation == self.searchGeneration, let state = self.search else { return }
            if state.choosesSender || (state.sender == nil && !state.trimmed.isEmpty && self.searchesBySender) { self.loadMembers(generation) }
            if state.loading { await self.loadFound(generation) }
        }
    }

    /// A tag was picked, or let go: what is typed stays, and is looked for among its messages (selectSearchTag).
    public func setSearchTag(_ tag: ChatFind.Tag?) {
        guard var state = search, state.tag != tag else { return }
        searchGeneration += 1
        state.tag = tag
        state.results = []
        // The history turns to the tag's messages, which would end the search.
        search = state
        onSearchTag?(tag)
        search = state
        setSearchQuery(state.query)
        publishSearch(layout: true)
        onSearchOpen?()
    }

    /// The person button and a typed "from:": the field looks for a member now.
    public func chooseSender() {
        guard searchesBySender, search != nil else { return }
        searchGeneration += 1
        search = ChatFind()
        search?.choosesSender = true
        search?.showsList = true
        searchField?("")
        publishSearch(layout: true)
        onSearchOpen?()
        loadMembers(searchGeneration)
    }

    /// Everything one member wrote ("Search Messages" of the menu on their photo; the Mac's searchPeerMessages).
    public func search(from sender: TDObject) {
        guard searchesBySender, let member = member(sender) else { return }
        if search == nil { openSearch() }
        searchGeneration += 1
        search = ChatFind()
        search?.sender = member
        searchField?("")
        setSearchQuery("")
        onSearchOpen?()
    }

    func pickSender(_ id: Int64) {
        guard let member = search?.members.first(where: { $0.id == id }) else { return }
        search = ChatFind()
        search?.sender = member
        searchField?("")
        // An empty query finds everything the member wrote.
        setSearchQuery("")
        onSearchOpen?()
    }

    /// Backspace in an empty field, or Escape: the member, then `from:`, then the search itself goes. False: nothing to take away.
    @discardableResult
    public func unwindSearch(closing: Bool) -> Bool {
        guard let state = search else { return false }
        if state.tag != nil { setSearchTag(nil); return true }
        if state.sender != nil { chooseSender(); return true }
        if state.choosesSender { searchGeneration += 1; search = ChatFind(); searchField?(""); publishSearch(layout: true); return true }
        if closing { closeSearch(); return true }
        return false
    }

    private func loadMembers(_ generation: Int) {
        guard let target = chatId, let state = search else { return }
        let request = TDObject("searchChatMembers", ["chat_id": target, "query": state.trimmed, "limit": state.choosesSender ? 50 : 5])
        Task { @MainActor [weak self] in
            guard let self else { return }
            let found = try? await self.account.client.request(request)
            guard generation == self.searchGeneration, self.search != nil else { return }
            self.search?.members = (found?.objects("members") ?? []).compactMap { $0.object("member_id").flatMap(self.member) }
            self.publishSearch(layout: true)
        }
    }

    private func member(_ sender: TDObject) -> ChatFind.Member? {
        if let id = sender.int("user_id"), let user = account.store.users[id] {
            return .init(id: id, name: user.name, avatar: avatars.name(forUser: user, id: id, size: 30), username: user.username ?? "")
        }
        if let id = sender.int("chat_id"), let chat = account.store.chats[id] {
            return .init(id: id, name: chat.title, avatar: avatars.name(for: chat, size: 30), username: "")
        }
        return nil
    }

    /// Asks for the first or the next page (`searchChatMessages`, a read). The first result is shown at once.
    @MainActor private func loadFound(_ generation: Int) async {
        guard let state = search, let target = searchTarget else { return }
        let first = state.results.isEmpty
        let page: (messages: [TDObject], total: Int, next: Int64)
        if let tag = state.tag {
            page = await account.searchSaved(tag: MessageReactions.type(tag.key), query: state.trimmed, from: state.next)
        } else {
            page = await account.searchChat(target.chat, query: state.trimmed, sender: state.sender?.sender, topic: target.topic, from: state.next)
        }
        guard generation == searchGeneration, search != nil else { return }
        let known = Set(state.results.map(\.id))
        let messages = page.messages.map(HistoryMessage.init).filter { !known.contains($0.id) }
        search?.results += messages
        search?.total = max(page.total, state.results.count + messages.count)
        search?.next = messages.isEmpty ? 0 : page.next
        search?.loading = false
        if first, let message = messages.first {
            search?.selected = 0
            onReveal?(message.id)
        }
        let steps = search?.stepsWhenLoaded == true
        search?.stepsWhenLoaded = false
        publishSearch(layout: true)
        if steps, !messages.isEmpty { stepFound(1) }
    }

    /// Goes to the next older (1) or newer (-1) result.
    public func stepFound(_ delta: Int) {
        guard var state = search, !state.results.isEmpty else { return }
        let index = state.selected + delta
        state.showsList = false
        guard index >= 0 else { search = state; publishSearch(layout: true); return }
        if index >= state.results.count {
            guard state.next != 0 else { return }
            state.stepsWhenLoaded = true
            search = state
            loadMoreFound()
            return
        }
        state.selected = index
        search = state
        publishSearch(layout: true)
        onReveal?(state.results[index].id)
        // The next page is asked for a little before it is needed.
        if index >= state.results.count - 5 { loadMoreFound() }
    }

    func loadMoreFound() {
        guard let state = search, !state.loading, state.next != 0 else { return }
        search?.loading = true
        let generation = searchGeneration
        Task { @MainActor [weak self] in await self?.loadFound(generation) }
    }

    func pickFound(_ id: Int64) {
        guard let index = search?.results.firstIndex(where: { $0.id == id }) else { return }
        search?.selected = index
        search?.showsList = false
        publishSearch(layout: true)
        onReveal?(id)
    }

    /// `chatPane.find`.
    public func find(_ action: String, _ value: String) {
        switch action {
        case "previous": stepFound(1)
        case "next": stepFound(-1)
        case "from": chooseSender()
        case "calendar": onSearchCalendar?()
        case "cancel": closeSearch()
        case "member": if let id = Int64(value) { pickSender(id) }
        default: break
        }
    }

    // MARK: - The document's record

    func publishSearch(layout: Bool = false) {
        if layout { update(); onLayout?() }
        let value = searchRecord()
        for emit in searchEmitters.values { emit(value) }
    }

    /// Rows in the list under the field.
    private var listRows: (members: [ChatFind.Member], results: [HistoryMessage]) {
        guard let search, search.showsList else { return ([], []) }
        if search.choosesSender { return (search.members, []) }
        return (search.sender == nil && !search.trimmed.isEmpty ? search.members : [], search.results)
    }

    /// The list under the search row: up to six rows of 44, with 6 above it and 12 below for its shadow.
    var findListHeight: Double {
        let rows = listRows
        let count = min(6, rows.members.count + rows.results.count)
        return count == 0 ? 0 : Double(count) * 44 + 18
    }

    func searchRecord() -> Value {
        guard let search else {
            return .record(["on": .bool(false), "fieldW": .int(0), "lead": .int(34), "countW": .int(0), "count": .string(""), "buttons": .list([]), "tokens": .list([]), "rows": .list([]), "listH": .int(0), "ph": .string("")])
        }
        let width = panelLayout()?.width("search") ?? panels.width - 24
        let choosing = search.choosesSender || search.sender != nil
        // ChatSearchController: the from and calendar buttons go while a member is searched by.
        var trailing = ["next"]
        if searchesBySender, !choosing { trailing.append("from") }
        if !choosing { trailing.append("calendar") }
        trailing.append("cancel")
        let hasCount = !search.results.isEmpty || (!search.loading && !search.choosesSender && (!search.trimmed.isEmpty || search.sender != nil || search.tag != nil))
        func count(_ index: Int) -> String {
            strings("Chat.SearchCount", fallback: "%d of %d").replacingFirst("%d", with: "\(index)").replacingFirst("%d", with: "\(search.total)")
        }
        let text = !hasCount ? "" : search.results.isEmpty ? strings("News.SearchController.NoResults", fallback: "No Results") : count(search.selected + 1)
        var countWidth = hasCount ? Double(max(Self.width(text, Self.findFont), Self.width(search.results.isEmpty ? text : count(search.total), Self.findFont))) : 0
        let accessories = Double(trailing.count + 1) * 38
        if width - 16 - accessories - countWidth - 8 < 160 { countWidth = 0 }
        let field = max(60, width - 16 - accessories - (countWidth > 0 ? countWidth + 8 : 0))
        var x = 5 + field + 8
        var buttons: [Value] = []
        func button(_ id: String, _ icon: String, _ enabled: Bool, _ key: String, _ label: String) {
            buttons.append(.record(["id": .string(id), "icon": .string(icon + (enabled ? "" : "Disabled")), "enabled": .bool(enabled), "x": .double(x), "label": .string(strings(key, fallback: label))]))
            x += 38
        }
        button("previous", "icon.chatFindPrevious", search.canGoOlder, "VoiceOver.Common.Previous", "Previous")
        let countX = x
        if countWidth > 0 { x += countWidth + 8 }
        for id in trailing {
            switch id {
            case "next": button(id, "icon.chatFindNext", search.canGoNewer, "VoiceOver.Common.Next", "Next")
            case "from": button(id, "icon.chatFindFrom", true, "VoiceOver.Chat.SearchByMember", "Search by member")
            case "calendar": button(id, "icon.chatFindCalendar", true, "VoiceOver.Common.Calendar", "Calendar")
            default: button(id, "icon.chatFindCancel", true, "VoiceOver.Common.Cancel", "Cancel")
            }
        }
        var lead = 28.0
        var tokens: [Value] = []
        if choosing {
            let from = strings("Chat.SearchFrom", fallback: "from:")
            let fromWidth = Double(Self.width(from, Self.findFont)) + 1
            tokens.append(.record(["kind": .string("from"), "text": .string(from), "x": .double(lead + 2), "w": .double(fromWidth)]))
            lead += fromWidth + 6
            if let sender = search.sender {
                let nameWidth = min(max(40, field - lead - 60), Double(Self.width(sender.name, Self.findFont)) + 1)
                tokens.append(.record(["kind": .string("peer"), "text": .string(sender.name), "x": .double(lead), "w": .double(nameWidth)]))
                lead += nameWidth + 4
            }
        }
        if let tag = search.tag {
            // HeaderSearchToken "tag" (ChatSearchView.tagTokenSize): the emoji, 14, 5 in, on a label of the accent.
            let w = 36.0
            tokens.append(.record(["kind": .string("tag"), "text": .string(tag.label), "media": .string("chat-reaction-emoji:" + tag.key), "x": .double(lead + 2), "w": .double(w),
                                   "bg": .string("tagShape:searchTag:36x20:accent")]))
            lead += w + 8
        }
        let list = listRows
        let rows = list.members.map { member -> Value in
            .record(["kind": .string("member"), "id": .string("\(member.id)"), "message": .int(0), "avatar": .string(member.avatar), "name": .string(member.name),
                     "text": .string(member.username.isEmpty ? "" : "@" + member.username), "date": .string(""), "selected": .bool(false)])
        } + list.results.prefix(200).enumerated().map { index, message -> Value in
            let text = message.text.isEmpty ? message.contentType.replacingOccurrences(of: "message", with: "") : message.text
            return .record([
                "kind": .string("message"), "id": .string("m\(message.id)"), "message": .double(Double(message.id)), "avatar": .string(avatar(of: message)),
                "name": .string(senderName(message)), "text": .string(String(text.replacingOccurrences(of: "\n", with: " ").prefix(200))),
                "date": .string(ChatListLibrary.formatDate(message.date, now: Date())), "selected": .bool(index == search.selected),
            ])
        }
        return .record([
            "on": .bool(true), "fieldW": .double(field), "lead": .double(lead), "countW": .double(countWidth), "countX": .double(countX), "count": .string(text),
            "buttons": .list(buttons), "tokens": .list(tokens), "rows": .list(rows), "listH": .double(findListHeight),
            "ph": .string(choosing || search.tag != nil ? "" : strings("SearchField.Search", fallback: "Search")),
        ])
    }

    static let findFont = LoomShapedFont.systemFont(ofSize: 13)

    private func avatar(of message: HistoryMessage) -> String {
        if let id = message.senderUserId ?? (message.isOutgoing && message.channelPost != true ? account.store.myId : nil) {
            return avatars.name(forUser: account.store.users[id], id: id, size: 30)
        }
        return (message.senderChatId ?? chatId).flatMap { account.store.chats[$0] }.map { avatars.name(for: $0, size: 30) } ?? ""
    }
}

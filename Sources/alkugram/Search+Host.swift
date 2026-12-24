import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The list's search with its tabs, the quick switcher (Ctrl+K), and the open chat's search and calendar (branch
/// mac6-search). Command line, for shots:
///   --search <text> [--search-tab <id>] [--search-source <id>] [--search-more] [--search-open <row>]   the list's search ("" opens it with no text)
///   --search-tag <#tag> [--search-tab <id>]    a hashtag clicked in the open chat (demo mode: #linux)
///   --quick-switcher <text>                    the quick switcher; --quick-pick opens its first row
///   --chat-search <text> [--chat-search-from <user id>] [--chat-search-steps <n>]   n older results (negative: newer)
///   --keys <key,key…>                          demo mode: presses keys (ctrl+k, down, return, escape, or a word to type); click:x:y clicks there
///   --calendar [--jump-date <yyyy-mm-dd>]      the calendar; the date jumps there as Done does
func installSearch(_ app: AppContext, search: ChatSearch, results: LoomView, top: LoomView, header: LoomView) {
    let host = SearchHost(app, search: search, results: results, top: top, header: header)
    searchHost = host
    host.install()
    host.runOptions()
}
private(set) var searchHost: SearchHost?

final class SearchHost {
    private let app: AppContext
    private let search: ChatSearch
    private let results: LoomView
    private let top: LoomView
    private let header: LoomView
    private let tabs: LoomView
    private let switcher: QuickSwitcher
    private var highlighted = ""
    /// Advertisements among the results (Sponsored+Host.swift).
    var onAdMenu: ((SponsoredChat) -> Void)?
    var onAdOpened: ((SponsoredChat) -> Void)?
    private var strings: Strings { app.strings }

    init(_ app: AppContext, search: ChatSearch, results: LoomView, top: LoomView, header: LoomView) {
        self.app = app
        self.search = search
        self.results = results
        self.top = top
        self.header = header
        switcher = QuickSwitcher(account: app.account, avatars: app.avatars, strings: app.strings)
        do { tabs = try app.makeView("chatlist.search-tabs", libraries: Screens.declarations([])) } catch { fatalError("chatlist.search-tabs.loom: \(error)") }
    }

    // MARK: - The list's search

    func install() {
        if let demo = app.demo { DemoSearch.install(demo, account: app.account) }
        // Telegram's own recent searches change only in a real session's window, never in a shot.
        search.recordsRecents = app.demo == nil && shot == nil
        app.shell.searchTabs = tabs
        results.runtime.set("viewportHeight", .num(Double(app.shell.bounds.height) - 120))
        search.width = Double(app.shell.listWidth)
        search.onRows = { [weak self] rows in
            self?.results.runtime.set("results", rows)
        }
        search.onState = { [weak self] in self?.showState() }
        showState()
        tabs.onEmit = { [weak self] name, args in
            if name == "selectTab", let tab = args.first.flatMap({ SearchTab(rawValue: $0.text) }) { self?.select(tab) }
        }
        results.onEmit = { [weak self] name, args in self?.emitted(name, args) }
        let scroll = results.onScroll
        results.onScroll = { [weak self] element in
            scroll?(element)
            if element.maxScrollOffset - element.scrollOffset.y < 600 { self?.search.loadMore() }
        }
        let topEmit = top.onEmit
        top.onEmit = { [weak self] name, args in
            topEmit?(name, args)
            if name == "searchFocus" { self?.focused(args.first?.isTruthy == true) }
            if name == "query" { self?.highlight("") }
        }
        app.onTheme { [weak self] _ in self?.showState() }
        let onLayout = app.pane.onLayout
        app.pane.onLayout = { [weak self] in
            onLayout?()
            if let self, let chat = self.app.pane.chatId { self.switcher.note(chat) }
        }
        installKeys()
        installChatSearch()
    }

    private func showState() {
        app.shell.searching = search.isActive
        tabs.runtime.set("tabs", search.tabRecords())
        tabs.runtime.set("selected", .string(search.tab.rawValue))
    }

    private func select(_ tab: SearchTab) {
        highlight("")
        results.setScrollPosition(LoomView.LoomScrollPosition(key: .null, offset: 0))
        results.setScrollPosition(nil)
        search.select(tab)
    }

    private func focused(_ on: Bool) {
        if on { search.activate(); return }
        // A click elsewhere ends an empty search, as on the Mac; one on its own rows and tabs keeps the field.
        app.after(0.25) { [weak self] in
            guard let self, self.search.isActive, self.search.query.isEmpty, self.top.focusedFieldId != "search", !self.app.modals.isOpen, !self.app.menu.isOpen else { return }
            self.search.close()
        }
    }

    private func highlight(_ id: String) {
        highlighted = id
        results.runtime.set("highlighted", .string(id))
    }

    /// Where the pointer pressed, for the menu.
    private var menuPoint: CGPoint? { results.menuEvent.map { app.shell.convert($0.locationInWindow, from: nil) } }

    private func emitted(_ name: String, _ args: [Value]) {
        let id = args.first?.text ?? ""
        switch name {
        case "open": open(id)
        case "popular": if args.count > 2 { open(args[2].text) }
        case "control": if let target = ChatSearch.target(id) { search.removeRecent(target.chat) }
        case "ad": if let target = ChatSearch.target(id), let ad = search.ad(target.chat) { onAdMenu?(ad) }
        case "approve": search.approvePosts()
        case "separator":
            switch id {
            case "sep.messages" where search.isTag && search.tab != .chats:
                if let room = search.roomOfTag() { MainActor.assumeIsolated { roomHost?.open(room) } }
            case "sep.messages":
                let items = SearchSource.allCases.map { MenuItem($0.rawValue, $0.title.key, $0.title.text) }
                app.showMenu(items, at: menuPoint ?? sourceButton) { [weak self] in if let source = SearchSource(rawValue: $0) { self?.search.setSource(source) } }
            case "sep.recent":
                app.after(0) { [weak self] in
                    guard let self else { return }
                    let text = self.strings("Search.Confirm.ClearHistory", fallback: "Do you want to clear your search history?")
                    if await self.app.modals.confirm(text: text) { self.search.clearRecents() }
                }
            default: search.toggleMore(id)
            }
        case "popularMenu":
            guard args.count > 2, let target = ChatSearch.target(args[2].text), target.chat != app.account.store.myId else { return }
            app.showMenu([MenuItem("delete", "Search.Popular.Delete", "Delete", destructive: true)], at: menuPoint) { [weak self] _ in self?.search.removeTop(target.chat) }
        case "menu":
            guard search.query.isEmpty, search.tab == .chats, let target = ChatSearch.target(id), target.message == nil else { return }
            app.showMenu([MenuItem("remove", "Search.RemoveFromRecent", "Remove From Recent")], at: menuPoint) { [weak self] _ in self?.search.removeRecent(target.chat) }
        default: break
        }
    }

    /// Under the "messages" header's right end, when no click says where.
    private var sourceButton: CGPoint? {
        guard let element = results.element(id: "sep.messages") else { return nil }
        let rect = results.rect(of: element)
        return results.convert(CGPoint(x: rect.maxX - 160, y: rect.maxY), to: app.shell)
    }

    private func open(_ key: String) {
        guard let target = ChatSearch.target(key) else { return }
        results.runtime.set("selected", .string(key))
        if target.message == nil, let ad = search.ad(target.chat) { onAdOpened?(ad) }
        if let message = target.message { openMessage(target.chat, message); return }
        let empty = search.query.isEmpty
        app.after(0) { [weak self] in
            // A mini app's bot may have no chat yet.
            guard let self, let chat = await self.app.pickers.chat(for: target.chat) else { return }
            self.app.openChat(chat)
            self.search.opened(chat)
            if empty { self.search.close(); self.app.window.makeFirstResponder(nil) }
        }
    }

    /// Shows a chat and goes to one of its messages once its newest ones are asked for.
    func openMessage(_ chat: Int64, _ message: Int64, over: Bool = navigator.opensOver) {
        // In the open chat, or in its shown topic when the message is there; else the whole chat opens.
        if app.pane.chatId == chat, topics.pager?.ids.contains(message) ?? true { app.revealMessage(message); return }
        alkugram.openChat(chat, over: over)
        app.after(app.demo == nil ? 0.8 : 0.3) { [weak self] in
            if self?.app.pane.chatId == chat { self?.app.revealMessage(message) }
        }
    }

    /// A hashtag clicked in a chat: the list's search with that chat's messages, the user's and public posts in tabs.
    /// "#news@channel" is of that channel.
    func openTag(_ tag: String, chat: Int64?) {
        let parts = tag.split(separator: "@", maxSplits: 1).map(String.init)
        app.after(0) { [weak self] in
            guard let self else { return }
            var chat = chat
            if parts.count == 2, let found = try? await self.app.account.client.request(TDObject("searchPublicChat", ["username": parts[1]])), found.type == "chat" { chat = found.int("id") }
            self.app.openTab("chats")
            self.search.searchTag(parts.first ?? tag, chat: chat)
            self.top.runtime.set("query", .string(self.search.query))
        }
    }

    // MARK: - Keys

    private func installKeys() {
        app.onKey { [weak self] event in
            guard let self else { return false }
            let mods = event.modifierFlags.intersection([.control, .command, .option, .shift])
            let letter = event.charactersIgnoringModifiers?.lowercased()
            if mods == .control || mods == .command, letter == "k" { self.openSwitcher(); return true }
            if mods == .control || mods == .command, letter == "f" {
                if self.app.pane.chatId != nil, !self.app.shell.chatIsCovered { self.openChatSearch() } else { self.focusSearch() }
                return true
            }
            if self.chatSearchKey(event) { return true }
            return self.listKey(event)
        }
        // The quick switcher moves with the arrows, the calendar turns its months: the other modals' fields keep them.
        let before = app.window.onKey
        app.window.onKey = { [weak self] event in
            if let modal = self?.app.modals.top, let name = Self.modalKey(event, modal.document), modal.view.handleTaking("key", [.string(name), .list([])]) { return true }
            return before?(event) ?? false
        }
    }

    static func modalKey(_ event: LoomInputEvent, _ document: String) -> String? {
        let mods = event.modifierFlags.intersection([.control, .command, .option])
        switch (document, Int(event.keyCode)) {
        case ("quick.switcher", 125): return "down"
        case ("quick.switcher", 126): return "up"
        case ("quick.switcher", 48): return "tab"
        case ("calendar.search", 123): return "left"
        case ("calendar.search", 124): return "right"
        case ("quick.switcher", _):
            guard mods == .control || mods == .command, let digit = event.charactersIgnoringModifiers.flatMap(Int.init), (1...9).contains(digit) else { return nil }
            return "cmd\(digit)"
        default: return nil
        }
    }

    func focusSearch() {
        guard !app.shell.isCompact else { return } // MainRouting.focusSearch
        app.openTab("chats")
        top.focusField(id: "search")
        search.activate()
    }

    private func listKey(_ event: LoomInputEvent) -> Bool {
        // Escape is main.swift's: whatever lies over the window takes it first.
        guard search.isActive, top.focusedFieldId == "search", !app.menu.isOpen else { return false }
        switch Int(event.keyCode) {
        case 125, 126:
            let ids = search.openable
            guard !ids.isEmpty else { return true }
            let down = event.keyCode == 125
            let next = ids.firstIndex(of: highlighted).map { $0 + (down ? 1 : -1) } ?? (down ? 0 : ids.count - 1)
            highlight(ids[(next + ids.count) % ids.count])
            reveal(highlighted)
            return true
        case 36, 76:
            guard let id = search.openable.contains(highlighted) ? highlighted : search.openable.first else { return false }
            open(id)
            return true
        default: return false
        }
    }

    /// Scrolls the results so that a row shows whole.
    private func reveal(_ id: String) {
        guard let element = results.element(id: id) else { return }
        let rect = results.rect(of: element), height = results.bounds.height
        if rect.minY < 0 || rect.maxY > height - 70 {
            results.setScrollPosition(LoomView.LoomScrollPosition(key: .string(id), offset: rect.minY < 0 ? 0 : height - 70 - rect.height))
            results.setScrollPosition(nil)
        }
    }

    // MARK: - The quick switcher

    /// Which texts the switcher may not ask the server about (HiddenChats+Host).
    func gateSwitcher(_ gate: @escaping (String, @escaping (Bool) -> Void) -> Void) { switcher.gate = gate }

    func openSwitcher(_ text: String = "") {
        switcher.onOpen = { [weak self] in self?.app.openChat($0) }
        switcher.onOpenTopic = { [weak self] chat, topic in if let self { openInTopic(self.app, chat, message: nil, topic: .forum(Int(topic))) } }
        let modal = app.modals.open("quick.switcher", state: text.isEmpty ? [:] : ["query": .string(text)], libraries: ["quickSwitcher"], implement: switcher.install) { _ in }
        modal?.view.focusField(id: "search")
    }

    // MARK: - The open chat's search and calendar


    private func installChatSearch() {
        app.pane.searchField = { [weak self] text in
            // After the field's own change is over ("from:" typed), or it would keep the old text.
            self?.app.after(0) {
                guard let header = self?.header else { return }
                // The field drew "" before the token was typed, and Loom gives it only a text that differs from the one drawn last.
                _ = header.handle("fieldText", [.string(text + " ")])
                _ = header.handle("fieldText", [.string(text)])
                LoomTransaction.flush()
            }
        }
        app.pane.searchPlace = { [weak self] in
            self?.app.history.thread.flatMap { $0.scheduled ? nil : ($0.chatId, $0.topic.td) }
        }
        app.pane.onSearchOpen = { [weak self] in
            // After the click that opened it, which gives the focus to the view under the pointer.
            self?.app.after(0) {
                LoomTransaction.flush()
                self?.header.focusField(id: "chat.search.field")
            }
        }
        app.pane.onSearchCalendar = { [weak self] in self?.openCalendar() }
    }

    private func openChatSearch() {
        app.pane.openSearch()
    }

    private func chatSearchKey(_ event: LoomInputEvent) -> Bool {
        guard app.pane.search != nil, !app.menu.isOpen, header.focusedFieldId == "chat.search.field" else { return false }
        switch Int(event.keyCode) {
        case 53: return app.pane.unwindSearch(closing: true)
        case 51: return app.pane.search?.query.isEmpty == true && app.pane.unwindSearch(closing: false)
        // Return goes to the next older result, with Shift to the newer one, and so do the arrows.
        case 36, 76: app.pane.stepFound(event.modifierFlags.contains(.shift) ? -1 : 1); return true
        case 126: app.pane.stepFound(1); return true
        case 125: app.pane.stepFound(-1); return true
        default: return false
        }
    }

    lazy var chatCalendar: ChatCalendar = {
        let days = ChatCalendar(account: app.account, strings: app.strings)
        days.picture = { [weak self] in self?.app.history.image($0) }
        days.thumbnail = { [weak self] in self?.app.history.visualThumbnail($0, key: $1) }
        days.describe = { [weak self] id in self?.app.account.store.chats[id].map { chatMenu.describe($0) } }
        return days
    }()

    /// The Mac's calendar.modal.loom, from the search bar and a day's title in the history (`day`).
    func openCalendar(_ day: Date? = nil) {
        guard let chat = app.pane.chatId else { return }
        // The day of the message at the top, or of the result shown.
        let found = app.pane.search.flatMap { $0.results.indices.contains($0.selected) ? $0.results[$0.selected].date : nil }
        let current = day ?? Date(timeIntervalSince1970: Double(found ?? app.account.history.messages(chat).last?.date ?? Int(Date().timeIntervalSince1970)))
        let own = app.history.thread == nil && !HistoryStore.isSecret(chat) ? chat : nil
        app.modals.open("calendar.modal", state: chatCalendar.open(own, current: current, scale: Double(app.window.backingScaleFactor)), libraries: ["calendarModal"],
                        implement: chatCalendar.install) { [weak self] value in
            if let day = value?.asDouble { self?.jump(to: Date(timeIntervalSince1970: day)) }
        }
    }

    /// Goes to the first message of a day (or the next day that has one).
    func jump(to day: Date) {
        guard let chat = app.history.chatId else { return }
        app.after(0) { [weak self] in
            guard let self, let message = await self.app.account.message(from: day, in: chat), self.app.history.chatId == chat else { return }
            self.app.revealMessage(message)
        }
    }

    // MARK: - Command line

    func runOptions() {
        let start = app.demo == nil ? 6.0 : 0.3
        if let text = app.option("--search") {
            let tab = app.option("--search-tab").flatMap(SearchTab.init), source = app.option("--search-source").flatMap(SearchSource.init)
            let more = app.flag("--search-more"), key = app.option("--search-open")
            app.after(start) { [self] in
                search.activate()
                if let tab { search.select(tab) }
                if !text.isEmpty { setSearch(text) }
                if let source { search.setSource(source) }
                if more { app.after(app.demo == nil ? 4 : 0.8) { [self] in search.loadMore() } }
                if let key { app.after(1.2) { [self] in open(key) } }
            }
        }
        if let tag = app.option("--search-tag") {
            let tab = app.option("--search-tab").flatMap(SearchTab.init)
            app.after(start + 0.7) { [self] in
                openTag(tag, chat: app.pane.chatId)
                if let tab { app.after(0.8) { [self] in select(tab) } }
            }
        }
        if let text = app.option("--quick-switcher") {
            let picks = app.flag("--quick-pick")
            app.after(start) { [self] in
                openSwitcher(text)
                if picks { app.after(0.8) { [self] in _ = app.modals.key(36) } }
            }
        }
        if app.flag("--calendar") { app.after(start + 0.5) { [self] in openCalendar() } }
        if let sender = app.option("--chat-search-from").flatMap(Int64.init) {
            app.after(start + 1.2) { [self] in
                app.pane.openSearch()
                app.pane.chooseSender()
                await wait { self.app.pane.search?.hasMembers == true }
                if sender != 0 { app.pane.find("member", "\(sender)") }
            }
        }
        if let steps = app.option("--chat-search-steps").flatMap(Int.init) {
            app.after(start + 1) { [self] in
                for _ in 0..<abs(steps) {
                    await wait { self.app.pane.search.map { !$0.results.isEmpty && !$0.loading } == true }
                    app.pane.stepFound(steps > 0 ? 1 : -1)
                    await wait { self.app.pane.search?.loading != true }
                    if let state = app.pane.search { print("alkugram: chat search at \(state.selected + 1) of \(state.total), \(state.results.count) loaded") }
                }
            }
        }
        if app.demo != nil, let keys = app.option("--keys") {
            app.after(start + 1) { [self] in
                for key in keys.split(separator: ",").map(String.init) {
                    press(key)
                    LoomTransaction.flush()
                    try? await Task.sleep(nanoseconds: 700_000_000)
                }
                print("alkugram: keys pressed: chat \(app.pane.chatId ?? 0), modal \(app.modals.top?.document ?? "none"), list search \(search.isActive), chat search \(app.pane.search?.query ?? "off")")
            }
        }
        if let text = app.option("--jump-date") {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            if let day = formatter.date(from: text) { app.after(start + 1) { [self] in jump(to: day) } }
        }
    }

    /// Sends a key or a click to the window as the display would.
    private func press(_ name: String) {
        let codes: [String: UInt16] = ["return": 36, "tab": 48, "backspace": 51, "escape": 53, "left": 123, "right": 124, "down": 125, "up": 126]
        func send(_ code: UInt16, _ text: String, _ mods: LoomInputEvent.ModifierFlags = []) {
            app.window.sendEvent(LoomInputEvent(type: .keyDown, locationInWindow: .zero, timestamp: ProcessInfo.processInfo.systemUptime, window: app.window,
                                                modifierFlags: mods, keyCode: code, characters: text, charactersIgnoringModifiers: text))
        }
        if name == "wait" { return }
        // "click:x:y", "rclick:x:y" (the right button) and "wheel:x:y:points" (up when positive).
        let at = name.split(separator: ":").dropFirst().compactMap { Double($0) }
        if name.hasPrefix("wheel:"), at.count == 3 {
            let place = app.shell.convert(CGPoint(x: at[0], y: at[1]), to: nil)
            app.window.sendEvent(LoomInputEvent(type: .scrollWheel, locationInWindow: place, timestamp: ProcessInfo.processInfo.systemUptime, window: app.window, scrollingDeltaY: at[2]))
            return
        }
        if name.hasPrefix("rclick:"), at.count == 2 {
            let place = app.shell.convert(CGPoint(x: at[0], y: at[1]), to: nil)
            app.window.sendEvent(LoomInputEvent(type: .rightMouseDown, locationInWindow: place, timestamp: ProcessInfo.processInfo.systemUptime, window: app.window))
            return
        }
        if name.hasPrefix("click:") {
            guard at.count == 2 else { return }
            let place = app.shell.convert(CGPoint(x: at[0], y: at[1]), to: nil)
            for type in [LoomInputEvent.EventType.leftMouseDown, .leftMouseUp] {
                app.window.sendEvent(LoomInputEvent(type: type, locationInWindow: place, timestamp: ProcessInfo.processInfo.systemUptime, window: app.window))
            }
            return
        }
        if let code = codes[name] { send(code, ["return": "\r", "tab": "\t", "backspace": "\u{7f}"][name] ?? "") }
        else if name.hasPrefix("ctrl+") { send(0, String(name.dropFirst(5)), .control) }
        else { for letter in name { send(0, String(letter)) } }
    }

    /// Waits for `done`, 10 seconds at most.
    @MainActor
    private func wait(_ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(nanoseconds: 50_000_000) }
    }
}

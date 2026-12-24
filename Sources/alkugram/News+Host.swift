import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

var newsHost: NewsHost?

/// Telegram's News: the feed's tab in the list's column, and the reader over the chat's while both are there.
///   --tab news [--news-tab 0|1] [--news-mode compact|expanded]
///   --news-settings main|folders|language|hidden|interests
/// The demo's channels and posts are DemoNews; a shot of a real account asks for no feed and reports nothing.
func installNews(_ app: AppContext, chatMenu: ChatMenuController, theme: AppTheme) {
    if let server = app.demo, !app.flag("--no-news") { newsDemo = DemoNews(account: app.account, server: server.server) }
    newsHost = NewsHost(app, chatMenu: chatMenu, theme: theme)
}
private var newsDemo: DemoNews?
private var newsWheel: Any?

final class NewsHost {
    let app: AppContext, screen: NewsScreen, chatMenu: ChatMenuController
    private(set) var home: LoomView!, reader: LoomView!

    init(_ app: AppContext, chatMenu: ChatMenuController, theme: AppTheme) {
        self.app = app
        self.chatMenu = chatMenu
        // Neither the demo nor a shot changes what the user keeps.
        let isReal = app.demo == nil && shot == nil
        let local = NewsLocal(url: isReal ? app.account.config.directory.appendingPathComponent("alkugram/news.json") : nil)
        screen = NewsScreen(account: app.account, palette: app.palette, avatars: app.avatars, strings: app.strings, local: local)
        screen.loads = app.demo != nil || shot == nil
        screen.pictures.loadsFromServer = isReal
        screen.shows = { chatLock?.locks.isOpen(chat: $0) != false }
        theme.generated["news"] = { [screen] in NewsImages.image($0, from: screen.pictures) }

        home = makeView("news.home", screen.home, ["newsHome", "newsList", "newsSearch", "ui"])
        reader = makeView("news.reader", screen.reader, ["newsHome", "newsList", "ui"])
        reader.backgroundToken = "background"
        reader.runtime.set("mode", .int(1))
        home.runtime.set("searchTop", .double(90))
        home.runtime.set("headerHeight", .double(136))
        screen.home.topInset = 136
        app.shell.pages["news"] = (home, true)

        screen.perform = { [unowned self] in perform($0) }
        screen.isWatching = { [unowned self] in
            isOpen && windowLock?.isLocked != true && app.window.isKeyWindow && !viewer.isOpen && !app.modals.isOpen && !app.menu.isOpen
                && (screen.showsReader ? app.shell.detail === reader : app.shell.showsList)
        }

        let select = tabBar.onSelect
        tabBar.onSelect = { [unowned self] key in
            if key == "news", !TabBarLibrary.offersNews { return tabBar.select("chats") } // `--tab news` without News
            select?(key)
            if key == "news" { open() } else if app.shell.detail === reader { app.shell.detail = nil }
            layout()
        }
        let split = app.shell.onSplit
        app.shell.onSplit = { [unowned self] in split?(); layout() }
        let size = app.shell.onListSize
        app.shell.onListSize = { [unowned self] in size?($0); layout() }
        app.onAccountChange { [unowned self] type in
            switch type {
            case "updateOption", "updateUser": offer()
            case "updateNewChat", "updateChatTitle", "updateChatPhoto", "updateSupergroup", "updateChatPosition": if isOpen { screen.setNeedsUpdate() }
            default: break
            }
        }
        let photos = app.avatars.onChange
        app.avatars.onChange = { [unowned self] in photos?(); if isOpen { screen.setNeedsUpdate() } }
        app.onTheme { [unowned self] in screen.setPalette($0) }
        let language = settingsLibrary.onLanguage
        settingsLibrary.onLanguage = { [unowned self] in
            language?($0)
            screen.languageChanged()
        }
        NotificationCenter.default.addObserver(forName: LoomWindow.didBecomeKeyNotification, object: app.window, queue: nil) { [weak self] _ in
            guard let self, self.isOpen else { return }
            self.screen.appear()
        }
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in if self?.isOpen == true { self?.screen.tick() } }
        newsWheel = LoomInputEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] in self?.pulls($0) == true ? nil : $0 }

        PointerScript.views["news"] = { [unowned self] in [home] }
        PointerScript.views["reader"] = { [unowned self] in [reader] }
        PointerScript.views["newsSettings"] = { [app.modals.top].compactMap { $0?.view } }
        if let tab = app.option("--news-tab").flatMap(Int.init) { screen.select(tab) }
        if let mode = app.option("--news-mode") { local.set(mode: mode == "expanded" ? 1 : 0) }
        offer()
        if app.shell.page == "news", !TabBarLibrary.offersNews { tabBar.select("chats") } // `--tab news` came before this
        if let page = app.option("--news-settings") {
            app.after(2.5) { [unowned self] in openSettings() }
            if page != "main" { app.after(3) { [unowned self] in push("news.settings." + page, [:], nil) } }
        }
    }

    private func makeView(_ name: String, _ pane: NewsPane, _ names: [String]) -> LoomView {
        let libraries = Screens.declarations(names), ui = SettingsUILibrary()
        app.modals.connect(ui)
        ui.install(into: libraries)
        pane.install(into: libraries)
        let document: Document
        do { document = try Screens.compile(name, libraries: libraries) } catch { fail("\(name).loom: \(error)") }
        var native = context
        native.libraries = libraries
        let view = LoomView(document: document, theme: appTheme.loomTheme, environment: environment, frame: .zero, native: native, images: customEmoji.images, trust: .app,
                            hostTextRegistry: screen.pictures.texts.registry)
        view.hostedLayers = { AuthAnimationLayerSource.make($0) ?? customEmoji.hostedLayer($0) }
        view.install(libraries: libraries)
        if let background = document.meta["background"]?.asString { view.backgroundToken = background }
        ui.onMenu = { [unowned self, unowned view] items, pick in
            app.showMenu(items, at: view.menuEvent.map { app.shell.convert($0.locationInWindow, from: nil) }) { if let index = Int($0) { pick(index) } }
        }
        pane.view = view
        view.onScroll = { [unowned pane] in pane.scrolled($0) }
        view.onUpdate = { [unowned pane, unowned view] _ in if pane.size != view.bounds.size { pane.size = view.bounds.size } }
        return view
    }

    // MARK: - The tab

    private var isOpen: Bool { app.shell.page == "news" && TabBarLibrary.offersNews }

    /// The tab stands only while Telegram offers News.
    private func offer() {
        let offers = app.account.news.isAvailable
        guard offers != TabBarLibrary.offersNews else { return }
        TabBarLibrary.offersNews = offers
        if !offers, tabBar.selectedKey == "news" { tabBar.select("chats") }
        _ = tabBarView.handle("tabs", tabBar.tabsEvent())
        if offers, tabBar.selectedKey == "news" { open(); layout() }
    }

    func open() {
        guard isOpen else { return }
        layout()
        showReader()
        screen.appear()
        _ = home.handle("opened", [])
    }
    private func showReader() {
        if screen.showsReader, app.shell.detail !== reader { app.shell.detail = reader }
    }

    private func layout() {
        guard isOpen else { return }
        let shell = app.shell
        screen.showsReader = shell.state == .dual
        if !screen.showsReader, shell.detail === reader { shell.detail = nil } else if screen.showsReader, shell.detail == nil, app.pane.chatId == nil { showReader() }
        let size = home.bounds.size
        home.runtime.set("width", .num(size.width))
        home.runtime.set("height", .num(size.height))
        // The tab bar lies over the list's end.
        screen.home.bottomInset = 66
        _ = home.handle("insets", [.double(66)])
        screen.home.size = size
        screen.reader.size = reader.bounds.size
        screen.home.showTab(animated: false)
        screen.reader.showTab(animated: false)
        reader.runtime.set("mode", .int(screen.local.readerMode))
    }

    // MARK: - Scrolling past the top

    /// Only a touchpad says when the fingers leave it: a wheel has "Reload Feed" in the menu.
    private func pulls(_ event: LoomInputEvent) -> Bool {
        guard isOpen, !app.modals.isOpen, !viewer.isOpen, event.momentumPhase.isEmpty, !event.phase.isEmpty else { return false }
        let view: LoomView = screen.showsReader ? reader : home
        guard let hit = app.shell.hitTest(event.locationInWindow), hit === view || hit.isDescendant(of: view) else { return false }
        return (screen.showsReader ? screen.reader : screen.home)!.pull(event.scrollingDeltaY, ended: event.phase.contains(.ended) || event.phase.contains(.cancelled))
    }

    // MARK: - What a post's clicks do

    private func perform(_ action: NewsScreen.Action) {
        switch action {
        case .reader: showReader()
        case let .open(post): searchHost?.openMessage(post.chatId, post.message.id); leaveReader()
        case let .channel(post): app.openChat(post.chatId); leaveReader()
        case let .viewer(post, index):
            let pictures = NewsScreen.pictures(post)
            if pictures.indices.contains(index) { viewer.openAlone(pictures, at: index, message: pictures[index].id) }
        case let .forward(post): app.actions.forward(post.messages.map(\.id), from: post.chatId)
        case let .copyLink(link): copyTelling(link)
        case let .comments(post):
            app.openChat(post.chatId)
            leaveReader()
            topics.openThread(chat: post.chatId, message: post.message.id)
        case let .link(target): performHistoryTarget(target.hasPrefix("http") ? "url:" + target : target)
        case let .file(message): openFile(message)
        case let .react(message, key): app.actions.react(key, big: false, chosen: message.reactions.contains { $0.key == key && $0.chosen }, message: message)
        case let .addToChats(chat): add(chat, onlyNews: false)
        case let .addToNews(chat): add(chat, onlyNews: true)
        case let .removeFromNews(chat): remove(chat)
        case let .toast(text): app.modals.toast(text)
        case .settings: openSettings()
        }
        LoomTransaction.flush()
    }
    private func leaveReader() { if app.shell.detail === reader { app.shell.detail = nil } }

    private func openFile(_ message: HistoryMessage) {
        guard let files = historyFiles, let file = message.file else { return }
        let state = app.account.files.state(file)
        if let path = state.path { files.open(path, message) } else if state.isDownloading { file.int("id").map(app.account.files.cancel) } else {
            files.download(message) { path in files.open(path, message) }
        }
        screen.setNeedsUpdate()
    }

    private func title(_ chat: Int64) -> String { app.account.store.chats[chat]?.title ?? "" }
    private func say(_ key: String, _ fallback: String, _ chat: Int64) {
        app.modals.toast(app.strings(key, fallback: fallback).replacingOccurrences(of: "%1$@", with: title(chat)).replacingOccurrences(of: "%@", with: title(chat)))
    }
    /// Joins a channel: to the chat lists (muted, as the Mac does), or to News only.
    private func add(_ chat: Int64, onlyNews: Bool) {
        let isMember = screen.isMember(chat)
        let request = onlyNews || isMember ? TDObject("toggleChatIsHiddenFromChatLists", ["chat_id": chat, "is_hidden_from_chat_lists": onlyNews]) : TDObject("joinChat", ["chat_id": chat])
        app.account.client.send(request) { [weak self] result in
            guard let self else { return }
            switch result.type {
            case "chatJoinResultSuccess":
                if onlyNews { self.say("News.Controller.AddedToNews", "%1$@ added to News tab.", chat) } else {
                    self.chatMenu.mute(chat)
                    self.say("News.Controller.AddedToChats", "%1$@ added to Chats.", chat)
                }
            case "chatJoinResultRequestSent":
                self.app.modals.info(title: self.app.strings("Chat.SendJoinRequest.Title", fallback: "Request to join sent"), text: self.app.strings("Chat.SendJoinRequest.Info", fallback: "You will be able to join once an admin approves your request."))
            default: self.app.modals.toast(self.app.strings("UnknownError", fallback: "An error occurred, please try again later."))
            }
            self.screen.setNeedsUpdate()
            LoomTransaction.flush()
        }
    }
    private func remove(_ chat: Int64) {
        Task { @MainActor in
            let delete = app.strings("Confirm.Delete", fallback: "Delete")
            guard await app.modals.confirm(title: delete, text: title(chat), ok: delete, destructive: true) else { return }
            app.account.client.send(TDObject("leaveChat", ["chat_id": chat])) { [weak self] result in
                guard let self else { return }
                if result.type == "ok" { self.say("News.Controller.RemovedFromNews", "%1$@ removed from News.", chat) }
                else { self.app.modals.toast(self.app.strings("UnknownError", fallback: "An error occurred, please try again later.")) }
                LoomTransaction.flush()
            }
        }
    }

    // MARK: - Feed Settings

    private var settingsModal: Modal?
    func openSettings() {
        settingsModal = open("news.settings", [:]) { [weak self] _ in self?.settingsModal = nil }
    }
    /// The pages `ui.push` opens lie over the settings; what one is done with goes to the page's handler `event`.
    private func push(_ document: String, _ state: [String: Value], _ event: String?) {
        let parent = app.modals.top
        _ = open(document, state) { [weak parent] value in
            if let event, let value, !value.isNull { _ = parent?.view.handle(event, [value]) }
            LoomTransaction.flush()
        }
    }
    private func open(_ document: String, _ state: [String: Value], _ done: @escaping (Value?) -> Void) -> Modal? {
        app.modals.open(document, state: state, width: 400, meta: ["closeButton": .bool(true)], libraries: ["newsSettings"], implement: { [unowned self] libraries in
            screen.installSettings(into: libraries)
            libraries.implementAction("ui.push") { [weak self] args, call in
                var state: [String: Value] = [:]
                if args.count > 1, case let .record(record) = args[1] { for (key, value) in record { state[key] = value } }
                if let name = args.first?.asString { self?.push(name, state, args.count > 2 ? args[2].asString : nil) }
                call.reply()
            }
        }, done: done)
    }
}

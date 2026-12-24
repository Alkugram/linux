import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// The administration of groups and channels (AdminPages.swift and its neighbours): their pages stand in the profile's
/// column, over the profile, as the Mac pushes them over it.
/// `--admin <chat>[:<row>[:<row>…]]` opens the Edit page (and a page from it) in demo mode; `--boost-level <n>`
/// is the level of the demo's chats.
func installAdmin(_ app: AppContext, bar: LoomView, profile: ProfileLibrary, column: ProfileColumnView) {
    let host = AdminHost(app, bar: bar, profile: profile, column: column)
    adminHost = host
    if let server = app.demo?.server { demoAdmin = DemoAdmin(account: app.account, server: server, boostLevel: app.option("--boost-level").flatMap(Int.init) ?? 2) }
    guard let what = app.option("--admin") else { return }
    guard app.demo != nil else { print("alkugram: --admin works in demo mode only"); return }
    let parts = what.split(separator: ":").map(String.init)
    app.after(2) {
        guard let chat = parts.first.flatMap(Int64.init) else { return }
        app.openChat(chat)
        app.openProfile(chat)
        if app.account.ownsBot(chat) { host.editBot(chat) } else { host.edit(chat) }
        for (i, row) in parts.dropFirst().enumerated() { app.after(1.5 + Double(i) * 1.5) { host.admin.pages.last?.open(row: row) } }
    }
}
private(set) var adminHost: AdminHost?
private var demoAdmin: DemoAdmin?

final class AdminHost {
    private let app: AppContext
    private let profile: ProfileLibrary
    private let column: ProfileColumnView
    private let detail: SettingsDetailView
    private let ui = SettingsUILibrary()
    let admin: Admin
    /// The chat whose profile the pages stand over.
    private var chat: Int64 = 0
    private var strings: Strings { app.strings }

    init(_ app: AppContext, bar: LoomView, profile: ProfileLibrary, column: ProfileColumnView) {
        self.app = app
        self.profile = profile
        self.column = column
        detail = SettingsDetailView(bar: bar)
        detail.localize = { app.strings($0) }
        admin = Admin(account: app.account, avatars: app.avatars, strings: app.strings, modals: app.modals, pickers: app.pickers)
        admin.settings = app.settings
        appTheme.generated["boostBadge"] = { BoostBadge.shared.image($0, icons: appTheme.icons, scale: scale) }
        appTheme.generated["channelWallpaper"] = { [weak admin] in admin?.wallpaperImage($0, icons: appTheme.icons, scale: scale) }
        // channel.booststats.loom's pictures.
        appTheme.generated["boostStats"] = { name in
            let part = name.dropFirst("boostStats:".count)
            return appTheme.icons.image(part == "lightning" ? "icon.boostLightning" : "icon.boostStats." + part)
        }
        PointerScript.views["admin"] = { [weak detail] in [detail?.top].compactMap { $0 } }
        PointerScript.views["profileTabs"] = { [column] in [column.strip] }
        PointerScript.views["profile"] = { [column] in [column.content].compactMap { $0 } + [column.page] }
        PointerScript.views["adminBar"] = { [bar] }
        app.modals.connect(ui)
        ui.onMenu = { [weak self] items, pick in self?.showMenu(items) { if let index = Int($0) { pick(index) } } }
        ui.onDone = { [weak self] _ in self?.back() }
        bar.runtime.set("back", .string(strings("Navigation.back", fallback: "Back")))
        bar.onEmit = { [weak self] name, args in
            guard let self else { return }
            if self.detail.handleBar(name, args) { return }
            if name == "done", let page = self.admin.pages.last, page.done != nil { page.event("done", []); return }
            if name == "back", !self.detail.handlesBack() { self.back() }
        }
        admin.onPush = { [weak self] in self?.show($0) }
        admin.onPop = { [weak self] page in
            guard let self else { return }
            while let last = self.admin.pages.last { self.back(); if last === page { break } }
        }
        admin.onMenu = { [weak self] items, pick in self?.showMenu(items, pick) }
        admin.onPickPhoto = { chat, done in
            guard let chat else { composeHost?.pickPhoto(video: true, done); return }
            app.settings.avatarConstructor?.open(.chat(chat)) { done($0) }
        }
        admin.onPickPreview = { storyPosting?.pickPreview($0) }
        admin.tile = { [weak admin] in
            guard let tiles = storyPosting?.tiles, let admin else { return "" }
            if tiles.onChange[ObjectIdentifier(admin)] == nil { tiles.onChange[ObjectIdentifier(admin)] = { [weak admin] in admin?.update() } }
            return tiles.picture(like: $0)
        }
        admin.onCopy = { app.actions.copy($0) }
        admin.onShare = { app.actions.shareLink($0) }
        admin.onOpenLink = { linkOpener?.open($0) }
        admin.onSettings = { [weak self] page in self?.close(); app.openSettings(page) }
        admin.onProfile = { [weak self] peer in self?.close(); app.openProfile(peer) }
        admin.onWelcome = { chat in MainActor.assumeIsolated { roomHost?.open(app.account.replies.room(welcome: chat)) } }
        admin.onTransaction = { starsLibrary?.openTransaction($0) }
        admin.onArt = { starsLibrary?.layer($0) }
        admin.onOpenChat = { app.openChat($0) }
        admin.onMessage = { searchHost?.openMessage($0, $1) }
        admin.onSticker = { customEmoji.sticker($0) }
        admin.onPickReaction = { emojis, chosen, view, element, done in
            let reactions = MessageReactions(top: Array(emojis.prefix(16)), rest: Array(emojis.dropFirst(16)), chosen: chosen, allowsCustom: true)
            let place = view.element(id: element).map { view.convert(view.rect(of: $0), to: app.shell) } ?? CGRect(x: app.shell.bounds.midX, y: app.shell.bounds.midY, width: 25, height: 25)
            LiveRestyle.apply(appTheme.loomTheme, to: reactionPickerView)
            // Over the profile column, which came later.
            app.shell.overlays = app.shell.overlays.filter { $0 !== reactionPickerOverlay } + [reactionPickerOverlay]
            reactionPicker.open(reactions, over: CGRect(x: place.maxX - ReactionPicker.size.width, y: place.maxY + 95, width: 0, height: 0), visible: [], in: app.shell.bounds.size) { key, _ in done(key) }
            LoomTransaction.flush()
        }
        admin.onCreateGroup = { [weak self] title, done in
            Task { @MainActor in
                guard let self, let name = await app.modals.input(title: self.strings("Group.CreateGroup", fallback: "New Group"), value: title, limit: 128), !name.isEmpty else { return }
                do { done(try await app.account.createSupergroup(title: name, channel: false, about: "", autoDelete: 0)) } catch { self.admin.modals.info(text: self.strings("UnknownError", fallback: "An error occurred. Please try again.")) }
            }
        }
        admin.onQR = { link, _ in openQR(app, link: link) }
        admin.onChanged = { [weak profile] _ in profile?.reloadInfo() }
        admin.onChatReplaced = { [weak self] old, new in
            guard let self, self.chat == old else { return }
            self.chat = new
            app.openChat(new)
            app.openProfile(new)
            navigator.over = self.detail
        }
        admin.onChatDeleted = { [weak self] chat in self?.close(); closeChat(chat) }
        profile.onTabMenu = { [weak self, weak profile] tab in
            self?.showMenu([MenuItem("main", "ProfileTab.ContextMenu.SetAsMain", "Set as Main", icon: "menu_pin")]) { _ in
                Task { @MainActor in
                    do { try await profile?.setMainTab(tab) } catch { app.modals.toast(peerError(error, app.strings)) }
                }
            }
        }
        app.actions.onModerate = { [weak self] messages, delete in self?.admin.moderate(messages, delete: delete) ?? false }
        app.pane.panels.onRequests = { [weak self] in
            guard let self else { return }
            guard let chat = app.pane.chatId else { return }
            app.openProfile(chat)
            self.open(chat) { self.admin.push(AdminRequestsPage(self.admin, chat)) }
        }
        app.onKey { [weak self] event in
            guard event.keyCode == 53, let self, self.isOpen, self.app.shell.overlay == nil, self.app.shell.detail !== settingsDetail else { return false }
            if self.detail.bar.runtime.value(of: "searching") == .bool(true) { return self.detail.handleBar("searchClosed", []) }
            if !self.detail.handlesBack() { self.back() }
            return true
        }
        app.onAccountChange { [weak self] type in
            guard let self, self.isOpen else { return }
            if ["updateUser", "updateUserStatus", "updateSupergroup", "updateBasicGroup", "updateChatTitle", "updateChatPhoto", "updateChatPermissions", "updateChatHasProtectedContent", "updateChatPendingJoinRequests", "updateChatAccentColors", "updateChatEmojiStatus", "updateChatBackground", "updateChatHasWelcomeMessages", "updateChatWelcomeMessages"].contains(type) { self.admin.update() }
        }
        let updates = app.account.client.onUpdate
        app.account.client.onUpdate = { [weak self] update in
            updates?(update)
            self?.admin.apply(update)
        }
        let photos = app.avatars.onChange
        app.avatars.onChange = { [weak self] in photos?(); self?.admin.update() }
        // Another chat, or a closed column, closes the pages.
        app.onChatLayout { [weak self] in
            guard let self, self.isOpen else { return }
            if !app.pane.infoShown || (app.pane.chatId != self.chat && self.openedFrom != app.pane.chatId) { self.close() }
        }
        app.onTheme { [weak self] _ in self?.admin.update() }
    }
    private var openedFrom: Int64 = 0
    private var log: EventLogHost?
    /// After the other features have taken the header's buttons (installChatState).
    func installLog() { log = EventLogHost(app, admin) }

    var isOpen: Bool { navigator.over === detail }

    func edit(_ chat: Int64) {
        guard app.account.chatRights(chat)?.canEdit == true else { return }
        open(chat) { self.admin.edit(chat) }
    }
    /// A page of the chat whose profile is open, straight from there.
    func manage(_ chat: Int64, _ what: String) {
        if what == "log" { admin.openLog(chat); return }
        open(chat) { admin.push(admin.page(what, of: chat)) }
    }
    /// The affiliate programs the account, a bot of its own or a channel may join.
    func affiliates(_ peer: Int64) {
        if app.pane.chatId == nil { app.openChat(peer) }
        app.openProfile(peer)
        open(peer) { admin.push(AdminAffiliatePage(admin, peer)) }
    }
    /// A bot of the account's own.
    func editBot(_ bot: Int64) {
        if app.pane.chatId == nil { app.openChat(bot) }
        app.openProfile(bot)
        open(bot) { admin.editBot(bot) }
    }
    /// The items of a message's menu that lead here; called when the menu's extras are made (MessageMenu+Host).
    func connect(_ extras: MessageMenuExtras) {
        extras.onStatistics = { [weak self] message, poll in
            guard let self else { return }
            self.app.openProfile(message.chatId)
            self.open(message.chatId) {
                self.admin.push(poll ? AdminPollStatsPage(self.admin, message.chatId, message.id) : AdminPostStatsPage(self.admin, message.chatId, message.id))
            }
        }
        extras.onDeleteReactions = { [weak self] message, peer in self?.admin.confirmDeleteReactions(message, of: peer) }
    }

    private func open(_ chat: Int64, _ first: () -> Void) {
        close()
        self.chat = chat
        openedFrom = app.pane.chatId ?? 0
        first()
        navigator.over = detail
        LoomTransaction.flush()
    }

    private func show(_ page: AdminPage) {
        let libraries = Screens.declarations(["ui"] + page.libraries)
        page.install(into: libraries)
        ui.install(into: libraries)
        do {
            let view = try app.makeView(page.document, libraries: libraries)
            for (key, value) in page.state { view.runtime.set(key, value) }
            let own = view.hostedLayers
            view.hostedLayers = { [weak admin] in admin?.onArt?($0.style.image) ?? own?($0) }
            if page.needsPreviews { prepareSettingsPage?(view) }
            page.view = view
            view.backgroundToken = view.runtime.document.meta["background"]?.asString ?? "listBackground"
            detail.push(view, title: page.title ?? strings(view.runtime.document.title ?? ""), name: page.document, managed: true)
            let emit = view.onEmit
            view.onEmit = { [weak page] name, args in emit?(name, args); page?.event(name, args) }
            if let done = page.done { detail.setDone(strings(done)) }
        } catch { print("alkugram: \(page.document).loom: \(error)") }
        LoomTransaction.flush()
    }

    func back() {
        guard let page = admin.pages.last else { return }
        if detail.stack.count > 1 { detail.pop(); admin.closed(page) } else { close() }
        LoomTransaction.flush()
    }
    func close() {
        guard !detail.stack.isEmpty else { return }
        let pages = admin.pages
        detail.clear()
        for page in pages.reversed() { admin.closed(page) }
        if isOpen { navigator.over = nil }
        profile.reloadInfo()
    }

    private func showMenu(_ items: [MenuItem], _ pick: @escaping (String) -> Void) {
        let event = [app.modals.top?.view.menuEvent, detail.top?.menuEvent, detail.bar.menuEvent].compactMap { $0 }.max { $0.timestamp < $1.timestamp }
        app.showMenu(items, at: app.shell.convert(event?.locationInWindow ?? PointerScript.last ?? app.window.mouseLocationOutsideOfEventStream, from: nil), pick: pick)
    }
}

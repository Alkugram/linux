import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import LoomLinuxGtk
import TDClient

/// Telegram Business (branch mac8-biz): Settings ▸ Telegram Business with its pages, and what they show in chats.
/// Command line, demo mode (with `--demo-premium`; without it the row opens the Premium page):
///   --settings business                       the page of all features
///   --business <hours|location|intro|quick_replies|greeting|away|links|bots>   one of its pages
///   --business-room <name>                    a quick reply's own chat ("hello": the greeting; "away"; a new name: an empty one)
///   --business-link <number>                  the text of a link to chat (1: the first)
///   --business-bot                            Igor's chat (2005) is managed by the demo's bot
///   --business-chat                           adds "Loom Repairs", a business nobody has written to yet: open chat 2050
@MainActor
final class BusinessHost {
    let app: AppContext
    let library: BusinessLibrary
    let card: EmptyChatHost
    let rooms: RoomHost

    init(_ app: AppContext, attach: AttachHost, stars: StarsLibrary, theme: AppTheme) {
        self.app = app
        library = BusinessLibrary(account: app.account, strings: app.strings, modals: app.modals, avatars: app.avatars, emoji: customEmoji, palette: { app.palette })
        card = EmptyChatHost(app)
        rooms = RoomHost(app, library)
        library.push = { app.pushSettingsPage($0, $1, $2) }
        library.pages = { settingsDetail.stack.map(\.view) }
        library.pickers = app.pickers
        library.shareLink = { app.actions.shareLink($0) }
        library.copyText = { Gtk.setClipboardText($0) }
        library.openURL = { openLink($0) }
        library.pickPlace = { [weak attach] start, done in attach?.pickPlace(destination: "business", from: start, done: done) }
        library.pickSticker = { [weak self] in self?.pickSticker($0) }
        library.install(into: settingsLibraries)
        stars.installBusinessPage(settingsLibraries)
        stars.onBusiness = { [weak self] in self?.open($0) }
        theme.generated["businessSticker"] = { [library] in library.stillImage($0) }
        let prepare = prepareSettingsPage
        prepareSettingsPage = { [weak attach, library] view in
            prepare?(view)
            let own = view.hostedLayers
            view.hostedLayers = { element in
                let name = element.style.image
                if let attach, let layer = library.layer(name, icon: { theme.icons.image($0) }, maps: attach.maps) { return layer }
                return name.hasPrefix("premiumBoarding:") ? stars.layer(name) : own?(element)
            }
        }
        // Settings ▸ Telegram Business is for subscribers; the others see what it gives.
        app.settings.rowOpeners["business"] = { [weak self] in
            guard let self, !self.isPremium else { return false }
            stars.openPremium(business: true)
            return true
        }
        card.sources.append { [app] in app.pane.chatId == $0 && app.account.history.messages($0).isEmpty ? app.pane.roomCard : nil }
        card.sources.append { [weak self] in self?.intro($0) }
        card.onNote = { stars.openPremium(business: true) }
        installBotBar()
        PointerScript.views["page"] = { [settingsDetail.top].compactMap { $0 } }
        PointerScript.views["pageBar"] = { [settingsBar] }
    }

    private func takesReplies(_ chat: Int64) -> Bool {
        guard isPremium, let summary = app.account.store.chats[chat], summary.type == "chatTypePrivate", app.pane.room == nil,
              let user = summary.userId, user != app.account.store.myId else { return false }
        return app.account.store.users[user]?.type == "userTypeRegular"
    }

    /// Quick replies for "/…": in a chat with a person, for subscribers, as the Mac offers them.
    func installShortcuts(_ attach: AttachHost) {
        attach.offersReplies = { [weak self] in
            guard let self, let chat = self.app.pane.writeChatId, self.app.pane.place == nil, self.takesReplies(chat) else { return false }
            return !self.app.account.replies.shortcuts.isEmpty
        }
        let switched = app.pane.onSwitch
        app.pane.onSwitch = { [weak self] chat in
            switched?(chat)
            // Both menus know at once then whether there are any.
            MainActor.assumeIsolated { if let self, let chat, self.takesReplies(chat) { self.app.account.replies.load() } }
        }
        guard let bots = botSuggestions else { return }
        bots.shortcuts = { [weak self, weak bots] query, chat in
            guard let self, self.takesReplies(chat) else { return [] }
            return self.library.suggestions(query, choose: { [weak self] shortcut in
                // Only into the chat it was typed in.
                guard let self, self.app.pane.writeChatId == chat, self.app.pane.place == nil, self.app.demo != nil || shot == nil else { return }
                self.app.account.replies.send(shortcut.id, to: chat)
                self.app.pane.field.clear()
                bots?.update()
            }, edit: { [weak self] in
                self?.app.pane.field.clear()
                self?.show("quick_replies")
            })
        }
        let changed = app.account.replies.onChange
        app.account.replies.onChange = { [weak self, weak bots] in
            changed?()
            if let self, self.app.pane.field.text.hasPrefix("/") { bots?.update() }
        }
    }

    /// One of the pages, from elsewhere.
    func show(_ id: String) {
        app.openTab("settings")
        openSettings("business")
        open(id)
    }

    var isPremium: Bool { app.account.store.myId.flatMap { app.account.store.users[$0]?.isPremium } ?? false }

    /// A row of the page (PremiumAppActions.openBusinessFeature).
    func open(_ id: String) {
        let pages = ["business_hours": ("business.hours", "Business.Hours.Title"), "business_location": ("business.location", "Business.Location.Title"),
                     "business_intro": ("business.intro", "Business.Intro.Title"), "quick_replies": ("business.quickreplies", "Business.QuickReply.Title"),
                     "business_links": ("business.links", "Business.Links.Title"),
                     "business_bots": ("business.chatbot", "Business.Chatbots.Title")]
        if id == "greeting_message" || id == "away_message" {
            library.messageKind = id == "away_message" ? .away : .greeting
            app.pushSettingsPage("business.message", id == "away_message" ? "Business.AwayMessage.Title" : "Business.GreetingMessage.Title", ["kind": .string(id == "away_message" ? "away" : "greetings")])
        }
        if let (document, title) = pages[id] { app.pushSettingsPage(document, title, [:]) }
        if id == "folder_tags" { app.pushSettingsPage("settings.folders", "AccountSettings.Filters", [:]) }
        LoomTransaction.flush()
    }

    // MARK: The bar over a chat that a bot manages

    private func installBotBar() {
        app.pane.panels.onBot = { [weak self] in self?.bot($0) }
        app.onAccountChange { [app] type in
            if type == "updateChatBusinessBotManageBar" { app.pane.update(); app.pane.onLayout?() }
        }
    }

    private func bot(_ name: String) {
        guard let chat = app.pane.chatId, let bar = app.pane.botBar else { return }
        switch name {
        case "botManage": if !bar.url.isEmpty { openLink(bar.url) }
        case "botToggle": change(TDObject("toggleBusinessConnectedBotChatIsPaused", ["chat_id": chat, "is_paused": !bar.isPaused]))
        case "botMenu":
            let place = headerView.element(id: "bot.settings").map { headerView.convert(headerView.rect(of: $0), to: app.shell) } ?? .zero
            let revoke = app.strings("Chat.BotManager.Context.Revoke", fallback: "Revoke access")
            app.showMenu([MenuItem("manage", "Chat.BotManager.Context.Manage", "Manage Bot", icon: "menu_gear"), MenuItem("revoke", "Chat.BotManager.Context.Revoke", "Revoke access", destructive: true, icon: "menu_clear_history")],
                         at: CGPoint(x: place.maxX - 200, y: place.maxY + 6)) { [weak self] item in
                guard let self else { return }
                if item == "manage" { self.show("business_bots"); return }
                let bot = self.app.account.store.users[bar.bot]?.name ?? ""
                Task { @MainActor [weak self] in
                    guard let self, await self.app.modals.confirm(title: bot, text: revoke + "?", ok: revoke, destructive: true) else { return }
                    self.change(TDObject("removeBusinessConnectedBotFromChat", ["chat_id": chat]))
                }
            }
        default: break
        }
    }

    private func change(_ request: TDObject) {
        guard app.demo != nil || shot == nil else { return }
        library.send(request)
    }

    // MARK: The start page

    private var stickers: Entertainment?

    /// The sticker panel in a window of its own; it sends nothing.
    private func pickSticker(_ done: @escaping (TDObject) -> Void) {
        let panel = stickers ?? {
            let made = Entertainment(account: app.account, strings: app.strings, palette: app.palette, directory: FileManager.default.temporaryDirectory, customEmoji: customEmoji)
            made.icon = { appTheme.icons.image($0) }
            if app.demo != nil { made.sets.isReady = { true } }
            stickers = made
            return made
        }()
        panel.setPalette(app.palette)
        weak var modal: Modal?
        panel.onSendSticker = { sticker, _ in
            modal?.finish(nil)
            done(sticker)
        }
        let opened = app.modals.open("entertainment.stickers", title: app.strings("Business.Intro.Sticker.Text", fallback: "Custom Sticker"), width: 350,
                                     meta: ["height": .double(440), "fixedHeight": .double(440), "closeButton": .bool(true), "background": .string("background")],
                                     libraries: Entertainment.libraryNames.filter { $0 != "ui" && $0 != "motion" }, implement: { panel.install(into: $0) }) { _ in }
        modal = opened
        guard let view = opened?.view else { return }
        let own = view.hostedLayers
        view.hostedLayers = { panel.hostedLayer($0) ?? own?($0) }
        view.onScroll = { [weak view] element in view?.runtime.set("offset", .double(Double(element.scrollOffset.y))) }
        panel.onScroll = { [weak view] tab, key, offset in if tab == "stickers" { view?.scrollList(to: key, offset: offset) } }
        view.runtime.set("width", .double(350))
        view.updateNow()
    }

    private var pagesOf: [Int64: TDObject?] = [:]
    private var greetings: [Int64: TDObject] = [:]

    /// The start page of the business whose empty chat is open.
    private func intro(_ chatId: Int64) -> EmptyChatCard? {
        guard app.pane.place == nil, let chat = app.account.store.chats[chatId], chat.type == "chatTypePrivate", let user = chat.userId, user != app.account.store.myId,
              chat.raw.object("last_message") == nil, app.account.history.messages(chatId).isEmpty, app.account.store.users[user]?.type == "userTypeRegular" else { return nil }
        guard let known = pagesOf[chatId] else {
            pagesOf[chatId] = .some(nil)
            Task { @MainActor [weak self] in
                let page = await self?.app.account.fullInfo(chatId)?.object("business_info")?.object("start_page")
                self?.pagesOf[chatId] = .some(page)
                self?.card.update()
            }
            return nil
        }
        guard let page = known else { return nil }
        if page.object("sticker") == nil, greetings[chatId] == nil {
            library.greeting { [weak self] sticker in
                guard let self, let sticker, self.greetings[chatId] == nil else { return }
                self.greetings[chatId] = sticker
                self.card.update()
            }
        }
        return EmptyChatCard(startPage: page, name: app.account.store.users[user]?.name ?? chat.title, greeting: greetings[chatId], strings: app.strings)
    }
}

/// The card in the middle of an empty chat (EmptyChatCard): the first source that has one for the open chat.
@MainActor
final class EmptyChatHost {
    let app: AppContext
    let view: LoomView
    var sources: [(Int64) -> EmptyChatCard?] = []
    var onNote: () -> Void = {}
    private var shown = Value.null
    private var card: EmptyChatCard?

    init(_ app: AppContext) {
        self.app = app
        do { view = try app.makeView("alkugram.chat.emptypeer", libraries: Screens.declarations(["ui"])) } catch { fatalError("alkugram.chat.emptypeer.loom: \(error)") }
        view.passesThroughUnpainted = true
        view.onEmit = { [weak self] name, _ in
            guard let self else { return }
            if name == "note" { self.onNote() }
            if name == "sticker", let sticker = self.card?.sticker, self.app.pane.canWrite { self.app.pane.send([[Account.stickerContent(sticker)]]) }
        }
        app.addOverlay(view, ofChat: true)
        PointerScript.views["emptypeer"] = { [view] in [view] }
        app.onChatLayout { [weak self] in MainActor.assumeIsolated { self?.update() } }
        app.onTheme { [weak self] _ in MainActor.assumeIsolated { self?.shown = .null; self?.update() } }
        app.onAccountChange { [weak self] type in
            if ["updateNewMessage", "updateChatLastMessage", "updateDeleteMessages", "updateNewChat", "updateUser"].contains(type) { MainActor.assumeIsolated { self?.update() } }
            // A room's messages stand in the history a moment after the update.
            if ["updateChatWelcomeMessages", "updateQuickReplyShortcutMessages"].contains(type) { app.after(0.05) { MainActor.assumeIsolated { self?.update() } } }
        }
        let sized = app.shell.onChatSize
        app.shell.onChatSize = { [weak self] size in sized?(size); MainActor.assumeIsolated { self?.update() } }
        // Settings, a profile, the topics over the chat, the list alone: the card is the chat's and leaves with it.
        let covered = app.shell.onCovered
        app.shell.onCovered = { [weak self] in covered?(); MainActor.assumeIsolated { self?.update() } }
    }

    func update() {
        card = app.shell.chatIsCovered ? nil : app.pane.chatId.flatMap { chat in sources.lazy.compactMap { $0(chat) }.first }
        let value = card?.record(pane: app.shell.chatFrame, top: Double(app.shell.headerHeight)) { customEmoji.sticker($0) } ?? EmptyChatCard.closed
        guard value != shown else { return }
        shown = value
        let c = app.palette["background"]
        view.runtime.set("tint", .list([.double(c.r), .double(c.g), .double(c.b), .double(1)]))
        view.runtime.set("p", value)
        LoomTransaction.flush()
    }
}

private var businessHost: BusinessHost?

@MainActor
func installBusiness(_ app: AppContext, attach: AttachHost, theme: AppTheme) {
    guard let stars = starsLibrary else { return }
    app.demo?.installBusiness(chat: app.flag("--business-chat"), bot: app.flag("--business-bot"))
    let host = BusinessHost(app, attach: attach, stars: stars, theme: theme)
    businessHost = host
    host.installShortcuts(attach)
    if let name = app.option("--business-room") { app.after(1) { app.account.replies.load(); app.after(0.3) { host.library.openReply(name) } } }
    if let number = app.option("--business-link").flatMap({ Int($0) }) {
        app.after(1) { host.library.loadLinks(); app.after(0.3) { if host.library.links.indices.contains(number - 1) { host.library.open(link: host.library.links[number - 1].link) } } }
    }
    guard let page = app.option("--business") else { return }
    app.after(1) {
        app.openTab("settings")
        openSettings("business")
        if host.isPremium { host.open(["hours", "location", "intro", "links", "bots"].contains(page) ? "business_" + page : ["greeting", "away"].contains(page) ? page + "_message" : page) }
    }
}

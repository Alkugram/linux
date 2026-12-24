import AlkuCore
import AlkuDesktop
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore

/// The list's search field: the Mac's words with this system's key.
var searchPlaceholder: String { strings("ChatList.Search.Placeholder", fallback: "Search (⌘K)").replacingOccurrences(of: "⌘K", with: "Ctrl+K") }

/// The button at the top bar's right (PeersListController's compose): a new contact over the contacts, options in the archive and
/// in a community, else a new message.
func updateListButton() {
    let options = chatList.list == .archive || chatList.community != nil
    let (image, label) = shell.page == "contacts" ? ("icon.chatListContactsAdd", "VoiceOver.Contacts.AddContact")
        : options ? ("icon.chatListComposeOptions", chatList.list == .archive ? "VoiceOver.ChatList.ArchiveOptions" : "VoiceOver.ChatList.CommunityOptions")
        : ("icon.composeNewChat", "Compose.NewMessage")
    listTop.runtime.set("composeIcon", .record(["image": .string(image), "label": .string(label)]))
}

/// The archive's options: its settings.
func showArchiveOptions() {
    let items = [MenuItem("archiveSettings", "PeerList.ArchiveSettings", "Archive Settings", icon: "menu_gear")]
    menu.open(items, at: CGPoint(x: Double(shell.listX + shell.listWidth) - 14, y: 44), alignRight: true, in: shell.bounds.size,
              title: { strings($0.key, fallback: $0.fallback) }) { _ in openArchiveSettings() }
    LoomTransaction.flush()
}

/// What the chat list's rows and the bars around them need of the host: small pictures of media, the video chat's and the live story's
/// marks, a bot's "Open", the numbers on the tabs, the folder column's footer and the proxy's button.
func installChatListLook(_ app: AppContext) {
    let shell = app.shell, account = app.account, icons = appTheme.icons

    let previews = ChatListPreviews(account: account, scale: Double(appTheme.scale))
    previews.loadsFromServer = app.demo == nil
    previews.onChange = { chatList.setNeedsUpdate() }
    chatList.previews = previews
    appTheme.generated[ChatListPreviews.key] = { previews.image($0) }

    let layers = listView.hostedLayers
    listView.hostedLayers = {
        let name = $0.style.image
        if name.hasPrefix(ChatListCallLayer.prefix) { return ChatListCallLayer { currentPalette } }
        // The pictures of an empty list.
        return name.hasPrefix("lottie:") ? AuthAnimationLayerSource.make($0) : layers?($0)
    }
    chatList.onEmptyLink = { kind in if case .folder(let id) = kind { openFolderEditor(id) } }
    func viewport() {
        listView.runtime.set("viewportHeight", .double(Double(listView.frame.height)))
        listView.runtime.set("viewportWidth", .double(Double(listView.frame.width)))
    }
    let listSized = shell.onListSize
    shell.onListSize = { size in listSized?(size); viewport() }
    app.after(0) { viewport() }

    icons.drawn["icon.chatListComposeOptions"] = { icons.image("icon.chatActions@" + $0["accent"].rgbHex) }
    icons.drawn["icon.chatListContactsAdd"] = { _ in icons.image("icon.peerInfoAddMember") }
    for (name, icon) in [("Off", "Enable"), ("Online", "Enabled"), ("Connecting", "State")] {
        icons.drawn["icon.chatListProxy" + name] = { icons.image("icon.authProxy\(icon)@" + $0["accent"].rgbHex) }
    }
    icons.drawn["icon.chatListLive"] = { ChatListMarks.live($0, scale: Double(appTheme.scale), selected: false) }
    icons.drawn["icon.chatListLiveActive"] = { ChatListMarks.live($0, scale: Double(appTheme.scale), selected: true) }

    // The bot's main app, as a link to it opens it: getWebAppUrl is for the apps of the side menu alone (BOT_INVALID).
    chatList.onMiniApp = { id in
        guard let bot = account.store.chats[id], let user = bot.userId else { return }
        linkOpener?.openWebApp?(WebAppRequest(bot: user, chat: id, url: "", title: bot.title, source: .link))
    }

    // The numbers on the tabs.
    let counter = launcherBadge ?? LauncherBadge(bus: nil, store: account.store) { LocalSettings.shared.bool($0) }
    tabBar.unread = { shell.showsSidebar ? 0 : counter.count() }
    tabBar.othersUnread = { otherListeners?.unread ?? 0 }
    tabBar.accountPicture = {
        guard !otherAccounts().isEmpty, let id = account.store.myId, let me = account.store.users[id] else { return nil }
        return app.avatars.name(forUser: me, id: id, size: 30)
    }
    let sent = counter.onSend
    counter.onSend = { sent?($0); tabBar.updateBadges() }
    if launcherBadge == nil {
        let raw = account.onRawUpdate
        account.onRawUpdate = { raw?($0); counter.handle($0) }
    }
    let accounts = onAccountsChanged
    onAccountsChanged = { accounts?(); tabBar.updateBadges() }

    // The folder column's footer.
    func layoutFooter() {
        guard let footer = shell.sidebar?.footer as? LoomView else { return }
        let room = shell.bounds.height - 50 - 8
        footer.runtime.set("line", .bool(sidebar.contentHeight > room))
    }
    let updated = sidebar.onUpdate
    sidebar.onUpdate = { updated?($0); layoutFooter(); tabBar.updateBadges() }
    let resized = shell.onWindowSize
    shell.onWindowSize = { resized?($0); layoutFooter() }
    if let footer = shell.sidebar?.footer as? LoomView {
        let emit = footer.onEmit
        footer.onEmit = { name, args in if name == "edit" { app.openSettings("filters") } else { emit?(name, args) } }
    }
    // The column's empty part has a menu of its own: Edit.
    let pointer = app.window.onPointer
    app.window.onPointer = { event in
        pointer?(event)
        guard event.type == .rightMouseDown, shell.showsSidebar, !app.menu.isOpen, !app.modals.isOpen, event.locationInWindow.x < shell.sidebarWidth,
              event.locationInWindow.y > 8 + sidebar.contentHeight, event.locationInWindow.y < shell.bounds.height - 50 else { return }
        app.showMenu([MenuItem("edit", "Navigation.Edit", "Edit", icon: "menu_edit")], at: event.locationInWindow) { _ in app.openSettings("filters") }
    }

    // The proxy's button, once there is a server.
    func showProxy() {
        guard let proxy = proxyHost?.proxy, proxy.isLoaded, !proxy.servers.isEmpty, shell.page == "chats", chatList.list != .archive, chatList.community == nil else {
            return listTop.runtime.set("proxy", .string(""))
        }
        listTop.runtime.set("proxy", .string("icon.chatListProxy" + (proxy.active == nil ? "Off" : proxy.isOnline ? "Online" : "Connecting")))
    }
    if let proxy = proxyHost?.proxy {
        let changed = proxy.onChange
        proxy.onChange = { changed?(); showProxy() }
    }
    let emit = listTop.onEmit
    listTop.onEmit = { name, args in if name == "proxy" { app.openSettings("proxy") } else { emit?(name, args) } }
    let selected = tabBar.onSelect
    tabBar.onSelect = { selected?($0); showProxy() }
    let listed = chatList.onList
    chatList.onList = { listed?(); updateListButton(); showProxy() }

    // Rows with everything, more folders than fit.
    if app.demo != nil {
        app.after(0.1) {
            for update in (app.flag("--demo-list") ? DemoChatList.updates() : []) + (app.flag("--demo-many-folders") ? DemoChatList.folders() : []) {
                account.store.apply(update)
                account.onRawUpdate?(update)
                account.onChange?(update.type)
            }
        }
    }

    app.after(0) { layoutFooter(); tabBar.updateBadges(); updateListButton(); showProxy() }
}

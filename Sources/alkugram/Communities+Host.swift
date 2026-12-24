import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import TDClient

/// Communities (branch mac7-topics): the community of the open chat from its menu, its chats, adding and creating.
/// `--community <id>` opens one at the start.
func installCommunities(_ app: AppContext) {
    let store = CommunityStore(account: app.account)
    let library = CommunityLibrary(account: app.account, strings: app.strings, modals: app.modals, store: store)
    library.openChat = { app.openChat($0) }
    library.setMuted = { chatMenu.setMuted($0, $1) }
    library.openApp = { app.openChat($0) } // the bot's chat, until mac7-bots' Mini Apps are here
    library.pickChat = { title, excluded in
        var request = PeerPickerRequest(title: title, kinds: [.groups, .channels])
        request.excluded = excluded
        // "Only owned chats are allowed."
        request.allows = { isOwner(app.account.store, $0) }
        return await app.pickers.pickOne(request)
    }
    library.avatar = { app.avatars.communityName(title: $0, photo: $1, size: $2) }
    library.userAvatar = { app.avatars.name(forUser: app.account.store.users[$0], id: $0, size: $1) }
    library.pickPhoto = { composeHost?.pickPhoto($0) }
    library.openProfile = { app.openProfile($0) }
    library.pickUser = { title, excluded in
        var request = PeerPickerRequest(title: title, source: .contactsAndChats, kinds: [.users, .bots])
        request.excluded = excluded
        return await app.pickers.pickOne(request)
    }
    // The Edit page of a group or channel: its community, adding it to one, taking it out.
    if let admin = adminHost?.admin {
        admin.community = { chat in
            guard let id = store.community(of: chat) else { return nil }
            return (id, store.communities[id]?.string("name") ?? "")
        }
        admin.onCommunity = { chat, what in
            switch what {
            case "community": store.community(of: chat).map(library.open)
            case "communityAdd": library.openIntro(chat) { admin.update() }
            default:
                guard let id = store.community(of: chat) else { return }
                Task { @MainActor in if await library.askRemove(chat, from: id) { admin.update() } }
            }
        }
    }
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { update in raw?(update); store.apply(update) }
    // Communities in one row of the chat list.
    chatList.communities = store
    let changed = store.onChange
    var state: [Int64: Set<Int64>] = [:]
    store.onChange = {
        changed?()
        if !store.folded.isEmpty || !state.isEmpty || app.demo != nil { chatList.setNeedsUpdate() }
        state = store.folded
        if let open = chatList.community, state[open] == nil { showCommunity(nil) } // ungrouped or left
    }
    func showCommunity(_ id: Int64?) {
        guard chatList.community != id else { return }
        if id != nil { showArchive(false) }
        chatList.community = id
        let title = id.flatMap { store.communities[$0]?.string("name") }
        listTop.runtime.set("title", .string(title ?? chatsTitle))
        listTop.runtime.set("back", .string(title == nil ? "" : app.strings("ChatList.Archive.Back", fallback: "Chats")))
        updateListButton()
    }
    chatList.onCommunity = { showCommunity($0) }
    chatList.onCommunityView = { library.open($0) }
    let layers = listView.hostedLayers
    listView.hostedLayers = { $0.style.image == CommunityStackLayer.name ? CommunityStackLayer { appTheme.icons.image("icon.communityAvatarStack") } : layers?($0) }
    listActions.onCommunity = { id, item in
        if item == "view" { library.open(id); return }
        Task { @MainActor in
            guard await app.modals.confirm(title: app.strings("ChatList.UngroupChats"), text: app.strings("ChatList.UngroupChatsInfo"), ok: app.strings("ChatList.Ungroup")) else { return }
            do { try await store.setCollapsed(id, false) } catch { app.modals.toast(app.strings("CommunityView.SomethingWentWrong")) }
        }
    }
    for (name, view) in [("folders", folders.onSelect), ("sidebar", sidebar.onSelect)] {
        let select: (ChatListKind) -> Void = { kind in showCommunity(nil); view?(kind) }
        if name == "folders" { folders.onSelect = select } else { sidebar.onSelect = select }
    }
    let emit = listTop.onEmit
    listTop.onEmit = { name, args in if name == "back", chatList.community != nil { showCommunity(nil) } else { emit?(name, args) } }
    let key = app.window.onKey
    app.window.onKey = { event in
        if key?(event) == true { return true }
        guard event.keyCode == 53, navigator.state.top == nil, chatList.community != nil, listTop.focusedFieldId != "search" else { return false }
        showCommunity(nil)
        return true
    }
    func loadJoined() { Task { @MainActor in _ = await store.loadJoined() } }
    let auth = app.account.onAuthState
    app.account.onAuthState = { state in auth?(state); if state == .ready { loadJoined() } }
    if app.demo != nil {
        // --community-row: the demo's community as one chat. --community-add <chat>: adding a chat to a community.
        app.after(0.5, loadJoined)
        if app.flag("--community-row") {
            app.after(1) { try? await store.setCollapsed(1, true) }
        }
        if let chat = app.option("--community-add").flatMap(Int64.init) { app.after(1.5) { library.openIntro(chat) } }
    }
    func learn() {
        guard let chat = app.pane.chatId else { return }
        if learned.insert(chat).inserted { Task { @MainActor in await store.learn(chat) } }
    }
    app.onChatLayout(learn)
    DispatchQueue.main.async(execute: learn) // one opened at the start
    let items = chatMenu.moreItems, pick = chatMenu.pickMore
    chatMenu.moreItems = { chat, menu in
        var menu = items?(chat, menu) ?? menu
        if store.community(of: chat) != nil { menu += [.separator, MenuItem("community.open", "CommunityView.Title", "Community", icon: "menu_open_with")] }
        else if store.isKnown(chat), isOwner(app.account.store, chat) { menu += [.separator, MenuItem("community.create", "AlkuGram.Community.Add", "Add to Community", icon: "menu_plus")] }
        return menu
    }
    chatMenu.pickMore = { item, chat in
        switch item {
        case "community.open": store.community(of: chat).map(library.open)
        case "community.create": library.openIntro(chat)
        default: return pick?(item, chat) ?? false
        }
        return true
    }
    communities = library
    if let id = app.option("--community").flatMap(Int64.init) { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { library.open(id) } }
}

private var communities: CommunityLibrary?
private var learned: Set<Int64> = []

private func isOwner(_ store: Store, _ chatId: Int64) -> Bool {
    guard let type = store.chats[chatId]?.raw.object("type"), let group = type.int("supergroup_id").flatMap({ store.supergroups[$0] }) else { return false }
    return group.object("status")?.type == "chatMemberStatusCreator" && !group.bool("is_direct_messages_group")
}

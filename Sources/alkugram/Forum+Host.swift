import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

let topicIcons = TopicIcons(emoji: customEmoji, scale: Double(appTheme.scale))

/// The pane with a forum's topics (or the people writing to a channel, or Saved Messages' chats) at the chat's right,
/// its button in the header, and its rows (branch mac7-topics). Called by installTopics.
func installForumSidebar(_ app: AppContext) -> ForumSidebar {
    topicIcons.icon = { appTheme.icons.image($0) }
    let sidebar = ForumSidebar(account: app.account, strings: app.strings, list: chatList)
    let libraries = Screens.declarations(ForumSidebar.libraryNames)
    sidebar.install(into: libraries)
    do {
        let rows = try app.makeView("forum.sidebar.rows", libraries: libraries), results = try app.makeView("forum.sidebar.rows", libraries: libraries)
        let list = listView.hostedLayers
        for view in [rows, results] { view.hostedLayers = { topicIcons.hostedLayer($0) ?? list?($0) } }
        listView.hostedLayers = { topicIcons.hostedLayer($0) ?? list?($0) }
        let header = headerView.hostedLayers
        headerView.hostedLayers = { topicIcons.hostedLayer($0) ?? header?($0) }
        sidebar.setViews(pane: try app.makeView("forum.sidebar", libraries: libraries), rows: rows, results: results)
    } catch { fail("forum.sidebar: \(error)") }
    app.shell.forum = (makeSideFill(), sidebar.view)

    // The header's button opens it, and its last choice stays for each kind. A forum with tabs shows its topics in the chat
    // (TopicStrip+Host.swift) and has no button; one whose admins chose the list has them here from the start, where the Mac
    // puts them over the chat list.
    var wanted: [String: Bool] = [:]
    func key(_ chat: Int64, _ kind: TopicStore.Kind) -> String {
        "\(kind)" + (kind == .forum && app.pane.supergroup(chat)?.bool("has_forum_sidebar") != true ? ".list" : "")
    }
    var over = false
    func isOpen(_ chat: Int64) -> Bool? {
        guard let kind = app.account.topics.kind(chat), topicsPlace(app, chat) == .none else { return nil }
        if app.shell.forumCoversChat { return over }
        let key = key(chat, kind)
        return wanted[key] ?? (key == "forum.list" && app.account.store.chats[chat]?.raw.bool("view_as_topics") == true)
    }
    func layout() {
        let open = app.pane.chatId.flatMap(isOpen) ?? false
        app.shell.showsForum = open
        if open {
            sidebar.show(app.pane.chatId)
            sidebar.selected = app.pane.place?.topic
        }
    }
    // `--open-forum`: the first forum of the chat list, for a shot of its topics.
    if app.flag("--open-forum") {
        app.after(app.demo == nil ? 4 : 1) {
            let store = app.account.store
            if let chat = store.chats.keys.sorted().first(where: { app.account.topics.kind($0) == .forum }) { app.openChat(chat) } else { print("alkugram: no forum in the chat list") }
        }
    }
    app.pane.forumButton = { isOpen($0) }
    app.pane.onForumButton = {
        guard let chat = app.pane.chatId, let kind = app.account.topics.kind(chat), let open = isOpen(chat) else { return }
        if app.shell.forumCoversChat { over = !open } else { wanted[key(chat, kind)] = !open }
        layout()
        app.pane.update()
    }
    // An AI tool's `saved_messages_view`, once the user agreed (McpWrite+Host.swift).
    savedMessagesByChats = { byChats in
        wanted["saved"] = byChats
        layout()
        app.pane.update()
    }
    var shown: Int64?
    app.onChatLayout {
        // Over the chat it is only a menu: another chat closes it.
        if shown != app.pane.chatId { shown = app.pane.chatId; over = false }
        layout()
    }
    let width = app.shell.onHistoryWidth
    app.shell.onHistoryWidth = { size in width?(size); if !ResizePass.takes(sidebar, layout) { DispatchQueue.main.async { layout() } } }

    sidebar.onOpen = { topic, message in
        guard let chat = sidebar.chatId else { return }
        if app.shell.forumCoversChat { over = false; layout(); app.pane.update() }
        guard let topic else {
            topics.leave()
            if let message { app.revealMessage(message) }
            return
        }
        if app.pane.place?.topic == topic, app.pane.chatId == chat {
            if let message { app.revealMessage(message) }
            return
        }
        openTopic(app, chat, topic, at: message)
    }
    app.account.topics.onChange { chat in
        topics.topicChanged(chat) { chatList.title($0) }
        guard chat == app.pane.writeChatId else { return }
        app.pane.publishComposer()
        layoutChatActions()
    }
    return sidebar
}

/// A topic's menu, the sidebar's own (New Topic, View as Messages…), and the window that makes or changes a topic.
func installTopicActions(_ app: AppContext, _ sidebar: ForumSidebar) {
    let actions = TopicActions(account: app.account, strings: app.strings)
    actions.title = { chatList.title($0) }
    actions.confirm = { title, text in
        await app.modals.confirm(title: title, text: text, ok: app.strings("ChatList.Context.Delete", fallback: "Delete"), destructive: true)
    }
    actions.onNotice = { app.modals.toast($0) }
    actions.onRemoved = { chat, topic in if app.pane.writeChatId == chat, app.history.thread?.topic == topic { topics.leave() } }
    actions.onEdit = { openTopicEditor(app, actions, chat: $0.chatId, topic: $0) }
    sidebar.onNewTopic = { if let chat = sidebar.chatId { openTopicEditor(app, actions, chat: chat, topic: nil) } }
    sidebar.onMenu = { topic, point in
        let items = actions.menu(topic)
        guard !items.isEmpty else { return }
        app.showMenu(items, at: point.map { app.shell.convert($0, from: nil) }) { id in
            Task { @MainActor in await actions.perform(id, topic) }
        }
    }
    // The header's menu: a topic's own while one is open, else the chat's with what concerns all topics.
    func current(_ chat: Int64) -> TopicSummary? {
        guard app.pane.chatId == chat, app.pane.writeChatId == chat, let topic = app.history.thread?.topic, app.account.topics.kind(chat) != nil else { return nil }
        return app.account.topics.topic(chat, topic)
    }
    chatMenu.moreItems = { chat, items in
        if let topic = current(chat) { return actions.menu(topic).map { var item = $0; if item.kind == .action { item.id = "topic." + item.id }; return item } }
        guard app.account.topics.kind(chat) == .forum else { return items }
        var more: [MenuItem] = []
        if TopicRights(app.account.store, chat).canCreate { more.append(MenuItem("topics.new", "ForumTopic.Context.New", "Create Topic", icon: "menu_edit")) }
        let asTopics = app.account.store.chats[chat]?.raw.bool("view_as_topics") == true
        more.append(asTopics ? MenuItem("topics.messages", "ForumTopic.Context.ShowAsMessages", "View as Messages", icon: "menu_open_with")
                             : MenuItem("topics.topics", "AlkuGram.Topics.ViewAsTopics", "View as Topics", icon: "menu_open_with"))
        return more + [.separator] + items
    }
    chatMenu.pickMore = { item, chat in
        if item.hasPrefix("topic."), let topic = current(chat) {
            Task { @MainActor in await actions.perform(String(item.dropFirst(6)), topic) }
            return true
        }
        switch item {
        case "topics.new": openTopicEditor(app, actions, chat: chat, topic: nil)
        case "topics.messages", "topics.topics":
            Task { @MainActor in await actions.send(TDObject("toggleChatViewAsTopics", ["chat_id": chat, "view_as_topics": item == "topics.topics"])) }
        default: return false
        }
        return true
    }
    app.onKey { event in
        let mods = event.modifierFlags.intersection([.control, .command, .option, .shift])
        guard app.shell.showsForum, app.shell.detail == nil else { return false }
        if mods == .control, event.charactersIgnoringModifiers?.lowercased() == "k" { return sidebar.view.handle("focusSearch") }
        if event.keyCode == 53, sidebar.escape() { return true }
        return false
    }
    if let what = app.option("--topic-editor") {
        app.after(2) {
            guard let chat = app.pane.chatId else { return }
            openTopicEditor(app, actions, chat: chat, topic: Int(what).flatMap { app.account.topics.topic(chat, .forum($0)) })
        }
    }
}

/// The Mac's forum.topic.loom in a window: a new topic, or `topic` to change. Only the emoji Telegram offers everyone
/// are shown (`getForumTopicDefaultIcons`), after the letter's colours, which only a new topic can choose.
func openTopicEditor(_ app: AppContext, _ actions: TopicActions, chat: Int64, topic: TopicSummary?) {
    var color = topic?.color ?? TopicActions.colors.randomElement()!
    let creates = topic == nil, title = app.strings(creates ? "ForumTopic.Title.Create" : "ForumTopic.Title.Edit")
    let general = topic?.isGeneral == true, emoji = topic.map(\.emoji) ?? 0
    func letter(_ name: String) -> Value {
        .record(["kind": .string("letter"), "fileId": .string(""), "color": .int(color), "title": .string(name)])
    }
    let icon: Value = general ? .record(["kind": .string("general"), "fileId": .string(""), "color": .int(0), "title": .string("")])
        : emoji != 0 ? .record(["kind": .string("emoji"), "fileId": .string(String(emoji)), "color": .int(0), "title": .string("")]) : letter(topic?.name ?? "A")
    let state: [String: Value] = [
        "purpose": .string(creates ? "create" : "edit"), "peer": .string(String(chat)), "general": .bool(general), "icon": icon,
        "threadId": .string({ if case .forum(let id)? = topic?.topic { return String(id) }; return "" }()),
        "name": .string(topic?.name ?? ""), "originalName": .string(topic?.name ?? ""), "originalIcon": .string(emoji == 0 ? "" : String(emoji)),
        "hidden": .bool(topic?.isHidden ?? false), "originalHidden": .bool(topic?.isHidden ?? false),
    ]
    var modal: Modal?
    modal = app.modals.open("forum.topic", title: title, button: app.strings(creates ? "ForumTopic.Done.New" : "ForumTopic.Done.Edit"), state: state, width: 350,
                            meta: ["size": .string("fixed"), "height": .double(general ? 230 : 460), "closeButton": .bool(true), "buttonEnabled": .string("canSave")],
                            libraries: ["forum", "navigate"], implement: { libraries in
        libraries.implementSource("forum.editor") { _, _, emit in
            emit(.record(["ready": .bool(true), "canManage": .bool(TopicRights(app.account.store, chat).canManage)]))
            return {}
        }
        func reply(_ event: String, _ values: [Value]) { _ = modal?.view.handle(event, values); LoomTransaction.flush() }
        libraries.implementAction("forum.create") { args, call in
            let event = args.first?.asString ?? "", name = args[2].asString ?? "", emoji = Int64(args[3].asString ?? "") ?? 0
            call.reply()
            guard modal?.isLoading != true else { return }
            modal?.isLoading = true
            Task { @MainActor in
                let made = await actions.create(chat, name: name, color: color, emoji: emoji)
                modal?.isLoading = false
                reply(event, [.string(made.id.map(String.init) ?? ""), .string(made.error)])
            }
        }
        libraries.implementAction("forum.save") { args, call in
            let event = args.first?.asString ?? "", name = args[3].asString
            let emoji = name == nil || general ? nil : Int64(args[4].asString ?? "") ?? 0, hidden: Bool? = args.count > 5 && args[5] != .null ? args[5].isTruthy : nil
            call.reply()
            guard case .forum(let id)? = topic?.topic, modal?.isLoading != true else { return }
            modal?.isLoading = true
            Task { @MainActor in
                let error = await actions.edit(chat, id, name: name, emoji: emoji, hidden: hidden)
                modal?.isLoading = false
                reply(event, [.string(error)])
            }
        }
        libraries.implementAction("forum.open") { args, call in
            call.reply()
            modal?.finish(.null)
            if let id = args.last?.asString.flatMap({ Int($0) }) { openTopic(app, chat, .forum(id)) }
        }
        libraries.implementAction("forum.premiumAlert") { _, call in
            app.modals.toast(app.strings("CustomEmoji.PremiumAlert", fallback: "Subscribe to Telegram Premium to unlock this emoji.")) { openPremiumPage() }
            call.reply()
        }
        libraries.implementAction("navigate.back") { _, call in call.reply(); modal?.finish(.null) }
    }, done: { _ in modal = nil })
    guard let modal else { return }
    modal.onPrimary = { [weak modal] in modal?.view.handle("done") ?? false }
    let hosted = modal.view.hostedLayers
    modal.view.hostedLayers = { topicIcons.hostedLayer($0) ?? hosted?($0) }
    guard !general, let grid = try? app.makeView("alkugram.topic.icons", libraries: Screens.declarations([])) else { return }
    let layers = grid.hostedLayers
    grid.hostedLayers = { topicIcons.hostedLayer($0) ?? layers?($0) }
    let embedded = EmbeddedView(grid)
    modal.view.media = { element, _ in element.style.image.hasPrefix("forumTopic:picker:") ? embedded : nil }
    var stickers: [TDObject] = []
    func show() {
        let name = modal.view.runtime.value(of: "name")?.asString ?? ""
        let letters = (creates ? TopicActions.colors : [color]).map { rgb -> Value in
            .record(["id": .string("letter:\(rgb)"), "media": .string("forumTopic:icon:letter:\(rgb):" + (name.isEmpty ? "A" : String(name.prefix(1))))])
        }
        grid.runtime.set("icons", .list(letters + stickers.compactMap { sticker in
            CustomEmoji.id(of: sticker).map { .record(["id": .string("emoji:\($0)"), "media": .string("forumTopic:icon:emoji:\($0)")]) }
        }))
        var selected = "letter:\(color)"
        if case .record(let icon)? = modal.view.runtime.value(of: "icon"), icon["kind"]?.asString == "emoji" { selected = "emoji:" + (icon["fileId"]?.asString ?? "") }
        grid.runtime.set("selected", .string(selected))
    }
    grid.onEmit = { [weak modal] _, args in
        guard let modal, let parts = args.first?.asString?.split(separator: ":").map(String.init), parts.count == 2 else { return }
        let name = modal.view.runtime.value(of: "name")?.asString ?? ""
        if parts[0] == "letter" { color = Int(parts[1]) ?? color }
        _ = modal.view.handle("pick", [.record(["kind": .string(parts[0]), "fileId": .string(parts[0] == "emoji" ? parts[1] : ""), "color": .int(color),
                                                "title": .string(name.isEmpty ? "A" : name), "premium": .bool(false)])])
        show()
        LoomTransaction.flush()
    }
    let update = modal.view.onUpdate
    var letterShown = topic?.name.first
    modal.view.onUpdate = { [weak modal] change in
        update?(change)
        // The letters follow the name.
        let first = modal?.view.runtime.value(of: "name")?.asString?.first
        if first != letterShown { letterShown = first; show() }
    }
    show()
    Task { @MainActor in
        stickers = (try? await app.account.client.request(TDObject("getForumTopicDefaultIcons")))?.objects("stickers") ?? []
        show()
        LoomTransaction.flush()
    }
}

/// Any topic of a chat by what kind it is.
func openTopic(_ app: AppContext, _ chat: Int64, _ topic: SendOptions.Topic, at message: Int64? = nil) {
    switch topic {
    case .thread(let id): topics.openThread(chat: chat, message: id, at: message)
    case .forum(let id):
        Task { @MainActor in
            if await !topics.openForumTopic(chat, id, at: message) { app.modals.toast(app.strings("UnknownError", fallback: "An error occurred, please try again later.")) }
        }
    case .directMessages, .savedMessages:
        Task { @MainActor in
            topics.openPeerTopic(chat, topic, title: app.account.topics.topic(chat, topic).map { chatList.title($0) } ?? "", at: message)
        }
    }
}

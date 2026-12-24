import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// Where a chat's topics are shown inside it (TopicsPlace.resolve): by the forum's own setting, the chat list's width and
/// the choice kept for the chat.
func topicsPlace(_ app: AppContext, _ chat: Int64) -> TopicsPlace {
    guard app.account.topics.kind(chat) == .forum else { return .none }
    return .resolve(forum: app.pane.supergroup(chat), narrowList: app.shell.isCompact, saved: LocalSettings.shared.string(TopicsPlace.key(chat)))
}

/// The strip or the tabs with the open forum's topics (TopicStrip.swift). Called after installTopics.
func installTopicStrip(_ app: AppContext) {
    let view: LoomView
    do { view = try app.makeView("alkugram.chat.topics", libraries: Screens.declarations(["ui"])) } catch { fail("alkugram.chat.topics: \(error)") }
    let hosted = view.hostedLayers
    view.hostedLayers = { topicIcons.hostedLayer($0) ?? hosted?($0) }
    let strip = TopicStrip(account: app.account, strings: app.strings, view: view)
    strip.mutedInk = { app.palette.isMonochrome ? app.palette["underSelectedColor"].hex : "#ffffff" }
    app.shell.onTopicStrip = { size in view.runtime.set("h", .double(Double(size.height))) }
    app.shell.topicStrip = view
    PointerScript.views["topics"] = { [view] }
    func colors() {
        let c = app.palette["background"]
        view.runtime.set("tint", .list([.double(c.r), .double(c.g), .double(c.b), .double(0.4)]))
    }
    colors()
    app.onTheme { _ in colors(); strip.setNeedsUpdate() }

    let panels = app.pane.panels
    var updating = false
    func update() {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        let chat = app.pane.chatId
        // Under a post's comments, scheduled messages or Recent Actions the topics are not the chat's to switch.
        let open = app.pane.place == nil || app.history.thread.map { if case .forum = $0.topic { return !$0.scheduled }; return false } == true
        let place = chat == nil || !open ? .none : topicsPlace(app, chat!)
        strip.show(place == .none ? nil : chat)
        strip.selected = app.pane.place?.topic
        strip.place = place
        app.shell.showsTopicStrip = place == .strip
        app.history.topicRoom = place == .strip ? 80 : 0
        guard panels.topics != place else { return }
        panels.topics = place
        app.pane.update()
        layoutChatActions()
    }
    panels.topicTabs = { strip.tabs() }
    panels.onTopic = { name, value in
        if name == "move" {
            let places = value.split(separator: " ").compactMap { Int($0) }
            strip.act(name, places.map { .int($0) })
        } else { strip.act(name, [.string(value)]) }
    }
    strip.onTabs = { app.pane.update() }
    strip.onOpen = { topic in
        guard let chat = strip.chatId else { return }
        guard let topic else { if app.pane.place != nil { topics.leave() }; return }
        if app.pane.place?.topic != topic || app.pane.chatId != chat { openTopic(app, chat, topic) }
    }
    strip.onMenu = { topic in forumSidebar?.onMenu?(topic, (view.menuEvent ?? headerView.menuEvent)?.locationInWindow) }
    strip.onToggle = {
        guard let chat = strip.chatId else { return }
        LocalSettings.shared.set(TopicsPlace.key(chat), (strip.place == .tabs ? TopicsPlace.strip : .tabs).rawValue)
        update()
    }
    app.onChatLayout { update() }
    let split = app.shell.onSplit
    app.shell.onSplit = { split?(); update() }
    // An admin's change of the forum's layout; the open video chat, whose bar gives way to a button when everybody left.
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { event in
        raw?(event)
        switch event.type {
        case "updateSupergroup": update()
        case "updateGroupCall":
            guard let call = event.object("group_call"), call.int("id") == panels.call?.int("id") else { return }
            panels.call = call
            app.pane.update()
            layoutChatActions()
        default: break
        }
    }
    update()
}

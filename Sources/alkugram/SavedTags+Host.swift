import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// Saved Messages by tag (branch mac7-topics): the tags in a row under the search, a tag's messages as a topic of their
/// own, and a tag's menu, on that row and on a message (Filter by Tag, Edit Name, Remove Tag). Called by installTopics.
func installSavedTags(_ app: AppContext) {
    let view: LoomView
    do { view = try app.makeView("alkugram.saved.tags", libraries: Screens.declarations([])) } catch { fail("alkugram.saved.tags: \(error)") }
    let store = app.account.topics
    view.isHidden = true
    view.passesThroughUnpainted = true
    app.shell.overlays.insert(view, at: 0)

    func tag(_ key: String) -> TDObject? { shownTags().first { MessageReactions.key($0.object("tag")) == key } }
    /// The tags of what is shown: one chat's in Saved Messages, or all.
    func shownTopic() -> Int64 { if case .savedMessages(let id)? = app.history.thread?.topic { return id }; return 0 }
    func shownTags() -> [TDObject] { store.tags[shownTopic()] ?? store.tags[0] ?? [] }

    var searches = false, turning = false
    func update() {
        let isSaved = app.pane.chatId != nil && app.pane.chatId == app.account.store.myId
        if isSaved, app.pane.search != nil {
            // Asked for each time the search opens: other devices tag too.
            if !searches { searches = true; let topic = shownTopic(); Task { @MainActor in await store.loadTags(topic) } }
        } else { searches = false }
        // The tag's messages were left by the header's back button.
        if !turning, app.pane.search?.tag != nil, topics.savedTag == nil { app.pane.setSearchTag(nil) }
        let place = isSaved && app.shell.detail == nil ? app.pane.searchTagsFrame : nil
        view.isHidden = place == nil
        guard let place else { return }
        let chat = app.shell.chatFrame
        view.frame = place.offsetBy(dx: chat.minX, dy: chat.minY)
        view.runtime.set("width", .num(Double(place.width)))
        let premium = app.account.store.myId.flatMap { app.account.store.users[$0]?.isPremium } ?? (app.account.store.options["is_premium"] as? Bool ?? false)
        for (name, value) in SavedTagStrip.state(shownTags(), selected: topics.savedTag, premium: premium, palette: appTheme.palette, strings: { app.strings($0) }) { view.runtime.set(name, value) }
    }
    app.onChatLayout { update() }
    var lastPointer: CGPoint?
    let pointer = app.window.onPointer
    app.window.onPointer = { event in pointer?(event); lastPointer = app.shell.convert(event.locationInWindow, from: nil) }
    store.onChange { if $0 == app.account.store.myId { update() } }
    // A tag's messages are no topic of TDLib's: the search there is of all of Saved Messages.
    let place = app.pane.searchPlace
    app.pane.searchPlace = {
        guard app.history.thread?.topic == .savedMessages(0) else { return place?() }
        return app.history.thread.map { ($0.chatId, nil) }
    }

    app.pane.onSearchTag = { tag in
        turning = true
        defer { turning = false; update() }
        if let tag { if topics.savedTag != tag.key { topics.openTag(tag.key, name: tag.label) } } else if topics.savedTag != nil { topics.leave() }
    }
    func open(_ key: String) {
        // The tag goes into the search's field, and what is typed is looked for among the tag's messages.
        if app.pane.search == nil { app.pane.openSearch() }
        app.pane.setSearchTag(app.pane.search?.tag?.key == key ? nil : ChatFind.Tag(key: key, label: tag(key)?.string("label") ?? ""))
    }
    func rename(_ key: String) async {
        let old = tag(key)?.string("label") ?? ""
        guard let name = await app.modals.input(title: app.strings(old.isEmpty ? "Chat.Reaction.Context.AddLabel" : "Chat.Reaction.Context.EditTag"),
                                                placeholder: app.strings("Chat.Reaction.Context.EditTag.Info"), value: old, limit: 12, allowsEmpty: true), name != old else { return }
        do {
            _ = try await app.account.client.request(TDObject("setSavedMessagesTagLabel", ["tag": MessageReactions.type(key), "label": name]))
            await store.loadTags()
        } catch { app.modals.toast((error as? TDError)?.message ?? app.strings("UnknownError")) }
    }
    func menu(_ key: String, at point: CGPoint?, remove: (() -> Void)?) {
        let named = !(tag(key)?.string("label") ?? "").isEmpty
        var items = [MenuItem("filter", "Chat.Reaction.Context.FilterByTag", "Filter by Tag", icon: "menu_tag_filter"),
                     MenuItem("name", named ? "Chat.Reaction.Context.EditTag" : "Chat.Reaction.Context.AddLabel", "Edit Name", icon: "menu_tag_rename")]
        if remove != nil { items.append(MenuItem("remove", "Chat.Reaction.Context.RemoveTag", "Remove Tag", destructive: true, icon: "menu_tag_remove")) }
        app.showMenu(items, at: point) { id in
            switch id {
            case "filter": if topics.savedTag != key { open(key) }
            case "name": Task { @MainActor in await rename(key) }
            default: remove?()
            }
        }
    }
    view.onEmit = { name, args in
        if name == "unlock" || name == "premium" { return openPremiumPage() }
        guard let key = args.first?.asString else { return }
        if name == "pick" { open(key) } else { menu(key, at: view.menuEvent.map { app.shell.convert($0.locationInWindow, from: nil) }, remove: nil) }
    }
    app.actions.pickReaction = { key, message in
        guard message.chatId == app.account.store.myId else { return false }
        if store.tags[0] == nil { Task { @MainActor in await store.loadTags() } }
        menu(key, at: lastPointer) { 
            app.actions.react(key, big: false, chosen: true, message: message)
            if topics.savedTag == key { topics.pager?.drop(message.id) }
        }
        return true
    }
}

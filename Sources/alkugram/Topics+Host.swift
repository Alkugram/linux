import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

var forumSidebar: ForumSidebar?

/// Comments, reply threads and topics in this window (branch mac7-topics): where the history stands when one opens, its
/// paging, the way back, and its draft. `topics` (TopicNavigator) does the opening and keeps the composer to it.
func installTopics(_ app: AppContext) {
    forumSidebar = installForumSidebar(app)
    installTopicActions(app, forumSidebar!)
    installSavedTags(app)
    topics.readUpTo = { reading.readUpTo }
    topics.openChat = { app.openChat($0) }
    topics.log = { print("alkugram: \($0)") }
    topics.onNotice = { app.modals.toast($0) }
    topics.onDraft = { drafts.noteTopicDraft($0, $1, $2) }
    app.pane.panels.onBack = { topics.leave() }
    app.pane.onPlace = { _ in drafts.didOpen(app.pane.writeChatId, topic: app.pane.scheduledTopic) }
    topics.onPlace = { thread in
        // Nothing of the topic counts as read until the history stands where it opens.
        stopOpeningAtUnread()
        reading.isHeld = thread != nil
        historyScrolledUp = false
        forumSidebar?.selected = thread?.topic
        layoutChatActions()
    }
    topics.onLoaded = { thread, stand in
        print("alkugram: topic \(thread.topic) of chat \(thread.chatId): \(topics.pager?.ids.count ?? 0) messages, \(stand)")
        standInTopic(stand)
    }
    topics.onLeave = { thread in
        guard thread.postId != 0 else { return }
        app.after(0.1) {
            if let key = app.history.rows(forMessage: thread.postId).first { scrollHistory(toRow: key, offset: app.shell.chatFrame.height / 3) }
        }
    }
    app.actions.addMenu({ topics.menu($1, for: $0) }) { item, message in
        guard item == "replies" else { return false }
        topics.openThread(chat: message.chatId, message: message.id)
        return true
    }
    installSuggestedPosts(app)
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { update in raw?(update); topics.handle(update) }
    // Typing: a topic shows only what goes on in it.
    let activity = app.pane.activity
    app.pane.activity = { chat in
        guard let thread = app.history.thread else { return activity?(chat) }
        return activityText(thread.chatId, activities.activities(thread.chatId, in: thread.topic))
    }
    // Notifications name the topic, follow its own mute, and open it.
    if let notifier = desktopNotifier {
        notifier.policy.topics = app.account.topics
        notifier.policy.isTopicVisible = { chat, topic in
            window.isKeyWindow && app.pane.writeChatId == chat && (app.pane.place == nil || app.history.thread?.topic == topic)
        }
        notifier.onOpenTopic = { chat, topic in
            window.show()
            if app.pane.chatId != chat { app.openChat(chat) }
            openTopic(app, chat, topic)
        }
    }
    chatList.rowWidth = { listView.bounds.width }
    var told: Set<Int64> = []
    app.account.topics.onChange { chat in
        // The list's lines with topics' names: many topics at once are one update.
        if told.isEmpty { DispatchQueue.main.async { told = []; chatList.setNeedsUpdate() } }
        told.insert(chat)
    }
    if let demo = app.demo { app.after(0) { DemoTopics.install(demo, account: app.account) } }
}

/// Puts the history where a topic opens, then lets its messages be read.
private func standInTopic(_ stand: TopicNavigator.Stand) {
    let pager = topics.pager
    func finish() {
        reading.isHeld = false
        reading.setNeedsUpdate()
        loadNewerInTopic()
    }
    func settle(_ tries: Int, stood: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard topics.pager === pager, pager != nil else { return }
            guard tries > 0 else { finish(); return }
            guard let viewport = historyViewport(), !viewport.rows.isEmpty else { settle(tries - 1, stood: 0); return }
            if stand == .unread, let key = history.unreadRowKey, viewport.rows.contains(where: { $0.key == key }) {
                if !viewport.stands(at: key) { scrollHistory(toRow: key, offset: history.topInset); settle(tries - 1, stood: 0); return }
            } else if let key = history.bottomRowKey, stood == 0 {
                scrollHistory(toRow: key, offset: shell.chatFrame.height - history.bottomInset)
            }
            // Past the moment scrollHistory lets the history go again.
            if stood < 3 { settle(tries - 1, stood: stood + 1); return }
            finish()
        }
    }
    if case .message(let id) = stand {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            guard topics.pager === pager else { return }
            revealMessage(id)
            finish()
        }
    } else {
        settle(30, stood: 0)
    }
}

func loadOlderInTopic() {
    guard !reading.isHeld, let pager = topics.pager, pager.hasOlder else { return }
    Task { @MainActor in
        let count = await pager.loadOlder()
        if count > 0 { print("alkugram: \(count) older messages of the topic") }
    }
}

func loadNewerInTopic() {
    guard !reading.isHeld, let pager = topics.pager, pager.hasNewer, let scroll = historyView.firstScroll(),
          scroll.maxScrollOffset - scroll.scrollOffset.y < 600 else { return }
    Task { @MainActor in
        await pager.loadNewer {
            guard topics.pager === pager, let place = historyView.scrollPosition() else { return }
            historyView.setScrollPosition(place)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { historyView.setScrollPosition(nil) }
        }
    }
}

func showNewestInTopic() {
    guard let pager = topics.pager else { return }
    Task { @MainActor in
        guard await pager.showNewest(), topics.pager === pager else { return }
        try? await Task.sleep(nanoseconds: 100_000_000)
        if topics.pager === pager, let key = history.bottomRowKey { scrollHistory(toRow: key, offset: shell.chatFrame.height - history.bottomInset) }
    }
}

/// A message of the shown topic, loaded with those around it when it is not there yet.
func revealInTopic(_ id: Int64, show: @escaping () -> Void) {
    guard let pager = topics.pager else { return }
    if pager.ids.contains(id) { show(); return }
    Task { @MainActor in
        guard await pager.jump(to: id), topics.pager === pager else { print("alkugram: message \(id) is not in the topic"); return }
        try? await Task.sleep(nanoseconds: 200_000_000)
        if topics.pager === pager { show() }
    }
}

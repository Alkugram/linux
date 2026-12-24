import AlkuCore
import Foundation
import TDClient

/// Opens and leaves the parts of a chat that have a history of their own: a post's comments, a message's replies, a
/// forum topic, a person's messages to a channel, a chat's messages in Saved Messages. The history, the header and the
/// composer change in one step (`enter`, `leave`), and an answer that comes after the user went elsewhere is dropped,
/// so what is shown and where the composer writes are always the same place.
public final class TopicNavigator {
    let account: Account
    unowned let history: ChatHistoryLibrary
    unowned let pane: ChatPaneLibrary
    let strings: Strings
    /// Shows a chat in the history and the pane (the app's own way to open one).
    public var openChat: (Int64) -> Void = { _ in }
    /// The shown topic got its first messages: the message to stand at, its first unread one, or nil for the newest.
    public var onLoaded: ((HistoryThread, Stand) -> Void)?
    /// Another topic is shown, or none.
    public var onPlace: ((HistoryThread?) -> Void)?
    /// The topic was left for its chat (the post its comments belong to is still known).
    public var onLeave: ((HistoryThread) -> Void)?
    /// Something could not be opened.
    public var onNotice: ((String) -> Void)?
    public var log: (String) -> Void = { _ in }
    /// The drafts the server keeps for topics.
    public var onDraft: ((Int64, SendOptions.Topic, TDObject?) -> Void)?

    public enum Stand: Equatable { case newest, unread, message(Int64) }

    /// The shown topic's messages.
    public private(set) var pager: TopicPager?
    /// Counts every change of place: what was asked before one is not for the place after it.
    private var turn = 0

    public init(account: Account, history: ChatHistoryLibrary, pane: ChatPaneLibrary, strings: Strings) {
        self.account = account
        self.history = history
        self.pane = pane
        self.strings = strings
        pane.onReset = { [weak self] in self?.left() }
    }

    /// The chat was switched: its topic went with it.
    private func left() {
        turn += 1
        scheduledOver = nil
        let had = pager != nil
        pager = nil
        if had { onPlace?(nil) }
    }

    public var topic: SendOptions.Topic? { history.thread?.topic }
    /// The shown topic's unread messages.
    public var unread: Int {
        guard let thread = history.thread else { return 0 }
        if case .thread = thread.topic {
            // TDLib counts a thread's unread messages only when it is opened.
            let read = max(thread.unreadAfter, readUpTo())
            return read == 0 ? 0 : thread.ids.subtracting(thread.rootIds).filter { $0 > read }.count
        }
        return account.topics.topic(thread.chatId, thread.topic)?.unread ?? 0
    }
    /// The newest message read since the thread was opened (ReadingController).
    public var readUpTo: () -> Int64 = { 0 }

    // MARK: Opening

    /// Shows a topic of the open chat (or of another one, which is opened first) at its newest messages, its first
    /// unread one, or a message.
    public func enter(_ thread: HistoryThread, title: (String, String), at stand: Stand = .newest, pager made: TopicPager? = nil) {
        if pane.chatId != thread.channelId { openChat(thread.channelId) }
        guard pane.chatId == thread.channelId else { return }
        turn += 1
        let turn = turn
        let pager = made ?? TopicPager(account: account, chat: thread.chatId, topic: thread.topic,
                                       post: thread.isComments ? (thread.channelId, thread.postId) : nil, roots: thread.rootIds)
        self.pager = pager
        pager.willInsert = { [weak self] chat in self?.history.pager.protect(chat) }
        pager.onChange = { [weak self, weak pager] in
            guard let self, let pager, self.pager === pager else { return }
            self.history.updateThread { $0.ids = pager.ids }
        }
        history.showThread(thread)
        pane.setPlace(thread.isComments ? .comments(chat: thread.chatId, thread: thread.threadId) : .topic(thread.topic))
        pane.setThread(title)
        onPlace?(thread)
        Task { @MainActor [weak self] in
            var stand = stand
            switch stand {
            case .message(let id): if await !pager.jump(to: id) { stand = .newest; await pager.showNewest() }
            case .unread where thread.unreadAfter > 0: await pager.jump(to: thread.unreadAfter, before: 20, after: 60)
            default: stand = .newest; await pager.showNewest()
            }
            guard let self, turn == self.turn, let shown = self.history.thread else { return }
            self.onLoaded?(shown, stand)
        }
    }

    /// The topic whose scheduled messages are shown, with its title: Back leads there.
    private var scheduledOver: (thread: HistoryThread, title: (String, String))?

    /// The scheduled messages of what is open: the chat, a post's comments, a topic (ChatScheduleController).
    public func openScheduled(title: String) {
        guard let open = pane.chatId, let chat = pane.writeChatId, history.thread?.scheduled != true else { return }
        let topic = pane.scheduledTopic
        scheduledOver = history.thread.map { ($0, pane.panels.thread.map { ($0.title, $0.status) } ?? ("", "")) }
        turn += 1
        pager = nil
        history.showThread(.scheduled(open, home: chat, topic: topic))
        pane.setPlace(.scheduled)
        pane.setThread((title, ""))
        account.loadScheduled(chat)
    }

    /// Back from the topic to its chat.
    public func leave() {
        guard let thread = history.thread else { return }
        if thread.scheduled, let over = scheduledOver {
            scheduledOver = nil
            return enter(over.thread, title: over.title)
        }
        turn += 1
        pager = nil
        history.show(thread.channelId)
        pane.setPlace(nil)
        pane.setThread(nil)
        onPlace?(nil)
        onLeave?(thread)
    }

    // MARK: Comments and replies

    /// A channel post's comments, or a group message's replies (getMessageThread: a read). `message` is one to stand at;
    /// `otherwise` runs when there is no such thread.
    public func openThread(chat: Int64, message id: Int64, at message: Int64? = nil, otherwise: (() -> Void)? = nil) {
        turn += 1
        let turn = turn, from = (pane.chatId, pane.place)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let info = try? await self.account.client.request(TDObject("getMessageThread", ["chat_id": chat, "message_id": id]))
            // Meanwhile another chat or topic may have been opened: this answer is not for it.
            guard turn == self.turn, from.0 == self.pane.chatId, from.1 == self.pane.place else { return }
            guard let info, info.type == "messageThreadInfo", let home = info.int("chat_id"), let threadId = info.int("message_thread_id"), threadId != 0 else {
                self.log("message \(id) has no thread")
                if let otherwise { otherwise(); return }
                self.onNotice?(self.strings("UnknownError", fallback: "An error occurred, please try again later."))
                return
            }
            if self.account.store.chats[home] == nil, let found = try? await self.account.client.request(TDObject("getChat", ["chat_id": home])), found.type == "chat" {
                self.account.store.apply(TDObject("updateNewChat", ["chat": found.fields]))
            }
            guard turn == self.turn, from.0 == self.pane.chatId, from.1 == self.pane.place else { return }
            self.show(chat: chat, message: id, home: home, threadId: threadId, info: info, at: message)
        }
    }

    /// A message's menu gets "View N Replies" (or Comments, for a post's copy in its discussion group), before Pin, as
    /// ChatMessageMenuItems puts it; not inside a topic.
    public func menu(_ items: [MenuItem], for message: HistoryMessage) -> [MenuItem] {
        guard history.thread == nil, let count = message.channel?.replies, count > 0, message.channelPost != true,
              account.store.chats[message.chatId]?.type == "chatTypeSupergroup" else { return items }
        let key = "Message.Context." + (isPostCopy(message) ? "ViewComments" : "ViewReplies")
        let item = MenuItem("replies", "", strings.plural(key, count), icon: "menu_view_replies")
        var items = items
        let place = items.firstIndex { ["edit", "pin", "unpin", "forward", "select"].contains($0.id) } ?? items.count
        items.insert(item, at: place)
        return items
    }

    private func isPostCopy(_ message: HistoryMessage) -> Bool {
        guard let sender = message.senderChatId, sender != message.chatId, let chat = account.store.chats[sender] else { return false }
        return chat.raw.object("type")?.bool("is_channel") == true
    }

    // MARK: Forum topics

    /// A forum's topic. False when it is gone.
    @MainActor @discardableResult
    public func openForumTopic(_ chat: Int64, _ id: Int, at message: Int64? = nil) async -> Bool {
        turn += 1
        let turn = turn
        guard let topic = try? await account.client.request(TDObject("getForumTopic", ["chat_id": chat, "forum_topic_id": id])), topic.type == "forumTopic" else { return false }
        account.topics.insert(topic, chat)
        // Something else was opened meanwhile: that is where the user wants to be.
        guard turn == self.turn else { return true }
        var thread = HistoryThread(channelId: chat, postId: 0, chatId: chat, threadId: Int64(id), rootIds: [], ids: [], replyCount: 0, topic: .forum(id))
        thread.unreadAfter = (topic.int("unread_count") ?? 0) > 0 ? topic.int("last_read_inbox_message_id") ?? 0 : 0
        thread.readOutbox = topic.int("last_read_outbox_message_id")
        onDraft?(chat, thread.topic, topic.object("draft_message"))
        enter(thread, title: (topic.object("info")?.string("name") ?? "", account.store.chats[chat]?.title ?? ""),
              at: message.map { .message($0) } ?? (thread.unreadAfter > 0 ? .unread : .newest))
        return true
    }

    /// A person's messages to a channel, or a chat's in Saved Messages.
    @MainActor
    public func openPeerTopic(_ chat: Int64, _ topic: SendOptions.Topic, title: String, at message: Int64? = nil) {
        var thread = HistoryThread(channelId: chat, postId: 0, chatId: chat, threadId: 0, rootIds: [], ids: [], replyCount: 0, topic: topic)
        let known = account.topics.topic(chat, topic)
        thread.unreadAfter = (known?.unread ?? 0) > 0 ? known?.readInbox ?? 0 : 0
        if case .directMessages = topic { thread.readOutbox = known?.readOutbox }
        if ChatPaneLibrary.Place.topic(topic).sendTopic != nil { onDraft?(chat, topic, known?.draft) }
        let place = chat == account.store.myId ? strings("Peer.SavedMessages") : account.store.chats[chat]?.title ?? ""
        enter(thread, title: (title, place), at: message.map { .message($0) } ?? (thread.unreadAfter > 0 ? .unread : .newest))
    }

    /// The tag whose messages are shown (MessageReactions' key).
    public var savedTag: String? { history.thread?.topic == .savedMessages(0) ? tag : nil }
    private var tag = ""

    /// Saved Messages with a tag, shown like a chat of theirs.
    public func openTag(_ key: String, name: String) {
        guard let me = account.store.myId else { return }
        let client = account.client, type = MessageReactions.type(key)
        let pager = TopicPager(account: account, chat: me, topic: .savedMessages(0)) { from, offset, limit in
            let result = try? await client.request(TDObject("searchSavedMessages", ["saved_messages_topic_id": 0, "tag": type, "query": "", "from_message_id": from,
                                                                                   "offset": offset, "limit": limit]))
            return result?.type == "foundChatMessages" ? result?.objects("messages") : nil
        }
        pager.takes = { message in
            (message.object("interaction_info")?.object("reactions")?.objects("reactions") ?? []).contains { MessageReactions.key($0.object("type")) == key && $0.bool("is_chosen") }
        }
        tag = key
        // A custom emoji has no text of its own for the title.
        let emoji = Int64(key) == nil ? key : ""
        let title = [emoji, name].filter { !$0.isEmpty }.joined(separator: " ")
        // From one tag to another the topic is the same: the place is left first.
        if history.thread?.topic == .savedMessages(0) { leave() }
        enter(HistoryThread(channelId: me, postId: 0, chatId: me, threadId: 0, rootIds: [], ids: [], replyCount: 0, topic: .savedMessages(0)),
              title: (title.isEmpty ? strings("ChatHeader.Search.AddTags", fallback: "Tags") : title, strings("Peer.SavedMessages")), pager: pager)
    }

    /// The topic's row changed: its name in the header, and how far others have read.
    public func topicChanged(_ chat: Int64, title: (TopicSummary) -> String) {
        guard let thread = history.thread, thread.chatId == chat, let topic = account.topics.topic(chat, thread.topic) else { return }
        if (thread.readOutbox ?? 0) < topic.readOutbox { history.updateThread { $0.readOutbox = topic.readOutbox } }
        let name = title(topic)
        if !name.isEmpty, let shown = pane.panels.thread { pane.setThread((name, shown.status)) }
    }

    private func show(chat: Int64, message id: Int64, home: Int64, threadId: Int64, info: TDObject, at message: Int64?) {
        let roots = info.objects("messages")
        history.pager.protect(home)
        account.history.insert(roots)
        let reply = info.object("reply_info")
        let count = Int(reply?.int("reply_count") ?? 0)
        let rootIds = Set(roots.compactMap { $0.int("id") })
        var thread = HistoryThread(channelId: chat, postId: id, chatId: home, threadId: threadId, rootIds: rootIds, ids: [], replyCount: count)
        // A thread never opened has no read mark: everything in it is new, and it opens at its start or end alike.
        let unread = info.int("unread_message_count") ?? 0
        thread.unreadAfter = unread > 0 ? reply?.int("last_read_inbox_message_id") ?? 0 : 0
        thread.readOutbox = reply?.int("last_read_outbox_message_id")
        onDraft?(home, thread.topic, info.object("draft_message"))
        enter(thread, title: title(thread), at: message.map { .message($0) } ?? (thread.unreadAfter > 0 ? .unread : .newest))
        log("thread of \(id): \(count) replies in chat \(home)")
    }

    /// The header of comments and replies (ChatHeaderBubblesView): "Discussion" over "N Comments" or "N Replies".
    func title(_ thread: HistoryThread) -> (String, String) {
        let key = "Chat.Title." + (thread.isComments ? "Comments" : "Replies")
        return (strings("Chat.Title.Discussion", fallback: "Discussion"),
                thread.replyCount == 0 ? strings(key + "_ZeroValueHolder", fallback: thread.isComments ? "Comments" : "Replies") : strings.plural(key, thread.replyCount))
    }

    // MARK: Updates

    /// Call it with every update after the store has it.
    public func handle(_ update: TDObject) {
        let before = pager?.ids.count
        pager?.handle(update)
        guard let thread = history.thread else { return }
        switch update.type {
        case "updateNewMessage":
            guard case .thread = thread.topic, let now = pager?.ids.count, let before, now > before else { return }
            history.updateThread { $0.replyCount += 1 }
            if let thread = history.thread { pane.setThread(title(thread)) }
        case "updateMessageInteractionInfo":
            // A thread's counters are those of its first message, or of the post.
            guard case .thread = thread.topic, let chat = update.int("chat_id"), let id = update.int("message_id"),
                  chat == thread.chatId && thread.rootIds.contains(id) || chat == thread.channelId && id == thread.postId,
                  let reply = update.object("interaction_info")?.object("reply_info") else { return }
            history.updateThread {
                $0.replyCount = Int(reply.int("reply_count") ?? 0)
                $0.readOutbox = max($0.readOutbox ?? 0, reply.int("last_read_outbox_message_id") ?? 0)
            }
            if let thread = history.thread { pane.setThread(title(thread)) }
        default: break
        }
    }
}

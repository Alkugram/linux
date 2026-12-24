import Foundation
import TDClient

/// The loaded messages of one topic: a post's comments, a message's replies, a forum topic, a person's messages to a
/// channel, a chat's or a tag's messages in Saved Messages. The store keeps messages by chat; this knows which of them
/// belong to the topic and lie side by side, and loads older and newer ones around them.
public final class TopicPager {
    /// The messages from one on: `offset` 0 for it and older ones, negative for that many newer ones too.
    public typealias Fetch = (_ from: Int64, _ offset: Int, _ limit: Int) async -> [TDObject]?

    unowned let account: Account
    /// The chat the messages are in, and the topic there.
    public let chat: Int64
    public let topic: SendOptions.Topic
    /// Messages that come before the rest (a post's copy): shown once the topic's start is.
    public let roots: Set<Int64>
    private let fetch: Fetch
    /// Whether a new message belongs here; by default one with this topic.
    public var takes: (TDObject) -> Bool

    /// The shown messages, side by side, and whether they reach the topic's start and its newest message.
    public var ids: Set<Int64> { hasOlder ? loaded : loaded.union(roots) }
    private var loaded: Set<Int64> = []
    public private(set) var hasOlder = true
    public private(set) var hasNewer = false
    /// Told the chat before some of its messages are put in the store (HistoryPager.protect).
    public var willInsert: ((Int64) -> Void)?
    /// Told after `ids` changed.
    public var onChange: (() -> Void)?
    private var loadingOlder = false
    private var loadingNewer = false
    /// Counts jumps: a page asked for before one does not belong after it.
    private var turn = 0
    static let page = 40

    public init(account: Account, chat: Int64, topic: SendOptions.Topic, roots: Set<Int64> = [], fetch: @escaping Fetch) {
        self.account = account
        self.chat = chat
        self.topic = topic
        self.roots = roots
        self.fetch = fetch
        takes = { SendOptions.Topic($0.object("topic_id")) == topic }
    }

    /// A topic's own history. A post's comments are asked for by the post (`post`: its channel and id).
    public convenience init(account: Account, chat: Int64, topic: SendOptions.Topic, post: (chat: Int64, message: Int64)? = nil, roots: Set<Int64> = []) {
        let client = account.client
        self.init(account: account, chat: chat, topic: topic, roots: roots) { from, offset, limit in
            var fields: [String: Any] = ["from_message_id": from, "offset": offset, "limit": limit]
            let method: String
            switch topic {
            case .thread(let id):
                method = "getMessageThreadHistory"
                fields["chat_id"] = post?.chat ?? chat
                fields["message_id"] = post?.message ?? id
            case .forum(let id):
                method = "getForumTopicHistory"
                fields["chat_id"] = chat
                fields["forum_topic_id"] = id
            case .directMessages(let id):
                method = "getDirectMessagesChatTopicHistory"
                fields["chat_id"] = chat
                fields["topic_id"] = id
            case .savedMessages(let id):
                method = "getSavedMessagesTopicHistory"
                fields["saved_messages_topic_id"] = id
            }
            guard let result = try? await client.request(TDObject(method, fields)), result.type == "messages" else { return nil }
            return result.objects("messages")
        }
    }

    /// Asks again while TDLib answers with only the few messages it has at hand.
    private func load(_ from: Int64, offset: Int, limit: Int) async -> [TDObject]? {
        guard var messages = await fetch(from, offset, limit) else { return nil }
        for _ in 0..<2 where !messages.isEmpty && messages.count < limit / 2 {
            guard let again = await fetch(from, offset, limit), again.count > messages.count else { break }
            messages = again
        }
        return messages
    }

    /// Messages still being sent: their ids say nothing of where the server's ones begin and end.
    private var pending: Set<Int64> = []
    private var lower: Int64? { loaded.subtracting(pending).min() }
    private var upper: Int64? { loaded.subtracting(pending).max() }

    private func take(_ messages: [TDObject]) {
        // The chat's own history, if it is opened later, must not take these for all there is.
        willInsert?(chat)
        // TDLib puts the first message (a post's copy) on the page of its replies: nothing is older than it.
        if messages.contains(where: { roots.contains($0.int("id") ?? 0) }) { hasOlder = false }
        loaded.formUnion(messages.compactMap { $0.int("id") }.filter { !roots.contains($0) })
        onChange?()
        account.history.insert(messages)
    }

    /// The newest messages (the first page of a topic, or back from its past). False when they did not come.
    @MainActor @discardableResult
    public func showNewest() async -> Bool {
        turn += 1
        let turn = turn
        guard let messages = await load(0, offset: 0, limit: Self.page), turn == self.turn else { return false }
        if hasNewer { loaded = pending }
        hasNewer = false
        if messages.isEmpty { hasOlder = false }
        take(messages)
        // A topic that fits the window has nothing to scroll: its start is looked for at once.
        if messages.count < Self.page { await loadOlder() }
        return true
    }

    /// The messages around one. False when it is not in the topic (or nothing came).
    @MainActor @discardableResult
    public func jump(to id: Int64, before: Int = 20, after: Int = 20) async -> Bool {
        if ids.contains(id), before == 20, after == 20 { return true }
        turn += 1
        let turn = turn
        guard let messages = await load(id, offset: -after, limit: before + after), turn == self.turn else { return false }
        let new = Set(messages.compactMap { $0.int("id") })
        guard let low = new.min(), let high = new.max() else { return false }
        // What touches the shown messages joins them; otherwise it takes their place.
        if let lower, let upper, low <= upper, high >= lower {} else {
            loaded = []
            hasOlder = true
            hasNewer = after == 0 || new.contains { $0 > id }
        }
        take(messages)
        if messages.count < before + after { await loadOlder() }
        return new.contains(id) || roots.contains(id)
    }

    /// The page above the shown messages; how many came.
    @MainActor @discardableResult
    public func loadOlder() async -> Int {
        guard hasOlder, !loadingOlder, let lower else { return 0 }
        loadingOlder = true
        defer { loadingOlder = false }
        let turn = turn
        guard let answer = await load(lower, offset: 0, limit: Self.page), turn == self.turn else { return 0 }
        let older = answer.filter { ($0.int("id") ?? .max) < lower }
        if older.isEmpty { hasOlder = false; onChange?(); return 0 }
        take(older)
        return older.count
    }

    /// The page below the shown messages. `before` runs just before the rows change, to keep the place on screen.
    @MainActor
    public func loadNewer(before: () -> Void = {}) async {
        guard hasNewer, !loadingNewer, let upper else { return }
        loadingNewer = true
        defer { loadingNewer = false }
        let turn = turn
        guard let answer = await load(upper, offset: 1 - Self.page, limit: Self.page), turn == self.turn else { return }
        let newer = answer.filter { ($0.int("id") ?? 0) > upper }
        before()
        if newer.isEmpty { hasNewer = false; onChange?() } else { take(newer) }
    }

    /// A message no longer belongs here (its tag was taken off).
    public func drop(_ id: Int64) { if loaded.remove(id) != nil { onChange?() } }

    /// Call it with every update after the store has it: new messages of the topic join the shown ones, unless the
    /// past is shown (then they are below, for `loadNewer`).
    public func handle(_ update: TDObject) {
        guard let message = update.object("message"), message.int("chat_id") == chat, let id = message.int("id") else { return }
        // One waiting to be sent is not among the topic's messages (`Account.scheduled` has it).
        guard message.object("scheduling_state") == nil else { return }
        switch update.type {
        case "updateNewMessage":
            guard takes(message), !hasNewer, loaded.insert(id).inserted else { return }
            if message.object("sending_state") != nil { pending.insert(id) }
            // The store keeps new messages only for chats it knows.
            willInsert?(chat)
            if !account.history.messages(chat).contains(where: { $0.id == id }) { account.history.insert([message]) }
            onChange?()
        case "updateMessageSendSucceeded", "updateMessageSendFailed":
            guard let old = update.int("old_message_id"), loaded.remove(old) != nil else { return }
            pending.remove(old)
            loaded.insert(id)
            onChange?()
        default: break
        }
    }
}

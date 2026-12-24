import AlkuCore
import Foundation
import TDClient

/// Demo mode's threads and topics, answered as TDLib would: the comments of AlkuGram News' posts (as many as each post
/// says it has) and a reply thread in Linux Porting. What is sent into one stays there when it is opened again.
public final class DemoTopics {
    unowned let demo: DemoServer
    let account: Account
    let now: Int
    /// Messages by chat and topic, oldest first.
    var messages: [String: [TDObject]] = [:]
    /// The forum's topics, and what of the other two lists is told (DemoForums.swift).
    var forumTopics: [Int: ForumTopic] = [:]
    var toldDirect = false, toldSaved = false
    var savedTopics: [Int64] = [], pinnedSaved: Set<Int64> = []
    var tagLabels: [String: String] = [:]
    /// Threads by their first message's chat and id: the discussion's chat, its root and the root's messages.
    private var threads: [String: (chat: Int64, root: Int64, roots: [TDObject])] = [:]

    static func key(_ chat: Int64, _ topic: SendOptions.Topic) -> String { "\(chat) \(topic)" }

    @discardableResult
    public static func install(_ demo: DemoServer, account: Account, now: Int = Int(Date().timeIntervalSince1970)) -> DemoTopics {
        let topics = DemoTopics(demo, account, now)
        demo.topics = topics
        topics.installThreads()
        topics.installForums()
        topics.installCommunity()
        return topics
    }

    private init(_ demo: DemoServer, _ account: Account, _ now: Int) {
        self.demo = demo
        self.account = account
        self.now = now
        let sent = demo.onSent
        demo.onSent = { [weak self] message in
            sent?(message)
            guard let self, let chat = message.int("chat_id"), let topic = SendOptions.Topic(message.object("topic_id")) else { return }
            self.add(message, chat, topic)
            if case .directMessages(let person) = topic { self.tellDirect(person) }
            if case .savedMessages(let id) = topic { self.tellSaved(id) }
        }
    }

    func add(_ message: TDObject, _ chat: Int64, _ topic: SendOptions.Topic) { messages[Self.key(chat, topic), default: []].append(message) }
    func list(_ chat: Int64, _ topic: SendOptions.Topic) -> [TDObject] { messages[Self.key(chat, topic)] ?? [] }

    func message(_ id: Int64, _ chat: Int64, _ topic: SendOptions.Topic?, _ text: String, ago: Int, from sender: Int64, _ more: [String: Any] = [:]) -> TDObject {
        var fields: [String: Any] = [
            "@type": "message", "id": id, "chat_id": chat, "date": now - ago, "is_outgoing": sender == 1000,
            "sender_id": ["@type": "messageSenderUser", "user_id": sender] as [String: Any],
            "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": text, "entities": [] as [Any]] as [String: Any]] as [String: Any],
        ]
        if let topic { fields["topic_id"] = topic.td }
        return TDObject(fields.merging(more) { $1 })
    }

    /// A page as TDLib's history methods answer it: newest first, `offset` newer ones before `from`.
    static func page(_ all: [TDObject], _ request: TDObject) -> TDObject {
        let from = request.int("from_message_id") ?? 0, offset = Int(request.int("offset") ?? 0), limit = Int(request.int("limit") ?? 0)
        let list = Array(all.sorted { ($0.int("id") ?? 0) > ($1.int("id") ?? 0) })
        let start = from == 0 ? 0 : list.firstIndex { ($0.int("id") ?? 0) <= from } ?? list.count
        let first = max(0, start + offset), end = min(list.count, max(first, start + offset + limit))
        return TDObject("messages", ["total_count": list.count, "messages": first < end ? list[first..<end].map(\.fields) : []])
    }

    static let notFound = TDObject("error", ["code": 404, "message": "Not Found"])
    static let people: [Int64] = [2001, 2002, 2003, 2005, 2006]
    static let lines = ["Works here too", "Which distribution is that?", "Fedora, with GNOME", "Same on KDE, no surprises", "How big is the build?", "About as big as the Mac one",
                        "Good to know", "Does it keep its place after a restart?", "It does, and the drafts too", "Then I will try it tonight"]

    // MARK: Threads

    private func installThreads() {
        demo.server.on("getMessageThread") { [weak self] request in
            guard let self, let chat = request.int("chat_id"), let id = request.int("message_id"), let thread = self.thread(chat, id) else { return Self.notFound }
            let replies = self.list(thread.chat, .thread(thread.root))
            return TDObject("messageThreadInfo", [
                "chat_id": thread.chat, "message_thread_id": thread.root, "unread_message_count": 0, "messages": thread.roots.map(\.fields),
                "reply_info": ["@type": "messageReplyInfo", "reply_count": replies.count, "last_read_inbox_message_id": replies.last?.int("id") ?? 0,
                               "last_read_outbox_message_id": replies.last?.int("id") ?? 0, "last_message_id": replies.last?.int("id") ?? 0] as [String: Any],
            ])
        }
        demo.server.on("getMessageThreadHistory") { [weak self] request in
            guard let self, let chat = request.int("chat_id"), let id = request.int("message_id"), let thread = self.thread(chat, id) else { return Self.notFound }
            return Self.page(self.list(thread.chat, .thread(thread.root)), request)
        }
    }

    private func thread(_ chat: Int64, _ id: Int64) -> (chat: Int64, root: Int64, roots: [TDObject])? {
        let name = "\(chat):\(id)"
        if let thread = threads[name] { return thread }
        guard let post = account.history.messages(chat).first(where: { $0.id == id }) else { return nil }
        if chat == 4001 {
            let made = DemoInteract.thread(post: post, now: now), root = made.root.int("id") ?? 0
            let topic = SendOptions.Topic.thread(root)
            // Older comments first, then the three written ones, as many as the post counts.
            let count = post.channel?.replies ?? 0
            let older = (0..<max(0, count - made.comments.count)).map { n in
                message(root + Int64(n + 1), DemoInteract.discussion, topic, "\(n + 1). \(Self.lines[n % Self.lines.count])", ago: now - post.date - 60 - n * 20, from: Self.people[n % Self.people.count])
            }
            for item in older { add(item, DemoInteract.discussion, topic) }
            for (n, item) in made.comments.suffix(count).enumerated() {
                var fields = item.fields
                fields["id"] = root + Int64(older.count + n + 1)
                fields["topic_id"] = topic.td
                add(TDObject(fields), DemoInteract.discussion, topic)
            }
            threads[name] = (DemoInteract.discussion, root, [made.root])
        } else if let count = post.channel?.replies, count > 0 {
            let topic = SendOptions.Topic.thread(id)
            for n in 0..<count { add(message(60_000 + Int64(n), chat, topic, Self.lines[n % Self.lines.count], ago: 1_000 - n * 30, from: Self.people[n % Self.people.count]), chat, topic) }
            threads[name] = (chat, id, [message(id, chat, topic, post.text, ago: now - post.date, from: post.senderUserId ?? 0, [
                "interaction_info": ["@type": "messageInteractionInfo", "view_count": 0, "forward_count": 0, "reply_info": ["@type": "messageReplyInfo", "reply_count": count] as [String: Any]] as [String: Any]])])
        }
        return threads[name]
    }
}

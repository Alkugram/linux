@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// Where messages go while a topic is shown, and what of it is loaded. The server answers when a test lets it.
final class TopicTests: XCTestCase {
    final class Fixture {
        let server = FakeTDServer()
        let account: Account
        let pane: ChatPaneLibrary
        let history: ChatHistoryLibrary
        let topics: TopicNavigator
        static let channel: Int64 = -200, group: Int64 = -300, forum: Int64 = -400
        static let post: Int64 = 5 << 20, root: Int64 = 100 << 20
        /// The replies in the thread of `root`, as numbers over it.
        var replies = Array(1...130)
        var draft: String { pane.field.text }

        init() {
            let client = TDClient(fake: server)
            client.deliver = { $0() }
            account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("topics-\(UUID().uuidString)"),
                                                    testDC: true, credentials: .tdlibSampleForTestDC), client: client)
            account.setRunMode(shot: false, demo: false)
            let strings = Strings(language: "en"), palette = Palette.builtIn("day")!
            let avatars = Avatars(account: account, palette: palette, scale: 1)
            pane = ChatPaneLibrary(account: account, avatars: avatars, strings: strings)
            history = ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: strings)
            topics = TopicNavigator(account: account, history: history, pane: pane, strings: strings)
            topics.openChat = { [history, pane] in history.show($0); pane.show($0) }
            for (id, supergroup, channel) in [(Self.channel, 2, true), (Self.group, 3, false), (Self.forum, 4, false)] as [(Int64, Int, Bool)] {
                account.store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": supergroup, "is_channel": channel, "is_forum": id == Self.forum,
                                                                                "status": ["@type": id == Self.channel ? "chatMemberStatusCreator" : "chatMemberStatusMember"]]]))
                account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": id, "title": "c\(id)",
                                                                      "type": ["@type": "chatTypeSupergroup", "supergroup_id": supergroup, "is_channel": channel]]]))
            }
            account.onRawUpdate = { [topics] in topics.handle($0) }
            server.on("getMessageThread") { [unowned self] request in
                TDObject("messageThreadInfo", [
                    "chat_id": Self.group, "message_thread_id": Self.root, "unread_message_count": 0, "messages": [self.message(0, thread: false).fields],
                    "reply_info": ["@type": "messageReplyInfo", "reply_count": self.replies.count],
                ])
            }
            server.on("getMessageThreadHistory") { [unowned self] in DemoTopics.page(self.replies.map { self.message($0) }, $0) }
            server.on("getForumTopic") { TDObject("forumTopic", ["info": ["@type": "forumTopicInfo", "name": "t\($0.int("forum_topic_id") ?? 0)"]]) }
            server.on("getForumTopicHistory") { request in
                let topic = Int(request.int("forum_topic_id") ?? 0)
                return DemoTopics.page((1...5).map { Self.forumMessage(topic, $0) }, request)
            }
        }

        func message(_ n: Int, thread: Bool = true, _ more: [String: Any] = [:]) -> TDObject {
            var fields: [String: Any] = ["@type": "message", "id": Self.root + Int64(n) << 20, "chat_id": Self.group, "date": n,
                                         "sender_id": ["@type": "messageSenderUser", "user_id": 7],
                                         "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "r\(n)"]]]
            if thread { fields["topic_id"] = ["@type": "messageTopicThread", "message_thread_id": Self.root] }
            return TDObject(fields.merging(more) { $1 })
        }

        static func forumMessage(_ topic: Int, _ n: Int) -> TDObject {
            TDObject("message", ["id": Int64(topic * 1000 + n) << 20, "chat_id": forum, "date": n, "topic_id": ["@type": "messageTopicForum", "forum_topic_id": topic],
                                 "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "f\(n)"]]])
        }

        /// The composer's own send.
        func write(_ text: String) { pane.field.set(text); pane.submit() }
        var sent: [String] { server.requests("sendMessage").map { "\($0.int("chat_id") ?? 0) \($0.object("topic_id").flatMap { SendOptions.Topic($0) }.map { "\($0)" } ?? "-")" } }
        var shown: [Int] { (history.thread?.ids ?? []).map { Int(($0 - Self.root) >> 20) }.sorted() }

        @MainActor func openComments() async {
            topics.openChat(Self.channel)
            topics.openThread(chat: Self.channel, message: Self.post)
            await TopicTests.settle()
        }
    }

    @MainActor static func settle() async { for _ in 0..<20 { try? await Task.sleep(nanoseconds: 2_000_000) } }

    /// TDLib's pages of comments end with the post's copy itself. The copy was thrown away and its place waited for: no post
    /// stood over the comments, and a post without any opened an empty page.
    @MainActor func testThePostStandsOverItsComments() async throws {
        for (count, words) in [(0, "No comments here yet..."), (3, "Discussion started")] {
            let f = Fixture()
            f.replies = Array(0..<(count + 1))
            f.replies.removeFirst()
            f.server.on("getMessageThreadHistory") { [unowned f] in DemoTopics.page([f.message(0, thread: false)] + f.replies.map { f.message($0) }, $0) }
            var rows = 0
            f.history.onRows = { if case let .list(list) = $0 { rows = list.count } }
            await f.openComments()
            XCTAssertEqual(f.shown, Array(0...count))
            XCTAssertEqual(f.topics.pager?.hasOlder, false)
            f.history.publish()
            XCTAssertGreaterThan(rows, count + 1)
            XCTAssertTrue(f.history.presentations.values.contains { "\($0)".contains(words) }, words)
        }
        // A long discussion shows its post only once its start is reached.
        let f = Fixture()
        f.server.on("getMessageThreadHistory") { [unowned f] in DemoTopics.page([f.message(0, thread: false)] + f.replies.map { f.message($0) }, $0) }
        await f.openComments()
        XCTAssertFalse(f.shown.contains(0))
        while await f.topics.pager?.loadOlder() ?? 0 > 0 {}
        XCTAssertEqual(f.shown, Array(0...130))
    }

    // MARK: The right place

    /// The bug this fixes: the composer under a post's comments wrote to the channel, publishing the comment as a post.
    @MainActor func testACommentGoesToTheDiscussionAndNeverToTheChannel() async throws {
        let f = Fixture()
        await f.openComments()
        XCTAssertEqual(f.pane.composerMode(), .send)
        f.write("a comment")
        XCTAssertEqual(f.sent, ["-300 thread(\(Fixture.root))"])
        // A reply and other content carry the same place; no option set by a feature takes it away.
        f.pane.setReply(Fixture.root + 3 << 20)
        f.pane.sendDefaults = SendOptions(topic: .forum(9), silent: true)
        XCTAssertEqual(f.pane.sendOptions.topic, .thread(Fixture.root))
        XCTAssertTrue(f.pane.sendOptions.silent)
        XCTAssertNil(f.pane.replyChat, "the replied message is of the chat written to")
        f.write("a reply")
        XCTAssertEqual(f.sent.last, "-300 thread(\(Fixture.root))")
        // A sender that names the open chat, the channel, still comments (a sticker, a voice message, an album).
        f.account.send(content: ["@type": "inputMessageDice", "emoji": "🎲", "clear_draft": false], to: Fixture.channel, options: f.pane.takeSendOptions())
        XCTAssertEqual(f.sent.last, "-300 thread(\(Fixture.root))")
        let text: [String: Any] = ["@type": "inputMessageText", "text": ["@type": "formattedText", "text": "a"]]
        f.account.sendAlbum([text, text], to: Fixture.channel, options: f.pane.takeSendOptions())
        XCTAssertEqual(f.server.requests("sendMessageAlbum").last?.int("chat_id"), -300)
        try await everySenderComments(f)
        XCTAssertFalse(f.server.requests.contains { $0.type.hasPrefix("send") && $0.int("chat_id") == Fixture.channel })
        // Forwarding elsewhere with the composer's options takes neither its chat nor its topic along.
        f.account.forwardMessages([1 << 20], from: Fixture.channel, to: [Fixture.forum], options: f.pane.takeSendOptions())
        XCTAssertEqual(f.server.requests("forwardMessages").last?.int("chat_id"), Fixture.forum)
        XCTAssertNil(f.server.requests("forwardMessages").last?.object("topic_id"))
        // Back in the channel its composer posts again, without a topic.
        f.topics.leave()
        f.write("a post")
        XCTAssertEqual(f.sent.last, "-200 -")
        let schema = try XCTUnwrap(TDSchema.shared)
        for request in f.server.requests { XCTAssertEqual(schema.problems(request), []) }
    }

    /// Every way the composer sends, each checked for the discussion and the thread.
    @MainActor private func everySenderComments(_ f: Fixture) async throws {
        let file: [String: Any] = ["@type": "inputFileLocal", "path": "/tmp/a"]
        func text(_ text: String) -> [String: Any] { ["@type": "formattedText", "text": text] }
        let photo: [String: Any] = ["@type": "inputMessagePhoto", "photo": ["@type": "inputPhoto", "photo": file, "width": 10, "height": 10] as [String: Any], "caption": text("c")]
        let place: [String: Any] = ["@type": "location", "latitude": 1.0, "longitude": 2.0]
        let later = SendOptions.Schedule.at(Date(timeIntervalSince1970: 2_000_000_000))
        /// Runs a sender; what it sent, all of it to the thread.
        @discardableResult
        func check(_ name: String, count: Int = 1, _ body: () -> Void) throws -> TDObject {
            let before = f.server.requests.count
            body()
            let sent = f.server.requests.dropFirst(before).filter { $0.type.hasPrefix("sendMessage") }
            XCTAssertEqual(sent.count, count, name)
            for request in sent {
                XCTAssertEqual(request.int("chat_id"), Fixture.group, name)
                XCTAssertEqual(request.object("topic_id").flatMap { SendOptions.Topic($0) }, .thread(Fixture.root), name)
            }
            return try XCTUnwrap(sent.last, name)
        }
        let contents: [(String, [String: Any])] = [
            ("photo", photo),
            ("file", ["@type": "inputMessageDocument", "document": ["@type": "inputDocument", "document": file] as [String: Any]]),
            ("poll", ["@type": "inputMessagePoll", "question": text("q"), "options": [["@type": "inputPollOption", "text": text("a")], ["@type": "inputPollOption", "text": text("b")]] as [[String: Any]],
                      "type": ["@type": "inputPollTypeRegular"] as [String: Any]]),
            ("checklist", ["@type": "inputMessageChecklist", "checklist": ["@type": "inputChecklist", "title": text("t"), "tasks": [["@type": "inputChecklistTask", "id": 1, "text": text("a")] as [String: Any]]] as [String: Any]]),
            ("contact", ["@type": "inputMessageContact", "contact": ["@type": "contact", "phone_number": "1", "first_name": "A"] as [String: Any]]),
            ("location", ["@type": "inputMessageLocation", "location": place]),
            ("venue", ["@type": "inputMessageVenue", "venue": ["@type": "venue", "location": place, "title": "v"] as [String: Any]]),
            ("sticker", ["@type": "inputMessageSticker", "sticker": ["@type": "inputSticker", "sticker": file, "width": 512, "height": 512] as [String: Any]]),
        ]
        for (name, content) in contents {
            try check(name) { XCTAssertTrue(f.pane.send([[content]]), name) }
            let silent = try check(name + ", silent") { f.pane.send([[content]]) { $0.silent = true } }
            XCTAssertEqual(silent.object("options")?.bool("disable_notification"), true)
            try check(name + ", scheduled") { f.pane.send([[content]]) { $0.schedule = later } }
        }
        let last = try check("an album, a photo and a text", count: 3) { f.pane.send([[photo, photo], [photo], [["@type": "inputMessageText", "text": text("a")]]]) }
        XCTAssertEqual(last.type, "sendMessage")
        try check("a long text", count: 2) { f.write(String(repeating: "a", count: 5000)) }
        let emoji = try check("custom emoji") { f.pane.field.insert(customEmoji: 11, alt: "⭐"); f.pane.submit() }
        XCTAssertEqual(emoji.object("input_message_content")?.object("text")?.objects("entities").first?.object("type")?.int("custom_emoji_id"), 11)
        try check("the send menu's silent") { f.pane.field.set("quiet"); f.pane.submit { $0.silent = true } }
        // A recording is sent by its controller, with the options taken when it ends.
        let voice: [String: Any] = ["@type": "inputMessageVoiceNote", "voice_note": ["@type": "inputVoiceNote", "voice_note": file, "duration": 1] as [String: Any]]
        try check("a recording") { f.account.send(content: voice, to: f.pane.writeChatId ?? 0, options: f.pane.optionsForSending()) }
        try check("a recording, scheduled") { f.account.send(content: voice, to: Fixture.channel, options: f.pane.optionsForSending { $0.schedule = later }) }
        // Send as: chosen for the discussion, not for the channel.
        f.pane.choose(.chat(Fixture.channel))
        XCTAssertEqual(f.server.requests("setChatMessageSender").map { $0.int("chat_id") }, [Fixture.group])
        try check("after send as") { f.write("as the channel") }
    }

    /// A scheduled comment waits in the discussion with its thread, and is sent, moved or left there; the date's answer
    /// that comes after the user left the comments sends nothing.
    @MainActor func testAScheduledCommentKeepsItsThread() async throws {
        let f = Fixture()
        await f.openComments()
        var answer: ((SendOptions.Schedule?) -> Void)?
        f.pane.pickSchedule = { answer = $0 }
        /// The send menu's "Schedule Message" (ChatStateHost.schedule).
        func schedule(_ text: String) {
            f.pane.field.set(text)
            f.pane.askSchedule { [pane = f.pane] schedule in pane.submit { $0.schedule = schedule } }
        }
        let date = SendOptions.Schedule.at(Date(timeIntervalSince1970: 2_000_000_000))
        schedule("later")
        XCTAssertEqual(f.sent, [])
        try XCTUnwrap(answer)(date)
        XCTAssertEqual(f.sent, ["-300 thread(\(Fixture.root))"])
        XCTAssertEqual(f.server.requests("sendMessage").last?.object("options")?.object("scheduling_state")?.int("send_date"), 2_000_000_000)
        // TDLib's message: among the discussion's scheduled ones, not in the shown comments or the channel.
        let state: [String: Any] = ["@type": "messageSchedulingStateSendAtDate", "send_date": 2_000_000_000]
        f.server.push(TDObject("updateNewMessage", ["message": f.message(500, ["scheduling_state": state, "is_outgoing": true]).fields]))
        let id = Fixture.root + 500 << 20
        XCTAssertEqual(f.account.scheduled.items(Fixture.group).map(\.message.id), [id])
        XCTAssertEqual(f.account.scheduled.items(Fixture.channel), [])
        XCTAssertFalse(f.history.thread?.ids.contains(id) == true)
        XCTAssertFalse(f.account.history.messages(Fixture.group).contains { $0.id == id })
        // Send Now names the message where it waits; TDLib keeps its thread.
        f.account.reschedule(Fixture.group, id, nil)
        XCTAssertEqual(f.server.requests("editMessageSchedulingState").last?.int("chat_id"), Fixture.group)
        // The date comes when the comments are gone: no post, no comment.
        schedule("too late")
        f.topics.leave()
        try XCTUnwrap(answer)(date)
        XCTAssertEqual(f.sent.count, 1)
        // The channel's own scheduled messages are posts, with no topic; the way back leaves them.
        f.history.showThread(.scheduled(Fixture.channel))
        f.pane.setPlace(.scheduled)
        f.write("a post for later")
        XCTAssertEqual(f.sent.count, 1, "it asks for a date first")
        try XCTUnwrap(answer)(date)
        XCTAssertEqual(f.sent.last, "-200 -")
        f.topics.leave()
        XCTAssertNil(f.pane.place)
        XCTAssertNil(f.history.thread)
        let schema = try XCTUnwrap(TDSchema.shared)
        for request in f.server.requests { XCTAssertEqual(schema.problems(request), []) }
    }

    /// At every moment of quick switching the composer writes to what the history shows.
    @MainActor func testQuickSwitchingNeverMixesPlaces() async {
        let f = Fixture()
        func check(_ expected: String, _ line: UInt = #line) {
            f.write("x")
            XCTAssertEqual(f.sent.last, expected, line: line)
            XCTAssertEqual(f.history.chatId, f.pane.writeChatId, line: line)
            XCTAssertEqual(f.history.thread?.topic, f.pane.place?.topic, line: line)
        }
        f.topics.openChat(Fixture.channel)
        // The comments were asked for, and before they come another chat is opened: the answer changes nothing.
        f.topics.openThread(chat: Fixture.channel, message: Fixture.post)
        check("-200 -")
        f.topics.openChat(Fixture.group)
        check("-300 -")
        await Self.settle()
        check("-300 -")
        XCTAssertNil(f.history.thread)
        // Two topics one after another: the last one asked for is the one shown.
        f.topics.openChat(Fixture.forum)
        async let one = f.topics.openForumTopic(Fixture.forum, 11)
        async let two = f.topics.openForumTopic(Fixture.forum, 22)
        _ = await (one, two)
        await Self.settle()
        let last = f.pane.place?.topic
        check("-400 \(last.map { "\($0)" } ?? "nothing")")
        // Topic, topic, and out by opening the same chat again.
        await f.topics.openForumTopic(Fixture.forum, 11)
        check("-400 forum(11)")
        await f.topics.openForumTopic(Fixture.forum, 22)
        check("-400 forum(22)")
        XCTAssertEqual(f.history.thread.map { Set($0.ids.map { Int($0 >> 20) / 1000 }) }?.subtracting([22]), [])
        f.topics.openChat(Fixture.forum)
        XCTAssertNil(f.pane.place)
        XCTAssertNil(f.history.thread)
        XCTAssertNil(f.pane.sendOptions.topic)
        await f.topics.openForumTopic(Fixture.forum, 11)
        f.topics.openChat(Fixture.group)
        check("-300 -")
        await Self.settle()
        check("-300 -")
    }

    /// "View N Replies" stands before Pin, only where there are some and not inside the thread itself.
    @MainActor func testTheMenuOpensAMessagesReplies() async throws {
        let f = Fixture()
        f.topics.openChat(Fixture.group)
        let info: [String: Any] = ["@type": "messageInteractionInfo", "view_count": 0, "reply_info": ["@type": "messageReplyInfo", "reply_count": 2] as [String: Any]]
        let message = HistoryMessage(f.message(0, thread: false, ["interaction_info": info]))
        let items = [MenuItem("reply", "", ""), MenuItem.separator, MenuItem("pin", "", "")]
        XCTAssertEqual(f.topics.menu(items, for: message).map(\.id), ["reply", "-", "replies", "pin"])
        XCTAssertEqual(f.topics.menu(items, for: message)[2].fallback, "View 2 Replies")
        XCTAssertEqual(f.topics.menu(items, for: HistoryMessage(f.message(1))).map(\.id), ["reply", "-", "pin"])
        f.topics.openThread(chat: Fixture.group, message: Fixture.root)
        await Self.settle()
        XCTAssertEqual(f.topics.menu(items, for: message).count, 3)
        f.write("a reply")
        XCTAssertEqual(f.sent, ["-300 thread(\(Fixture.root))"])
    }

    func testASavedMessagesTopicIsNotSentTo() {
        XCTAssertNil(ChatPaneLibrary.Place.topic(.savedMessages(3)).sendTopic, "TDLib refuses it")
        XCTAssertEqual(ChatPaneLibrary.Place.topic(.directMessages(3)).sendTopic, .directMessages(3))
    }

    // MARK: Forums, direct messages, Saved Messages

    static let direct: Int64 = -500

    @MainActor func testWhereAForumsComposerWrites() async {
        let f = Fixture(), store = f.account.store
        func view(asTopics: Bool) {
            f.server.push(TDObject("updateChatViewAsTopics", ["chat_id": Fixture.forum, "view_as_topics": asTopics]))
        }
        f.topics.openChat(Fixture.forum)
        XCTAssertEqual(f.pane.composerMode(), .send, "shown as messages: writes to General")
        view(asTopics: true)
        XCTAssertEqual(f.pane.composerMode(), .topics, "only answers")
        // An answer goes to the topic of the message it answers.
        let message = Fixture.forumMessage(11, 1)
        f.account.history.insert([message])
        f.pane.setReply(message.int("id"))
        XCTAssertEqual(f.pane.composerMode(), .send)
        f.write("an answer")
        XCTAssertEqual(f.sent.last, "-400 forum(11)")
        XCTAssertNil(f.pane.sendOptions.topic)
        // A closed topic is for administrators.
        await f.topics.openForumTopic(Fixture.forum, 11)
        XCTAssertEqual(f.pane.composerMode(), .send)
        f.server.push(TDObject("updateForumTopicInfo", ["info": ["@type": "forumTopicInfo", "chat_id": Fixture.forum, "forum_topic_id": 11, "name": "t11", "is_closed": true]]))
        XCTAssertEqual(f.pane.composerMode(), .closed)
        store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 4, "is_forum": true, "status": ["@type": "chatMemberStatusCreator"]]]))
        XCTAssertEqual(f.pane.composerMode(), .send)
    }

    @MainActor func testAChannelsDirectMessagesAlwaysNameThePerson() async {
        let f = Fixture()
        f.account.store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 5, "is_direct_messages_group": true, "is_administered_direct_messages_group": true,
                                                                        "status": ["@type": "chatMemberStatusCreator"]]]))
        f.account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": Self.direct, "title": "d", "type": ["@type": "chatTypeSupergroup", "supergroup_id": 5]]]))
        f.server.on("getDirectMessagesChatTopicHistory", TDObject("messages", ["messages": [] as [Any]]))
        f.topics.openChat(Self.direct)
        XCTAssertEqual(f.pane.composerMode(), .answer, "to everyone at once: nothing can be written")
        f.topics.openPeerTopic(Self.direct, .directMessages(7), title: "Anna")
        f.write("to Anna")
        f.topics.openPeerTopic(Self.direct, .directMessages(8), title: "Ben")
        f.write("to Ben")
        XCTAssertEqual(f.sent, ["-500 directMessages(7)", "-500 directMessages(8)"])
        f.topics.leave()
        XCTAssertEqual(f.pane.composerMode(), .answer)
    }

    @MainActor func testSavedMessagesByChatAndByTag() async {
        let f = Fixture(), me: Int64 = 1
        f.account.store.apply(TDObject("updateOption", ["name": "my_id", "value": ["@type": "optionValueInteger", "value": "1"]]))
        f.account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": me, "title": "me", "type": ["@type": "chatTypePrivate", "user_id": 1]]]))
        func saved(_ id: Int64, tag: String?) -> TDObject {
            var fields: [String: Any] = ["@type": "message", "id": id << 20, "chat_id": me, "date": id, "is_outgoing": true, "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "s"]]]
            if let tag {
                fields["interaction_info"] = ["@type": "messageInteractionInfo", "reactions": ["@type": "messageReactions", "are_tags": true, "reactions": [
                    ["@type": "messageReaction", "type": ["@type": "reactionTypeEmoji", "emoji": tag], "is_chosen": true]]]]
            }
            return TDObject(fields)
        }
        f.server.on("getSavedMessagesTopicHistory", TDObject("messages", ["messages": [saved(1, tag: nil).fields]]))
        f.server.on("searchSavedMessages", TDObject("foundChatMessages", ["messages": [saved(2, tag: "A").fields]]))
        for (id, type) in [(1, "savedMessagesTopicTypeMyNotes"), (2, "savedMessagesTopicTypeAuthorHidden")] {
            f.server.push(TDObject("updateSavedMessagesTopic", ["topic": ["@type": "savedMessagesTopic", "id": id, "type": ["@type": type], "order": "5"]]))
        }
        f.topics.openChat(me)
        f.topics.openPeerTopic(me, .savedMessages(2), title: "Hidden")
        XCTAssertEqual(f.pane.composerMode(), .none, "one writes to My Notes only")
        f.topics.openPeerTopic(me, .savedMessages(1), title: "My Notes")
        XCTAssertEqual(f.pane.composerMode(), .send)
        f.write("a note")
        XCTAssertEqual(f.sent.last, "1 -")
        f.topics.openTag("A", name: "")
        await Self.settle()
        XCTAssertEqual(f.topics.savedTag, "A")
        XCTAssertEqual(f.history.thread?.ids, [2 << 20])
        // Only what has the tag joins.
        f.server.push(TDObject("updateNewMessage", ["message": saved(3, tag: "A").fields]))
        f.server.push(TDObject("updateNewMessage", ["message": saved(4, tag: "B").fields]))
        XCTAssertEqual(f.history.thread?.ids, [2 << 20, 3 << 20])
        f.topics.openTag("B", name: "")
        XCTAssertEqual(f.topics.savedTag, "B")
        f.topics.leave()
        XCTAssertNil(f.topics.savedTag)
        for request in f.server.requests { XCTAssertEqual(TDSchema.shared?.problems(request), []) }
    }

    @MainActor func testATopicsMenuAndRequests() async throws {
        let f = Fixture(), actions = TopicActions(account: f.account, strings: f.pane.strings)
        func become(_ status: [String: Any]) {
            f.account.store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 4, "is_forum": true, "status": status]]))
        }
        var topic = TopicSummary(chatId: Fixture.forum, topic: .forum(11))
        XCTAssertEqual(actions.menu(topic).map(\.id), ["mute"], "a member")
        become(["@type": "chatMemberStatusCreator"])
        XCTAssertEqual(actions.menu(topic).map(\.id), ["pin", "mute", "edit", "close", "-", "delete"])
        topic.isGeneral = true
        XCTAssertEqual(actions.menu(topic).map(\.id), ["pin", "mute", "edit", "hide"])
        topic.isGeneral = false
        var asked = 0, removed = 0
        actions.confirm = { _, _ in asked += 1; return asked > 1 }
        actions.onRemoved = { _, _ in removed += 1 }
        f.server.reset()
        for item in ["pin", "mute", "close", "reopen", "hide"] { await actions.perform(item, topic) }
        await actions.perform("delete", topic)
        XCTAssertTrue(f.server.requests("deleteForumTopic").isEmpty, "not without a yes")
        await actions.perform("delete", topic)
        XCTAssertEqual(removed, 1)
        f.server.on("createForumTopic", TDObject("forumTopicInfo", ["forum_topic_id": 12]))
        let made = await actions.create(Fixture.forum, name: "New", color: TopicActions.colors[1], emoji: 0)
        XCTAssertEqual(made.id, 12)
        _ = await actions.edit(Fixture.forum, 12, name: "Newer", emoji: 5, hidden: nil)
        f.server.fail("editForumTopic", "TOPIC_NOT_MODIFIED")
        let error = await actions.edit(Fixture.forum, 12, name: "Newer", emoji: nil, hidden: nil)
        XCTAssertEqual(error, "TOPIC_NOT_MODIFIED")
        XCTAssertEqual(f.server.requests.count, 9)
        for request in f.server.requests { XCTAssertEqual(TDSchema.shared?.problems(request), []) }
    }

    @MainActor func testSuggestedPosts() async throws {
        let f = Fixture(), posts = SuggestedPosts(account: f.account, pane: f.pane, strings: f.pane.strings), client = f.account.client
        // What pays waits for the payment card (PaidMessages, PaymentTests); here somebody agreed to it.
        client.toll = { [unowned client] in
            guard TDSpending.spends($0) else { return false }
            client.pay($0, completion: $1 ?? { _ in })
            return true
        }
        f.account.store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 5, "is_direct_messages_group": true, "status": ["@type": "chatMemberStatusMember"]]]))
        f.account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": Self.direct, "title": "d", "type": ["@type": "chatTypeSupergroup", "supergroup_id": 5]]]))
        XCTAssertTrue(posts.takesPosts(Self.direct))
        XCTAssertFalse(posts.takesPosts(Fixture.forum))
        func info(_ state: String, _ can: Bool) -> [String: Any] {
            ["@type": "suggestedPostInfo", "price": ["@type": "suggestedPostPriceStar", "star_count": 250], "send_date": 0, "state": ["@type": state], "can_be_approved": can, "can_be_declined": can]
        }
        f.account.history.insert([TDObject(["@type": "message", "id": 9 << 20, "chat_id": Self.direct, "date": 9, "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "s"]], "suggested_post_info": info("suggestedPostStatePending", true)])])
        func message() throws -> HistoryMessage { try XCTUnwrap(f.account.history.messages(Self.direct).first) }
        XCTAssertEqual(posts.menu([], for: try message()).map(\.id), ["suggest.terms", "suggest.approve", "suggest.decline", "suggest.offer", "-"])
        f.server.reset()
        try await posts.approve(message(), date: 0)
        try await posts.decline(message(), comment: "no")
        try await posts.offer(message(), SuggestedPostTerms(gramCents: 150, date: 100))
        XCTAssertEqual(f.server.requests.map(\.type), ["approveSuggestedPost", "declineSuggestedPost", "addOffer"])
        f.server.push(TDObject("updateMessageSuggestedPostInfo", ["chat_id": Self.direct, "message_id": 9 << 20, "suggested_post_info": info("suggestedPostStateApproved", false)]))
        XCTAssertEqual(posts.menu([], for: try message()).map(\.id), ["suggest.terms", "-"])
        // The terms go with one message, in the chat they were made for.
        f.topics.openChat(Self.direct)
        f.pane.setSuggestedPost(SuggestedPostTerms(stars: 50))
        f.write("a post")
        f.write("just a message")
        let sent = f.server.requests("sendMessage").map { $0.object("options")?.object("suggested_post_info")?.object("price")?.int("star_count") }
        XCTAssertEqual(sent, [50, nil])
        f.pane.setSuggestedPost(SuggestedPostTerms(stars: 50))
        f.topics.openChat(Fixture.forum)
        XCTAssertNil(f.pane.sendDefaults.suggestedPost)
        f.write("elsewhere")
        XCTAssertNil(f.server.requests("sendMessage").last?.object("options")?.object("suggested_post_info"))
        for request in f.server.requests { XCTAssertEqual(TDSchema.shared?.problems(request), []) }
    }

    @MainActor func testCommunities() async throws {
        let f = Fixture(), store = CommunityStore(account: f.account)
        let raw = f.account.onRawUpdate
        f.account.onRawUpdate = { raw?($0); store.apply($0) }
        f.server.on("getSupergroupFullInfo", TDObject("supergroupFullInfo", ["community_id": 9]))
        XCTAssertFalse(store.isKnown(Fixture.forum))
        await store.learn(Fixture.forum)
        XCTAssertEqual(store.community(of: Fixture.forum), 9)
        func tell(_ status: [String: Any], open: Bool) {
            f.server.push(TDObject("updateCommunity", ["community": ["@type": "community", "id": 9, "name": "c", "status": status, "permissions": ["@type": "communityPermissions", "can_edit_chat_list": open]]]))
        }
        tell(["@type": "communityMemberStatusMember"], open: false)
        XCTAssertFalse(store.canAdd(9))
        tell(["@type": "communityMemberStatusMember"], open: true)
        XCTAssertTrue(store.canAdd(9))
        XCTAssertFalse(store.canEditChats(9))
        tell(["@type": "communityMemberStatusAdministrator", "rights": ["@type": "communityAdministratorRights", "can_edit_chat_list": true]], open: false)
        XCTAssertTrue(store.canEditChats(9))
        XCTAssertFalse(store.canRename(9))
        f.server.on("getCommunityFullInfo", TDObject("communityFullInfo", ["chats": [["@type": "communityChat", "chat_id": Fixture.forum, "is_hidden": true]]]))
        try await store.load(9)
        XCTAssertEqual(store.chats(9), [.init(chatId: Fixture.forum, canViewHistory: false, isHidden: true)])
        f.server.on("getCommunityAddChatRequests", TDObject("communityAddChatRequests", ["next_offset": "", "requests": [["@type": "communityAddChatRequest", "chat_id": -7, "sender_user_id": 7]]]))
        try await store.loadRequests(9)
        XCTAssertEqual(store.requests[9]?.map(\.chatId), [-7])
        try await store.answer(9, chat: -7, approve: true)
        XCTAssertEqual(store.requests[9], [])
        try await store.answerAll(9, approve: false)
        try await store.setCollapsed(9, true)
        try await store.rename(9, "d")
        try await store.add(9, chat: -7, hidden: true)
        try await store.remove(9, chat: -7)
        f.server.on("createCommunity", TDObject("communityId", ["id": 10]))
        let made = try await store.create("e", chat: Fixture.forum, hidden: false)
        XCTAssertEqual(made, 10)
        XCTAssertEqual(store.community(of: Fixture.forum), 10)
        for (message, status) in [("COMMUNITY_REQUEST_CREATED", "requestCreated"), ("COMMUNITY_PEERS_TOO_MUCH", "peersTooMuch"), ("X", "generic")] {
            XCTAssertEqual(CommunityLibrary.status(TDError(code: 400, message: message)), status)
        }
        for request in f.server.requests { XCTAssertEqual(TDSchema.shared?.problems(request), []) }
    }

    func testAWholeForumIsReadTopicByTopic() {
        let f = Fixture()
        f.account.history.insert([Fixture.forumMessage(11, 1), Fixture.forumMessage(11, 2), Fixture.forumMessage(22, 1)])
        let settings = LocalSettings(url: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("topics-\(UUID().uuidString).json"))
        let reading = ReadingController(account: f.account, rules: ChatRules(settings))
        reading.isWatching = { true }
        let ids = f.account.history.messages(Fixture.forum).map(\.id)
        let viewport = HistoryViewport(rows: ids.enumerated().map { .init(key: $0, message: $1, height: 100) }, offset: 0, height: 500, top: 0, bottom: 0)
        reading.viewport = { (Fixture.forum, nil, viewport) }
        reading.update()
        let views = f.server.requests("viewMessages")
        XCTAssertEqual(views.map { ($0["message_ids"] as? [NSNumber])?.count }, [2, 1])
        XCTAssertEqual(Set(views.map { $0.object("source")!.type }), ["messageSourceForumTopicHistory"])
    }

    // MARK: Drafts, reading, typing

    @MainActor func testATopicHasItsOwnDraft() async {
        let f = Fixture(), drafts = ChatDrafts(account: f.account, pane: f.pane)
        var text = ""
        drafts.readText = { text }
        drafts.writeText = { text = $0 }
        f.pane.onWillSwitch = { drafts.willLeave() }
        f.pane.onSwitch = { drafts.didOpen($0) }
        f.pane.onPlace = { drafts.didOpen(f.pane.writeChatId, topic: $0?.sendTopic) }
        f.topics.onDraft = { drafts.noteTopicDraft($0, $1, $2) }
        f.topics.openChat(Fixture.forum)
        await f.topics.openForumTopic(Fixture.forum, 11)
        text = "for eleven"
        await f.topics.openForumTopic(Fixture.forum, 22)
        XCTAssertEqual(text, "")
        let saved = f.server.requests("setChatDraftMessage")
        XCTAssertEqual(saved.map { SendOptions.Topic($0.object("topic_id")) }, [.forum(11)])
        f.topics.leave()
        XCTAssertEqual(text, "")
        XCTAssertNil(f.account.store.chats[Fixture.forum]?.draft, "the chat's own draft is another one")
        // The server has the draft too by now.
        drafts.noteTopicDraft(Fixture.forum, .forum(11), TDObject(ChatDraft(text: "for eleven").td()!))
        f.server.on("getForumTopic", TDObject("forumTopic", ["draft_message": ChatDraft(text: "for eleven").td()!]))
        await f.topics.openForumTopic(Fixture.forum, 11)
        XCTAssertEqual(text, "for eleven")
    }

    func testReadingATopicTellsTDLibWhichOne() throws {
        let f = Fixture()
        f.account.history.insert((0...3).map { f.message($0) })
        let settings = LocalSettings(url: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("topics-\(UUID().uuidString).json"))
        let reading = ReadingController(account: f.account, rules: ChatRules(settings))
        reading.isWatching = { true }
        var thread = HistoryThread(channelId: Fixture.channel, postId: Fixture.post, chatId: Fixture.group, threadId: Fixture.root, rootIds: [Fixture.root], ids: [], replyCount: 3)
        let viewport = HistoryViewport(rows: (0...3).map { .init(key: $0, message: Fixture.root + Int64($0) << 20, height: 100) }, offset: 0, height: 500, top: 0, bottom: 0)
        reading.viewport = { (Fixture.group, thread, viewport) }
        reading.update()
        var view = try XCTUnwrap(f.server.requests("viewMessages").last)
        XCTAssertEqual(view.object("source")?.type, "messageSourceMessageThreadHistory")
        XCTAssertEqual((view["message_ids"] as? [NSNumber])?.map { ($0.int64Value - Fixture.root) >> 20 }, [1, 2, 3], "without the post's copy")
        // Another topic of the same chat starts anew.
        thread = HistoryThread(channelId: Fixture.group, postId: 0, chatId: Fixture.group, threadId: 4, rootIds: [], ids: [], replyCount: 0, topic: .forum(4))
        reading.update()
        view = try XCTUnwrap(f.server.requests("viewMessages").last)
        XCTAssertEqual(f.server.requests("viewMessages").count, 2)
        XCTAssertEqual(view.object("source")?.type, "messageSourceForumTopicHistory")
        f.account.setRunMode(shot: true, demo: false)
        thread.topic = .forum(5)
        reading.update()
        XCTAssertEqual(f.server.requests("viewMessages").count, 2, "a shot tells nobody")
    }

    func testTypingNamesTheTopic() {
        let f = Fixture(), sender = ActivitySender(account: f.account), activities = ChatActivities()
        sender.typed("a", in: Fixture.forum, topic: .forum(11))
        sender.typed("a", in: Fixture.forum, topic: .forum(22))
        sender.stop()
        XCTAssertEqual(f.server.requests("sendChatAction").map { "\(SendOptions.Topic($0.object("topic_id"))!) \($0.object("action")!.type)" },
                       ["forum(11) chatActionTyping", "forum(11) chatActionCancel", "forum(22) chatActionTyping", "forum(22) chatActionCancel"])
        activities.handle(TDObject("updateChatAction", ["chat_id": Fixture.forum, "topic_id": ["@type": "messageTopicForum", "forum_topic_id": 11],
                                                        "sender_id": ["@type": "messageSenderUser", "user_id": 7], "action": ["@type": "chatActionTyping"]]))
        XCTAssertEqual(activities.activities(Fixture.forum, in: .forum(11)).map(\.senderId), [7])
        XCTAssertEqual(activities.activities(Fixture.forum, in: .forum(22)), [])
        XCTAssertEqual(activities.activities(Fixture.forum).count, 1)
    }

    // MARK: Paging

    @MainActor func testPagingThroughComments() async throws {
        let f = Fixture()
        await f.openComments()
        let pager = try XCTUnwrap(f.topics.pager)
        XCTAssertEqual(f.shown, Array(91...130), "the newest page, without the post above a hole")
        await pager.loadOlder()
        XCTAssertEqual(f.shown, Array(52...130))
        // A new comment joins, another thread's does not.
        f.replies.append(131)
        f.server.push(TDObject("updateNewMessage", ["message": f.message(131).fields]))
        f.server.push(TDObject("updateNewMessage", ["message": f.message(132, thread: false).fields]))
        XCTAssertEqual(f.shown.last, 131)
        XCTAssertEqual(f.history.thread?.replyCount, 131)
        // One's own comment while it is being sent, then sent.
        let id = Fixture.root + 131 << 20 + 5
        f.server.push(TDObject("updateNewMessage", ["message": f.message(0, ["id": id, "sending_state": ["@type": "messageSendingStatePending"]]).fields]))
        XCTAssertTrue(pager.ids.contains(id))
        f.replies.append(133)
        f.server.push(TDObject("updateMessageSendSucceeded", ["old_message_id": id, "message": f.message(133).fields]))
        XCTAssertFalse(pager.ids.contains(id))
        XCTAssertEqual(f.shown.last, 133)
        // Into the past and back, without holes.
        let there = await pager.jump(to: Fixture.root + 20 << 20)
        XCTAssertTrue(there)
        XCTAssertEqual(f.shown, Array(1...40))
        XCTAssertTrue(pager.hasNewer)
        for _ in 0..<10 where pager.hasNewer { await pager.loadNewer() }
        XCTAssertEqual(f.shown, Array(1...131) + [133])
        await pager.loadOlder()
        XCTAssertFalse(pager.hasOlder)
        XCTAssertEqual(f.shown.first, 0, "the post at the start")
        // The discussion opened as a chat afterwards does not take the comments for its own history.
        XCTAssertEqual(f.history.pager.range(Fixture.group)?.contains(Fixture.root + 20 << 20), false)
    }

    @MainActor func testOpeningAtAComment() async throws {
        let f = Fixture()
        var stand: TopicNavigator.Stand?
        f.topics.onLoaded = { stand = $1 }
        f.topics.openChat(Fixture.channel)
        f.topics.openThread(chat: Fixture.channel, message: Fixture.post, at: Fixture.root + 60 << 20)
        await Self.settle()
        XCTAssertEqual(stand, .message(Fixture.root + 60 << 20))
        XCTAssertEqual(f.shown, Array(41...80))
        f.server.on("getMessageThread", TDObject("error", ["code": 400, "message": "none"]))
        f.topics.leave()
        var fell = false
        f.topics.openThread(chat: Fixture.channel, message: 1) { fell = true }
        await Self.settle()
        XCTAssertTrue(fell)
    }

    /// A topic's scheduled messages have a list of their own: what is written there keeps the topic, and Back leads to it.
    @MainActor func testATopicsScheduledMessages() async throws {
        let f = Fixture()
        func waiting(_ id: Int64, _ topic: [String: Any]) -> TDObject {
            f.message(0, thread: false, ["id": id, "scheduling_state": ["@type": "messageSchedulingStateSendAtDate", "send_date": 9000 + id], "topic_id": topic])
        }
        let other: [String: Any] = ["@type": "messageTopicThread", "message_thread_id": 77], own: [String: Any] = ["@type": "messageTopicThread", "message_thread_id": Fixture.root]
        f.server.on("getChatScheduledMessages") { _ in TDObject("messages", ["messages": [waiting(1, other).fields, waiting(2, own).fields]]) }
        await f.openComments()
        XCTAssertFalse(f.pane.hasScheduled)
        f.topics.openScheduled(title: "Scheduled")
        await Self.settle()
        XCTAssertEqual(f.server.requests("getChatScheduledMessages").last?.int("chat_id"), Fixture.group)
        XCTAssertEqual(f.pane.place, .scheduled)
        XCTAssertEqual(f.pane.shownMessages().map(\.id), [2])
        XCTAssertEqual(f.pane.writeChatId, Fixture.group)
        XCTAssertEqual(f.history.chatId, Fixture.group)
        f.pane.send([[["@type": "inputMessageText", "text": ["@type": "formattedText", "text": "x"] as [String: Any]]]]) { $0.schedule = .whenOnline }
        XCTAssertEqual(f.sent.last, "-300 thread(\(Fixture.root))")
        f.topics.leave()
        await Self.settle()
        XCTAssertEqual(f.pane.place, .comments(chat: Fixture.group, thread: Fixture.root))
        XCTAssertTrue(f.pane.hasScheduled)
        XCTAssertFalse(f.shown.isEmpty)
        f.topics.leave()
        XCTAssertNil(f.pane.place)
        XCTAssertEqual(f.pane.writeChatId, Fixture.channel)
        // Another chat opened from the list forgets the way back.
        await f.openComments()
        f.topics.openScheduled(title: "Scheduled")
        f.topics.openChat(Fixture.forum)
        XCTAssertEqual(f.pane.writeChatId, Fixture.forum)
        XCTAssertNil(f.pane.scheduledTopic)
    }
}

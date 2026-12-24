@testable import AlkuLoom
import AlkuCore
import Foundation
import TDClient
import XCTest

final class ReadingTests: XCTestCase {
    typealias Fake = PresenceTests.Fake

    /// Ten messages of 100 points under a 62-point header spacer and over a 64-point composer spacer, in a 500-point view.
    func viewport(offset: CGFloat, count: Int64 = 10, height: CGFloat = 500) -> HistoryViewport {
        let rows = [HistoryViewport.Row(key: 1, message: nil, height: 62)]
            + (1...count).map { HistoryViewport.Row(key: Int($0) + 10, message: $0, height: 100) }
            + [HistoryViewport.Row(key: 2, message: nil, height: 64)]
        return HistoryViewport(rows: rows, offset: offset, height: height, top: 62, bottom: 64)
    }

    func message(_ id: Int64, chat: Int64 = 10, outgoing: Bool = false, _ more: [String: Any] = [:]) -> TDObject {
        TDObject("message", ["id": id, "chat_id": chat, "is_outgoing": outgoing, "sender_id": ["@type": "messageSenderUser", "user_id": outgoing ? 1 : 10],
                             "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "m\(id)"]]].merging(more) { $1 })
    }

    func make(shot: Bool = false, messages: [TDObject]? = nil) -> (Fake, ReadingController, LocalSettings) {
        let fake = Fake(shot: shot)
        fake.account.history.insert(messages ?? (1...10).map { message($0) })
        let settings = LocalSettings(url: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("reading-\(UUID().uuidString).json"))
        let reading = ReadingController(account: fake.account, rules: ChatRules(settings))
        reading.isWatching = { true }
        reading.viewport = { (10, nil, self.viewport(offset: 0)) }
        return (fake, reading, settings)
    }

    func ids(_ request: TDObject?) -> [Int64] { (request?["message_ids"] as? [Int64]) ?? [] }

    /// Opened by an AI tool: read once the user does something in the window.
    func testWhatAProgramOpenedWaitsForTheUser() {
        let (fake, reading, _) = make()
        func sent() -> Int { fake.types.filter { $0 == "viewMessages" }.count }
        reading.awaitUser()
        reading.update()
        XCTAssertEqual(sent(), 0)
        reading.userActed()
        reading.update()
        XCTAssertEqual(sent(), 1)
    }

    func testSeen() {
        // From the top: 62…436 shows messages 1–4 (the fourth ends at 462, under the composer).
        XCTAssertEqual(viewport(offset: 0).seen().visible, [1, 2, 3, 4])
        XCTAssertEqual(viewport(offset: 0).seen().read, 3)
        XCTAssertEqual(viewport(offset: 20).seen().read, 4, "within ten points of whole")
        XCTAssertEqual(viewport(offset: 626).seen().read, 10)
        // A message taller than the view is read once its end shows.
        let tall = HistoryViewport(rows: [.init(key: 1, message: 1, height: 2000)], offset: 0, height: 500, top: 62, bottom: 64)
        XCTAssertNil(tall.seen().read)
        var end = tall
        end.offset = 1564
        XCTAssertEqual(end.seen().read, 1)
        // Loom's offset guesses the rows it has not measured: the row on screen corrects it.
        var guessed = viewport(offset: 5000)
        guessed.anchor(key: 13, at: 62)
        XCTAssertEqual(guessed.offset, 200)
        XCTAssertEqual(guessed.seen().visible, [3, 4, 5, 6])
        // Few messages sit at the bottom.
        XCTAssertEqual(viewport(offset: 0, count: 2).messageFrames().map(\.minY), [236, 336])
    }

    func testReadsWhatIsSeenOnce() {
        let (fake, reading, _) = make()
        reading.update()
        let first = fake.take("viewMessages")
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first[0].int("chat_id"), 10)
        XCTAssertEqual(ids(first[0]), [1, 2, 3], "never past the newest message seen")
        XCTAssertEqual(first[0].object("source")?.type, "messageSourceChatHistory")
        XCTAssertFalse(first[0].bool("force_read"))
        reading.update()
        XCTAssertEqual(fake.types, [])
        reading.viewport = { (10, nil, self.viewport(offset: 626)) }
        reading.update()
        XCTAssertEqual(ids(fake.take("viewMessages").first), [7, 8, 9, 10])
    }

    func testReadsNothingUnlessWatched() {
        let (shot, inShot, _) = make(shot: true)
        inShot.update()
        inShot.played(chatId: 10, messageId: 1)
        XCTAssertEqual(shot.types, [])

        let (fake, reading, settings) = make()
        reading.isWatching = { false }
        reading.update()
        reading.isWatching = { true }
        reading.isHeld = true
        reading.update()
        reading.isHeld = false
        settings.set("alkugram.spyMode", true)
        reading.update()
        settings.set("alkugram.spyMode", false)
        let rules = ChatRules(settings)
        XCTAssertTrue(rules.toggle("rule.noRead", 10))
        XCTAssertEqual(rules.on(10), ["rule.noRead"])
        reading.update()
        XCTAssertEqual(fake.types, [])
        rules.toggle("rule.noRead", 10)
        reading.update()
        XCTAssertEqual(fake.types, ["viewMessages"])
    }

    func testReactionsAndMentions() {
        let reaction: [String: Any] = ["unread_reactions": [["@type": "unreadReaction"]]]
        let voice: [String: Any] = ["contains_unread_mention": true, "content": ["@type": "messageVoiceNote", "voice_note": ["@type": "voiceNote"], "is_listened": false]]
        let (fake, reading, _) = make(messages: [message(1, outgoing: true), message(2, outgoing: true, reaction), message(3, voice)])
        reading.update()
        XCTAssertEqual(ids(fake.take("viewMessages").first), [2, 3], "the user's own message only for its new reaction")
        // A new reaction on a message already seen is read too.
        fake.account.history.apply(TDObject("updateMessageUnreadReactions", ["chat_id": 10, "message_id": 2, "unread_reactions": []]))
        reading.update()
        XCTAssertEqual(fake.types, [], "the voice message's mention waits until it is played")
        fake.account.history.apply(TDObject("updateMessageUnreadReactions", ["chat_id": 10, "message_id": 2, "unread_reactions": [["@type": "unreadReaction"]]]))
        reading.update()
        XCTAssertEqual(ids(fake.take("viewMessages").first), [2])

        reading.played(chatId: 10, messageId: 3)
        let opened = fake.take("openMessageContent")
        XCTAssertEqual(opened.map { $0.int("message_id") }, [3])
        fake.account.history.apply(TDObject("updateMessageContentOpened", ["chat_id": 10, "message_id": 3]))
        reading.played(chatId: 10, messageId: 3)
        XCTAssertEqual(fake.types, [], "listened already")
        reading.played(chatId: 10, messageId: 1)
        XCTAssertEqual(fake.types, [])
    }

    func testAThreadIsReadAsAThread() {
        let (fake, reading, _) = make()
        let thread = HistoryThread(channelId: -200, postId: 9, chatId: 10, threadId: 1, rootIds: [1], ids: [1, 2, 3], replyCount: 2)
        reading.viewport = { (10, thread, self.viewport(offset: 0)) }
        reading.update()
        XCTAssertEqual(fake.take("viewMessages").first?.object("source")?.type, "messageSourceMessageThreadHistory")
    }
}

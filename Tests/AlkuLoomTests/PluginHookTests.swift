import AlkuCore
import AlkuTheme
@testable import AlkuLoom
import Foundation
import TDClient
import XCTest

/// The composer's text on its way through plugins (ChatPaneLibrary.onOutgoingText), checked by what TDLib is asked.
final class PluginHookTests: XCTestCase {
    var server: FakeTDServer!, account: Account!, pane: ChatPaneLibrary!
    var asked: [(text: String, chat: Int64, reply: Int64?, done: (ChatPaneLibrary.OutgoingText) -> Void)] = []
    var notices: [String] = [], left: [String] = []
    let group: Int64 = 3001, person: Int64 = 2001

    override func setUpWithError() throws {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        client.deliver = { $0() }
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("hook-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        for update in Demo.updates() { account.store.apply(update) }
        for message in Demo.messages() { account.history.insert([message]) }
        pane = ChatPaneLibrary(account: account, avatars: Avatars(account: account, palette: try XCTUnwrap(Palette.builtIn("day")), scale: 1), strings: Strings.shared)
        pane.onNotice = { [unowned self] in notices.append($0) }
        pane.onTextLeft = { [unowned self] in left.append($0.text) }
        pane.onOutgoingText = { [unowned self] text, chat, reply, done in asked.append((text, chat, reply, done)); return true }
        pane.show(group)
    }

    var sent: [TDObject] { server.requests("sendMessage") }
    func text(_ request: TDObject?) -> String? { request?.object("input_message_content")?.object("text")?.string("text") }
    func assertFits(file: StaticString = #filePath, line: UInt = #line) throws {
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl", file: file, line: line)
        for request in server.requests { XCTAssertEqual(schema.problems(request), [], file: file, line: line) }
    }

    func testTheAnswerIsSentWithWhatWasChosen() throws {
        pane.setPlace(.topic(.forum(4)))
        let answered = try XCTUnwrap(account.history.messages(group).last { !$0.isService }).id
        pane.setReply(answered)
        pane.field.set("hello")
        XCTAssertTrue(pane.submit { $0.silent = true })
        XCTAssertEqual(asked.map(\.text), ["hello"])
        XCTAssertEqual(asked.first?.chat, group)
        XCTAssertEqual(asked.first?.reply, answered)
        XCTAssertTrue(pane.field.text.isEmpty && pane.replyTo == nil, "the field and the reply bar are free")
        XCTAssertEqual(sent.count, 0, "nothing goes before the answer")
        // The user is elsewhere by then.
        pane.show(person)
        asked[0].done(.send("hello!"))
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent[0].int("chat_id"), group)
        XCTAssertEqual(text(sent[0]), "hello!")
        XCTAssertEqual(sent[0].object("topic_id")?.int("forum_topic_id"), 4)
        XCTAssertEqual(sent[0].object("reply_to")?.int("message_id"), answered)
        XCTAssertEqual(sent[0].object("options")?.bool("disable_notification"), true)
        try assertFits()
    }

    func testCommentsAndScheduledMessages() throws {
        pane.setPlace(.comments(chat: group, thread: 88))
        pane.field.set("comment")
        pane.submit()
        XCTAssertEqual(asked.last?.chat, group)
        asked.last?.done(.send("c"))
        XCTAssertEqual(sent.last?.object("topic_id")?.int("message_thread_id"), 88)
        pane.setPlace(nil)
        pane.setPlace(.scheduled)
        pane.pickSchedule = { $0(.at(Date(timeIntervalSince1970: 2_000_000_000))) }
        pane.field.set("later")
        pane.submit()
        XCTAssertEqual(asked.map(\.text), ["comment", "later"], "once, after the date")
        asked.last?.done(.send("later!"))
        XCTAssertEqual(text(sent.last), "later!")
        XCTAssertEqual(sent.last?.object("options")?.object("scheduling_state")?.int("send_date"), 2_000_000_000)
        try assertFits()
    }

    func testDroppedAndReturnedTexts() {
        pane.field.set("no")
        pane.submit()
        asked.last?.done(.drop)
        pane.field.set("back")
        pane.submit()
        asked.last?.done(.back("Why."))
        XCTAssertEqual(pane.field.text, "back")
        XCTAssertTrue(notices.last?.hasPrefix("Why. ") == true)
        // Something else is being typed: it is not overwritten.
        pane.submit()
        pane.field.set("new")
        asked.last?.done(.back("Why."))
        XCTAssertEqual(pane.field.text, "new")
        XCTAssertEqual(left, ["back"])
        XCTAssertEqual(sent.count, 0)
    }

    func testAnUnchangedTextKeepsItsStyles() {
        let bold = TDObject("textEntity", ["offset": 0, "length": 3, "type": ["@type": "textEntityTypeBold"]])
        for answer in ["big word", "big words", "**x** big word"] {
            pane.field.set(FormattedText("big word", entities: [bold]))
            pane.submit()
            asked.last?.done(.send(answer))
        }
        let texts = sent.map { $0.object("input_message_content")?.object("text") }
        XCTAssertEqual(texts.map { $0?.string("text") }, ["big word", "big words", "x big word"])
        XCTAssertEqual(texts.map { $0?.objects("entities").count }, [1, 1, 2], "markdown a plugin writes counts, as on the Mac")
    }

    func testALongAnswerIsCut() {
        pane.field.set("a")
        pane.submit()
        asked.last?.done(.send(String(repeating: "word ", count: 1500)))
        XCTAssertEqual(sent.count, 2)
    }

    func testNotAskedForEditsSecretChatsAndRooms() throws {
        // An edit.
        let own = try XCTUnwrap(account.history.messages(group).last { $0.isOutgoing && $0.contentType == "messageText" })
        pane.setEdit(own.id)
        pane.field.set("edited")
        pane.submit()
        // A secret chat.
        let secret: Int64 = -2_000_000_000_000 + 5
        account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": secret, "title": "Secret", "type": ["@type": "chatTypeSecret", "secret_chat_id": 5, "user_id": person] as [String: Any]] as [String: Any]]))
        pane.show(secret)
        pane.field.set("whisper")
        pane.submit()
        // A quick reply's room.
        let room = account.replies.room(named: "prices")
        account.replies.enter(room)
        pane.show(room)
        XCTAssertNotNil(pane.room)
        pane.field.set("tea")
        pane.submit()
        XCTAssertEqual(asked.map(\.text), [])
        XCTAssertFalse(sent.contains { TDRooms.names($0) })
    }

    func testWithoutPluginsATextGoesAtOnce() {
        pane.onOutgoingText = { _, _, _, _ in false }
        pane.field.set("now")
        XCTAssertTrue(pane.submit())
        XCTAssertEqual(text(sent.last), "now")
        XCTAssertTrue(pane.field.text.isEmpty)
    }

    // The bubble flies out of the field (SendFlight), so it is told while the text is still there: a plugin's texts too.
    func testATextAPluginTakesIsAnnouncedBeforeItLeavesTheField() {
        var seen: [String] = []
        pane.onLeaving = { [unowned self] in seen.append(pane.field.text) }
        pane.field.set("fly")
        XCTAssertTrue(pane.submit())
        XCTAssertEqual(asked.map(\.text), ["fly"])
        XCTAssertEqual(seen, ["fly"])
        XCTAssertTrue(pane.field.text.isEmpty)
    }

    // MARK: Texts AlkuGram sends its own way: seen once, as written

    private let long = String(repeating: "word ", count: 1000).trimmingCharacters(in: .whitespaces)

    func testALongTextSentAsAFile() throws {
        var question: ((LongText) -> Void)?
        pane.onLongText = { question = $2 }
        pane.show(person)
        pane.field.set(long)
        pane.submit { $0.silent = true }
        XCTAssertEqual(asked.count, 0, "first the question")
        question?(.file)
        XCTAssertEqual(asked.map(\.text), [long])
        XCTAssertTrue(pane.field.text.isEmpty)
        XCTAssertEqual(sent.count, 0)
        asked[0].done(.send("short now"))
        let content = try XCTUnwrap(sent.first?.object("input_message_content"))
        XCTAssertEqual(content.type, "inputMessageDocument", "a file, as the user chose")
        let path = try XCTUnwrap(content.object("document")?.object("document")?.string("path"))
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "short now")
        XCTAssertEqual(sent.first?.object("options")?.bool("disable_notification"), true)
        XCTAssertEqual(sent.count, 1)
        try assertFits()
    }

    func testAPluginThatHangsGivesALongTextBack() {
        var question: ((LongText) -> Void)?
        pane.onLongText = { question = $2 }
        pane.show(person)
        for choice in [LongText.file, .split] {
            pane.field.set(long)
            pane.submit()
            question?(choice)
            XCTAssertTrue(pane.field.text.isEmpty)
            asked.last?.done(.back("No answer."))
            XCTAssertEqual(pane.field.text, long)
        }
        asked.last?.done(.drop)
        XCTAssertEqual(asked.count, 2)
        XCTAssertEqual(sent.count, 0)
    }

    func testASplitTextIsSeenWhole() {
        var question: ((LongText) -> Void)?
        pane.onLongText = { question = $2 }
        pane.field.set(long)
        pane.submit()
        question?(.split)
        XCTAssertEqual(asked.map(\.text), [long])
        asked[0].done(.send(long + "!"))
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent.compactMap(text).joined(separator: " ").hasSuffix("word!"), true)
    }

    func testSeveralTimesIsAskedOnce() throws {
        pane.show(person)
        let answered = try XCTUnwrap(account.history.messages(person).last { !$0.isService }).id
        pane.setReply(answered)
        pane.field.set("ping")
        var later: [(Double, () -> Void)] = []
        pane.submitRepeatedly(3, pause: 1) { later.append(($0, $1)) }
        XCTAssertEqual(asked.map(\.text), ["ping"])
        XCTAssertTrue(pane.field.text.isEmpty && later.isEmpty, "the first copy waits for the answer too")
        asked[0].done(.send("pong"))
        XCTAssertEqual(later.map(\.0), [0, 1, 2])
        later.forEach { $0.1() }
        XCTAssertEqual(sent.compactMap(text), ["pong", "pong", "pong"])
        XCTAssertEqual(sent.compactMap { $0.object("reply_to")?.int("message_id") }, [answered, answered, answered])
        XCTAssertEqual(asked.count, 1)
        // Given back, and dropped.
        later = []
        pane.field.set("again")
        pane.submitRepeatedly(3, pause: 1) { later.append(($0, $1)) }
        asked[1].done(.back("No answer."))
        XCTAssertEqual(pane.field.text, "again")
        pane.submitRepeatedly(3, pause: 1) { later.append(($0, $1)) }
        asked[2].done(.drop)
        XCTAssertTrue(later.isEmpty)
        try assertFits()
    }
}

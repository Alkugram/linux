@testable import AlkuCore
import Foundation
import TDClient
import XCTest

/// The JSON each send path gives TDLib, checked field by field and against TDLib's own schema.
final class SendOptionsTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!

    override func setUp() {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        client.deliver = { $0() }
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("send-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: client)
    }

    /// Everything sent fits td_api.tl (where the schema is: the build container).
    func assertFits(file: StaticString = #filePath, line: UInt = #line) throws {
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl", file: file, line: line)
        for request in server.requests { XCTAssertEqual(schema.problems(request), [], file: file, line: line) }
    }

    func testAQuoteHasNoSpaceAroundIt() {
        let bold = TDObject("textEntity", ["offset": 4, "length": 6, "type": ["@type": "textEntityTypeBold"]]), link = TDObject("textEntity", ["offset": 4, "length": 6, "type": ["@type": "textEntityTypeUrl"]])
        let quote = SendOptions.Quote(FormattedText("one\n two three", entities: [bold, link]), 3..<9)
        XCTAssertEqual(quote.text, "two")
        XCTAssertEqual(quote.position, 5)
        XCTAssertEqual(quote.entities.map { [$0.int("offset"), $0.int("length")] }, [[0, 3]], "a quote keeps the letters' styles, not links")
    }

    /// SenderController: an emoji of the dice list, alone, is thrown.
    func testADiceEmojiAloneIsDice() throws {
        func sent(_ text: String, entities: [Any] = []) -> [String: Any] {
            account.rolled(["@type": "inputMessageText", "text": ["@type": "formattedText", "text": text, "entities": entities] as [String: Any]], to: 7)
        }
        XCTAssertEqual(sent("🎯")["@type"] as? String, "inputMessageDice")
        XCTAssertEqual(sent("⚽️")["emoji"] as? String, "⚽")
        XCTAssertEqual(sent("🎯🎯")["@type"] as? String, "inputMessageText")
        XCTAssertEqual(sent("🎯 go")["@type"] as? String, "inputMessageText")
        account.send(content: sent("🎲"), to: 7)
        try assertFits()
    }

    func testPlainTextHasNoOptions() throws {
        account.sendText("hi", to: 7)
        XCTAssertEqual(server.requests.map { $0.json() }, [
            #"{"@type":"sendMessage","chat_id":7,"input_message_content":{"@type":"inputMessageText","text":{"@type":"formattedText","text":"hi"}}}"#,
        ])
        try assertFits()
    }

    func testEveryOption() throws {
        // What costs Stars waits for the payment card (PaidMessages); here somebody agreed to it.
        let client = account.client
        client.toll = { [unowned client] in client.pay($0, completion: $1 ?? { _ in }); return true }
        account.sendText("hi https://a.b", to: 7, options: SendOptions(
            reply: .message(5, quote: .init("part", position: 3, entities: [TDObject("textEntity", ["offset": 0, "length": 4, "type": ["@type": "textEntityTypeBold"]])])),
            topic: .forum(9), schedule: .at(Date(timeIntervalSince1970: 2_000_000_000)), silent: true, effect: 5_104_841_245_755_180_586,
            linkPreview: .init(url: "https://a.b", size: .large, aboveText: true), paidStars: 3))
        let request = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(request.object("topic_id")?.json(), #"{"@type":"messageTopicForum","forum_topic_id":9}"#)
        XCTAssertEqual(request.object("reply_to")?.type, "inputMessageReplyToMessage")
        XCTAssertEqual(request.object("reply_to")?.int("message_id"), 5)
        XCTAssertEqual(request.object("reply_to")?.object("quote")?.int("position"), 3)
        XCTAssertEqual(request.object("reply_to")?.object("quote")?.object("text")?.objects("entities").count, 1)
        let options = try XCTUnwrap(request.object("options"))
        XCTAssertEqual(options.type, "messageSendOptions")
        XCTAssertTrue(options.bool("disable_notification"))
        XCTAssertEqual(options.string("effect_id"), "5104841245755180586", "int64 goes as a string")
        XCTAssertEqual(options.int("paid_message_star_count"), 3)
        XCTAssertEqual(options.object("scheduling_state")?.int("send_date"), 2_000_000_000)
        XCTAssertEqual(request.object("input_message_content")?.object("link_preview_options")?.bool("force_large_media"), true)
        try assertFits()
    }

    func testTopicsAndReplies() throws {
        for topic: SendOptions.Topic in [.thread(1), .forum(2), .directMessages(3), .savedMessages(4)] {
            account.sendText("x", to: 7, options: SendOptions(topic: topic))
            XCTAssertEqual(SendOptions.Topic(server.requests.last?.object("topic_id")), topic)
        }
        account.sendText("x", to: 7, options: SendOptions(reply: .message(5, chat: 8), schedule: .whenOnline))
        XCTAssertEqual(server.requests.last?.object("reply_to")?.json(), #"{"@type":"inputMessageReplyToExternalMessage","chat_id":8,"message_id":5}"#)
        account.sendText("x", to: 7, options: SendOptions(reply: .story(2, poster: 7)))
        XCTAssertEqual(server.requests.last?.object("reply_to")?.type, "inputMessageReplyToStory")
        try assertFits()
    }

    /// Media, stickers and GIFs keep the reply, and their files sit where TDLib reads them.
    func testMediaKeepsTheReply() throws {
        let sticker = TDObject("sticker", ["sticker": ["@type": "file", "id": 11], "width": 512, "height": 500, "emoji": "🐧"])
        let gif = TDObject("animation", ["animation": ["@type": "file", "id": 12], "duration": 2, "width": 320, "height": 200])
        let contents = [Account.stickerContent(sticker), Account.animationContent(gif)]
            + ["a.jpg", "a.mp4", "a.gif", "a.zip"].map { Account.fileContent(path: "/tmp/\($0)", asMedia: true) }
            + [Account.fileContent(path: "/tmp/a.jpg", asMedia: false)]
        for content in contents { account.send(content: content, to: 7, options: SendOptions(reply: .message(5))) }
        XCTAssertEqual(server.requests.map { $0.object("reply_to")?.int("message_id") }, Array(repeating: 5, count: 7))
        XCTAssertEqual(server.requests.compactMap { $0.object("input_message_content")?.type }, [
            "inputMessageSticker", "inputMessageAnimation", "inputMessagePhoto", "inputMessageVideo", "inputMessageAnimation", "inputMessageDocument", "inputMessageDocument",
        ])
        XCTAssertEqual(server.requests[2].object("input_message_content")?.object("photo")?.object("photo")?.string("path"), "/tmp/a.jpg")
        account.sendAlbum([contents[2], contents[3]], to: 7, options: SendOptions(reply: .message(5), silent: true))
        XCTAssertEqual(server.requests.last?.objects("input_message_contents").count, 2)
        XCTAssertEqual(server.requests.last?.object("reply_to")?.int("message_id"), 5)
        try assertFits()
    }

    func testForward() throws {
        account.forwardMessages([9, 3, 5], from: 7, to: [1, 2], comment: " look ", options: SendOptions(reply: .message(5), silent: true, effect: 4))
        XCTAssertEqual(server.requests.map(\.type), ["sendMessage", "forwardMessages", "sendMessage", "forwardMessages"])
        let forward = server.requests[1]
        XCTAssertEqual(forward["message_ids"] as? [Int], [3, 5, 9], "increasing, as TDLib wants")
        XCTAssertNil(forward["reply_to"])
        XCTAssertNil(forward.object("options")?["effect_id"], "an effect only with one message")
        XCTAssertTrue(server.requests.allSatisfy { $0.object("options")?.bool("disable_notification") == true })
        XCTAssertNil(server.requests[0]["reply_to"])
        server.reset()
        account.forwardMessages(Array(1...150), from: 7, to: [1])
        XCTAssertEqual(server.requests.map { ($0["message_ids"] as? [Any])?.count }, [100, 50])
        try assertFits()
    }

    func testSendAs() throws {
        account.sendText("x", to: 7, options: SendOptions(sendAs: .chat(-100)))
        XCTAssertEqual(server.requests.map(\.type), ["setChatMessageSender", "sendMessage"])
        try assertFits()
        // Refused: nothing is sent under the wrong name.
        server.reset()
        server.fail("setChatMessageSender", "CHAT_ADMIN_REQUIRED")
        var failure: TDError?
        account.sendText("x", to: 7, options: SendOptions(sendAs: .chat(-100))) { if case .failure(let error) = $0 { failure = error } }
        XCTAssertEqual(server.requests.map(\.type), ["setChatMessageSender"])
        XCTAssertEqual(failure?.message, "CHAT_ADMIN_REQUIRED")
        // Already the chat's sender: no change is sent.
        account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": 7, "title": "x", "message_sender_id": ["@type": "messageSenderChat", "chat_id": -100]]]))
        server.reset()
        account.sendText("x", to: 7, options: SendOptions(sendAs: .chat(-100)))
        XCTAssertEqual(server.requests.map(\.type), ["sendMessage"])
    }

    func testErrorsAreReported() {
        var seen: String?
        account.onError = { seen = $0.message }
        server.fail("sendMessage", "PEER_FLOOD")
        account.sendText("x", to: 7)
        XCTAssertEqual(seen, "PEER_FLOOD")
    }

    /// The schema check finds what TDLib would refuse: this client once sent a bare file where TDLib reads an inputPhoto.
    func testSchemaFindsMistakes() throws {
        let schema = try XCTUnwrap(TDSchema.shared)
        XCTAssertEqual(schema.problems(TDObject("sendMessage", ["chat_id": 1, "reply": 2])), ["sendMessage.reply: no such field"])
        XCTAssertEqual(schema.problems(TDObject("inputMessagePhoto", ["photo": ["@type": "inputFileLocal", "path": "x"]])),
                       ["inputMessagePhoto.photo: inputFileLocal is not inputPhoto"])
        XCTAssertEqual(schema.problems(TDObject("nonsense")), ["nonsense: no such type"])
    }
}

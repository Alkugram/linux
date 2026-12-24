@testable import AlkuCore
import Foundation
import TDClient
import XCTest

/// What a message answers: the quoted part and messages of other chats.
final class MessageReplyTests: XCTestCase {
    private func message(_ reply: [String: Any]) throws -> HistoryMessage {
        let object = TDObject("message", ["id": 9, "chat_id": 5, "reply_to": reply.merging(["@type": "messageReplyToMessage"]) { $1 },
                                          "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "yes"] as [String: Any]] as [String: Any]])
        if let schema = TDSchema.shared { XCTAssertEqual(schema.problems(TDObject(reply.merging(["@type": "messageReplyToMessage"]) { $1 })), []) }
        // As the history keeps it on disk.
        return try JSONDecoder().decode(HistoryMessage.self, from: JSONEncoder().encode(HistoryMessage(object)))
    }
    private func quote(_ text: String, manual: Bool = true) -> [String: Any] {
        ["@type": "textQuote", "text": ["@type": "formattedText", "text": text, "entities": []] as [String: Any], "position": 4, "is_manual": manual]
    }

    func testRepliesInTheChat() throws {
        let plain = try message(["chat_id": 5, "message_id": 3])
        XCTAssertEqual(plain.replyTo, 3)
        XCTAssertNil(plain.reply)
        XCTAssertEqual(plain.replyTarget, "reply:3")
        let quoted = try message(["chat_id": 5, "message_id": 3, "quote": quote("part")])
        XCTAssertEqual(quoted.replyTo, 3)
        XCTAssertEqual(quoted.replyQuote?.text.text, "part")
        XCTAssertEqual(quoted.replyQuote?.position, 4)
        XCTAssertNil(quoted.repliedElsewhere)
        XCTAssertEqual(quoted.replyTarget, "quoted:9")
        XCTAssertNil(try message(["chat_id": 5, "message_id": 3, "quote": quote("the beginning", manual: false)]).replyQuote)
    }

    func testRepliesToOtherChats() throws {
        let content: [String: Any] = ["@type": "messageText", "text": ["@type": "formattedText", "text": "there", "entities": []] as [String: Any]]
        let known = try message(["chat_id": 7, "message_id": 30, "origin": ["@type": "messageOriginChannel", "chat_id": 7, "message_id": 30] as [String: Any], "content": content])
        XCTAssertNil(known.replyTo)
        XCTAssertEqual(known.repliedElsewhere?.id, 30)
        XCTAssertEqual(known.repliedElsewhere?.chatId, 7)
        XCTAssertEqual(known.repliedElsewhere?.senderId, 7)
        XCTAssertEqual(known.repliedElsewhere?.text, "there")
        let hidden = try message(["chat_id": 0, "message_id": 0, "origin": ["@type": "messageOriginHiddenUser", "sender_name": "Olga"] as [String: Any], "quote": quote("part")])
        XCTAssertNil(hidden.replyTo)
        XCTAssertEqual(hidden.repliedElsewhere?.senderName, "Olga")
        XCTAssertEqual(hidden.repliedElsewhere?.text, "part")
        XCTAssertEqual(hidden.replyTarget, "quoted:9")
    }

    func testWhereAQuoteIs() {
        let text = "one two one two one"
        XCTAssertEqual(HistoryMessage.range(of: "one", near: 8, in: text), 8..<11)
        XCTAssertEqual(HistoryMessage.range(of: "one", near: 14, in: text), 16..<19)
        XCTAssertEqual(HistoryMessage.range(of: "one", near: nil, in: text), 0..<3)
        XCTAssertNil(HistoryMessage.range(of: "three", near: 0, in: text))
        XCTAssertNil(HistoryMessage.range(of: "", near: 0, in: text))
    }
}

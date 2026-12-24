@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
@testable import TDClient
import XCTest

/// Summaries of long messages on a fake TDLib.
@MainActor
final class SummaryTests: AITestCase {
    func long(_ id: Int64, language: String = "en", edited: Int = 0) -> TDObject {
        TDObject("message", ["id": id, "chat_id": 2001, "date": 1_700_000_000, "edit_date": edited, "is_outgoing": false, "summary_language_code": language, "sender_id": ["@type": "messageSenderUser", "user_id": 2001] as [String: Any],
                             "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": DemoServer.long, "entities": [Any]()] as [String: Any]] as [String: Any]])
    }

    func testASummaryTakesTheTextsPlaceAndGivesItBack() throws {
        history.show(2001)
        let summaries = MessageSummaries(account: account, history: history, translation: translation, strings: Strings(language: "en"))
        let message = HistoryMessage(long(77_001))
        account.history.insert([long(77_001)])
        XCTAssertTrue(summaries.offers(message))
        XCTAssertFalse(summaries.offers(HistoryMessage(long(77_002, language: ""))))
        history.publish()
        let before = history.bubbleFrame(row: try XCTUnwrap(history.rows(forMessage: 77_001).first))?.height ?? 0
        XCTAssertTrue(server.requests("summarizeMessage").isEmpty)
        server.hold("summarizeMessage")
        summaries.summarize(message)
        summaries.summarize(message) // once is enough
        XCTAssertEqual(try checked("summarizeMessage").count, 1)
        XCTAssertFalse(summaries.offers(message))
        XCTAssertEqual(history.display?(message).text, DemoServer.long)
        server.release("summarizeMessage", TDObject("formattedText", ["text": "Short.", "entities": [Any]()]))
        XCTAssertEqual(history.display?(message).text, "Short.")
        // An edited message is another text.
        XCTAssertEqual(history.display?(HistoryMessage(long(77_001, edited: 5))).text, DemoServer.long)
        history.publish()
        let row = try XCTUnwrap(history.rows(forMessage: 77_001).first)
        XCTAssertLessThan(history.bubbleFrame(row: row)?.height ?? 0, before)
        XCTAssertTrue(history.hits(row: row).contains { $0.target == "summary:2001:77001" })
        XCTAssertTrue(history.hits(row: row).contains { $0.target == "cocoon:about" })
        summaries.clear(chat: 2001, message: 77_001)
        XCTAssertEqual(history.display?(message).text, DemoServer.long)
        // Asked once.
        summaries.summarize(message)
        XCTAssertEqual(server.requests("summarizeMessage").count, 1)
        XCTAssertEqual(history.display?(message).text, "Short.")
    }

    func testAFailedSummaryIsTold() {
        let summaries = MessageSummaries(account: account, history: history, translation: translation, strings: Strings(language: "en"))
        var told: [String] = []
        summaries.onToast = { told.append($0) }
        server.fail("summarizeMessage", "SUMMARY_FAILED")
        let message = HistoryMessage(long(77_001))
        summaries.summarize(message)
        XCTAssertEqual(told.count, 1)
        XCTAssertTrue(summaries.offers(message))
    }
}

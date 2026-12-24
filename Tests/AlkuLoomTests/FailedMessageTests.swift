@testable import AlkuLoom
import AlkuCore
import TDClient
import XCTest

final class FailedMessageTests: XCTestCase {
    func failure(_ code: String, canRetry: Bool = true) -> HistoryMessage.SendFailure? {
        HistoryMessage.SendFailure(TDObject("messageSendingStateFailed", ["can_retry": canRetry, "error": ["@type": "error", "code": 400, "message": code]]))
    }

    func testFailureWords() {
        let fake = PresenceTests.Fake(), group = fake.account.store.chats[-100], channel = fake.account.store.chats[-200]
        func words(_ code: String, _ chat: ChatSummary?, canRetry: Bool = true) -> ChatSendFailure { ChatSendFailure(failure(code, canRetry: canRetry), chat: chat, strings: fake.strings) }
        XCTAssertEqual(words("SLOWMODE_WAIT_65", group).text, "Slow Mode is active. Try again in 1:05.")
        XCTAssertTrue(words("SLOWMODE_WAIT_65", group).allowsRetry)
        XCTAssertEqual(words("CHAT_WRITE_FORBIDDEN", group).text, "You can’t send messages in this chat right now.")
        XCTAssertFalse(words("CHAT_WRITE_FORBIDDEN", group).allowsRetry)
        XCTAssertEqual(words("CHAT_WRITE_FORBIDDEN", channel).text, "You can’t post in this channel right now.")
        XCTAssertEqual(words("CHAT_SEND_PLAIN_FORBIDDEN", group).text, "You can’t send text messages in this chat.")
        XCTAssertTrue(words("SOMETHING_NEW", group).text.contains("SOMETHING_NEW"))
        XCTAssertFalse(words("SOMETHING_NEW", group, canRetry: false).allowsRetry, "TDLib has the last word")
        for code in ["BALANCE_TOO_LOW", "PEER_FLOOD", "SENDING_TOO_FAST", "SCHEDULE_TOO_MUCH", "VOICE_MESSAGES_FORBIDDEN", "PRIVACY_PREMIUM_REQUIRED", "TOPIC_CLOSED"] {
            let text = words(code, group).text
            XCTAssertFalse(text.isEmpty || !text.contains(" ") || text.contains("%"), "\(code): \(text)")
        }
    }

    func testResendAndDelete() {
        let fake = PresenceTests.Fake()
        fake.account.resend(10, [7, 5])
        let request = fake.take("resendMessages").first
        XCTAssertEqual(request?["message_ids"] as? [Int64], [5, 7], "in increasing order")
        XCTAssertEqual(request?.int("chat_id"), 10)
        fake.account.deleteMessages(10, [5], revoke: false)
        XCTAssertEqual(fake.take("deleteMessages").first?.bool("revoke"), false)
        let shot = PresenceTests.Fake(shot: true)
        shot.account.resend(10, [5])
        XCTAssertEqual(shot.types, [])
    }
}

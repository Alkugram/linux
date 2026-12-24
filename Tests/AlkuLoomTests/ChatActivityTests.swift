@testable import AlkuLoom
@testable import AlkuCore
import Foundation
import TDClient
import XCTest

final class ChatActivityTests: XCTestCase {
    typealias Fake = PresenceTests.Fake

    func update(_ chat: Int64, _ sender: Int64, _ action: String?, emoji: String? = nil) -> TDObject {
        var fields: [String: Any] = ["chat_id": chat, "sender_id": ["@type": "messageSenderUser", "user_id": sender]]
        if let action { fields["action"] = ["@type": action, "emoji": emoji ?? ""] }
        return TDObject("updateChatAction", fields)
    }

    func text(_ activities: ChatActivities, _ chat: Int64, isPrivate: Bool, _ language: String = "en") -> ChatActivityText? {
        let names: [Int64: (String, String)] = [10: ("Ann Lee", "Ann"), 11: ("Bob Ray", "Bob"), 12: ("Cid", "Cid")]
        return ChatActivityText.resolve(activities.activities(chat), isPrivate: isPrivate, strings: Strings(language: language)) { id, compact in
            compact ? names[id]!.1 : names[id]!.0
        }
    }

    func testReceived() {
        let activities = ChatActivities()
        var time = Date()
        var changes = 0
        activities.now = { time }
        activities.onChange = { _ in changes += 1 }
        activities.handle(update(10, 10, "chatActionTyping"))
        XCTAssertEqual(text(activities, 10, isPrivate: true), ChatActivityText(animation: .typing, text: "typing"))
        activities.handle(update(10, 10, "chatActionTyping"))
        XCTAssertEqual(changes, 1, "the same status again changes nothing")
        activities.handle(update(10, 10, "chatActionRecordingVoiceNote"))
        XCTAssertEqual(text(activities, 10, isPrivate: true), ChatActivityText(animation: .recording, text: "recording voice"))
        activities.handle(update(10, 10, "chatActionCancel"))
        XCTAssertNil(text(activities, 10, isPrivate: true))
        activities.handle(update(10, 10, "chatActionTyping"))
        time += 9
        XCTAssertNil(text(activities, 10, isPrivate: true), "a status whose cancel never came goes away")

        activities.handle(update(-1, 10, "chatActionUploadingPhoto"))
        XCTAssertEqual(text(activities, -1, isPrivate: false), ChatActivityText(animation: .uploading, text: "Ann is sending a photo"))
        activities.handle(update(-1, 11, "chatActionUploadingPhoto"))
        XCTAssertEqual(text(activities, -1, isPrivate: false)?.text, "Ann Lee and 1 others are sending photos")
        activities.handle(update(-1, 11, "chatActionTyping"))
        XCTAssertEqual(text(activities, -1, isPrivate: false), ChatActivityText(animation: .typing, text: "Ann, Bob"))
        activities.handle(update(-1, 12, "chatActionTyping"))
        XCTAssertEqual(text(activities, -1, isPrivate: false)?.text, "Ann Lee and 2 others are typing")
        activities.handle(update(-2, 10, "chatActionWatchingAnimations", emoji: "🎉"))
        XCTAssertEqual(text(activities, -2, isPrivate: false)?.text, "Ann is watching 🎉")
        XCTAssertEqual(text(activities, -2, isPrivate: true)?.text, "watching 🎉")
    }

    func actions(_ requests: [TDObject]) -> [String] { requests.map { "\($0.int("chat_id") ?? 0) \(($0.object("action")?.type ?? "").dropFirst(10))" } }

    func make(shot: Bool = false) -> (Fake, ActivitySender, (TimeInterval) -> Void) {
        let fake = Fake(shot: shot), sender = ActivitySender(account: fake.account)
        var time = Date()
        sender.now = { time }
        return (fake, sender, { seconds in time += seconds; sender.tick() })
    }

    func testSentWhileTyping() {
        let (fake, sender, wait) = make()
        sender.typed("h", in: 10)
        XCTAssertEqual(actions(fake.take("sendChatAction")), ["10 Typing"])
        wait(2); sender.typed("he", in: 10)
        wait(2); sender.typed("hel", in: 10)
        XCTAssertEqual(fake.types, [], "not with every letter")
        wait(1.5); sender.typed("hell", in: 10)
        XCTAssertEqual(actions(fake.take("sendChatAction")), ["10 Typing"], "again after five seconds")
        wait(4)
        XCTAssertEqual(actions(fake.take("sendChatAction")), ["10 Cancel"], "four seconds without a change")
        wait(10)
        sender.typed("hello", in: 10)
        sender.typed("", in: 10)
        XCTAssertEqual(actions(fake.take("sendChatAction")), ["10 Typing", "10 Cancel"], "sent")
        sender.typed("", in: 10)
        XCTAssertEqual(fake.types, [])
        sender.typed("a", in: 10)
        sender.typed("b", in: 20)
        XCTAssertEqual(actions(fake.take("sendChatAction")), ["10 Typing", "10 Cancel", "20 Typing"])
        sender.stop()
    }

    func testRecordingGoesOnUntilItStops() {
        let (fake, sender, wait) = make()
        sender.recording(video: false, in: -100)
        wait(4); wait(4)
        sender.stop()
        XCTAssertEqual(actions(fake.take("sendChatAction")), ["-100 RecordingVoiceNote", "-100 RecordingVoiceNote", "-100 RecordingVoiceNote", "-100 Cancel"])
    }

    func testWhoIsNeverTold() {
        let (fake, sender, _) = make()
        sender.typed("x", in: 1) // Saved Messages
        sender.typed("x", in: -200) // a channel
        sender.allows = { _ in false } // Ghost Mode or the chat's rule
        sender.typed("x", in: 10)
        XCTAssertEqual(fake.types, [])
        let (shot, inShot, _) = make(shot: true)
        inShot.typed("x", in: 10)
        inShot.recording(video: true, in: 10)
        inShot.stop()
        XCTAssertEqual(shot.types, [])
        let settings = LocalSettings(url: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("typing-\(UUID().uuidString).json"))
        let rules = ChatRules(settings)
        XCTAssertTrue(rules.sendsTyping(10))
        rules.toggle("rule.noTyping", 10)
        XCTAssertFalse(rules.sendsTyping(10))
        XCTAssertTrue(rules.sendsTyping(20))
        settings.set("alkugram.ghostMode", true)
        XCTAssertFalse(rules.sendsTyping(20))
    }
}

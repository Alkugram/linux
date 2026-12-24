import AlkuCore
@testable import AlkuLoom
import LoomCore
import TDClient
import XCTest

/// The chat's calendar against made-up answers of TDLib.
@MainActor
final class ChatCalendarTests: XCTestCase {
    private func value(_ record: Value, _ key: String) -> Value? { if case let .record(fields) = record { return fields[key] }; return nil }

    func testADayWithAPhotoShowsIt() async throws {
        let (account, demo, day) = make()
        defer { withExtendedLifetime(demo) {} }
        let calendar = ChatCalendar(account: account, strings: Strings(language: "en"))
        calendar.describe = { _ in ChatMenuChat(kind: .user, muted: false, isProtected: false) }
        let state = calendar.open(5, current: day, scale: 2)
        XCTAssertEqual(state["canSelectInitially"], .bool(true))
        try await Task.sleep(nanoseconds: 200_000_000)
        let shown = calendar.previews
        XCTAssertNotNil(value(shown, String(Int(day.timeIntervalSince1970))))
        XCTAssertNil(value(shown, String(Int(day.timeIntervalSince1970) - 86_400)))
    }

    func testClearingDays() async throws {
        let (account, demo, day) = make()
        let calendar = ChatCalendar(account: account, strings: Strings(language: "en"))
        var chat = ChatMenuChat(kind: .user, muted: false, isProtected: false)
        calendar.describe = { _ in chat }
        _ = calendar.open(5, current: day, scale: 2)
        let start = Int(day.timeIntervalSince1970)
        var asked: [TDObject] = []
        demo.server.on("deleteChatMessagesByDate") { asked.append($0); return TDObject("ok") }
        demo.server.on("deleteMessages") { asked.append($0); return TDObject("ok") }

        XCTAssertEqual(calendar.prepare(day, day.addingTimeInterval(-86_400)), .null, "the end before the start")
        XCTAssertEqual(calendar.prepare(day, Date().addingTimeInterval(3 * 86_400)), .null, "days to come")
        var result = await calendar.clear(everyone: true)
        XCTAssertEqual(result.outcome, "cancelled", "nothing without an accepted plan")
        XCTAssertTrue(asked.isEmpty)

        XCTAssertEqual(value(calendar.prepare(day, day), "scope"), .string("default"))
        result = await calendar.clear(everyone: true)
        XCTAssertEqual(result.outcome, "both")
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(asked.first?.type, "deleteChatMessagesByDate")
        XCTAssertEqual(asked.first?.int("min_date"), Int64(start))
        XCTAssertEqual(asked.first?.int("max_date"), Int64(start + 86_399))
        XCTAssertEqual(asked.first?.bool("revoke"), true)

        // A group without the right to delete others' messages: only the user's own of that day.
        asked = []
        chat = ChatMenuChat(kind: .supergroup, muted: false, isProtected: false)
        XCTAssertEqual(value(calendar.prepare(day, day), "scope"), .string("own"))
        result = await calendar.clear(everyone: false)
        XCTAssertEqual(result.outcome, "messages")
        XCTAssertEqual((asked.first?["message_ids"] as? [Any])?.compactMap { ($0 as? NSNumber)?.int64Value }, [30])
        XCTAssertEqual(asked.first?.bool("revoke"), true)

        chat.kind = .channel
        XCTAssertEqual(calendar.prepare(day, day), .null, "a channel's reader clears nothing")
    }

    /// A chat of five messages, ten apart in id: one the day before, three on the day (the second the user's own), one after.
    private func make() -> (Account, DemoServer, Date) {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("calendar-\(UUID().uuidString)")
        let demo = DemoServer()
        demo.log = { _ in }
        let account = Account(config: AccountConfig(directory: directory, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        let day = Calendar(identifier: .gregorian).startOfDay(for: Date(timeIntervalSinceNow: -5 * 86_400)), start = Int(day.timeIntervalSince1970)
        let dates = [(10, start - 60), (20, start), (30, start + 100), (40, start + 86_399), (50, start + 86_400)]
        let messages = dates.map { id, date -> [String: Any] in
            let photo: [String: Any] = ["@type": "photo", "sizes": [["@type": "photoSize", "type": "m", "width": 320, "height": 240,
                "photo": ["@type": "file", "id": 900 + id, "local": ["@type": "localFile", "path": "/tmp/\(id).jpg", "is_downloading_completed": true] as [String: Any]] as [String: Any]] as [String: Any]]]
            return ["@type": "message", "id": id, "chat_id": 5, "date": date, "is_outgoing": id == 30,
                    "content": ["@type": "messagePhoto", "photo": photo] as [String: Any]]
        }
        demo.server.on("getChatMessageCalendar") { request in
            XCTAssertEqual(request.object("filter")?.type, "searchMessagesFilterPhotoAndVideo")
            return TDObject("messageCalendar", ["total_count": 1, "days": request.int("from_message_id") == 0 ? [["@type": "messageCalendarDay", "total_count": 3, "message": messages[3]] as [String: Any]] : []])
        }
        demo.server.on("getChatMessageByDate") { request in messages.last { ($0["date"] as? Int ?? 0) <= Int(request.int("date") ?? 0) }.map { TDObject("message", $0) } ?? TDObject("error", ["code": 404]) }
        demo.server.on("getChatHistory") { request in
            let from = Int(request.int("from_message_id") ?? 0), newest = messages.reversed().map { $0 }
            let index = newest.firstIndex { ($0["id"] as? Int ?? 0) == from }.map { $0 + Int(request.int("offset") ?? 0) + (request.int("offset") == 0 ? 1 : 0) } ?? 0
            return TDObject("messages", ["messages": Array(newest.dropFirst(max(0, index)).prefix(2))])
        }
        return (account, demo, day)
    }
}

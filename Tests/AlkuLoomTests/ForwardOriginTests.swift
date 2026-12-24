@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

@MainActor
final class ForwardOriginTests: XCTestCase {
    private var folder: URL!
    private var account: Account!
    private var history: ChatHistoryLibrary!
    private var demo: DemoServer!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("forward-\(UUID().uuidString)")
        demo = DemoServer()
        demo.log = { _ in }
        demo.installMenu()
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: Strings(language: "en"))
        history.loadsFromServer = false
        history.width = 700
        account.history.insert(Demo.messages())
    }

    override func tearDown() async throws {
        (account, history, demo) = (nil, nil, nil)
        try? FileManager.default.removeItem(at: folder)
    }

    private func wait(_ seconds: Double) async throws { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    private func buttons() -> [(rect: CGRect, target: String, row: Int)] {
        history.rowsWithHits.flatMap { row in history.hits(row: row).filter { $0.target.hasPrefix("goto:") || $0.target.hasPrefix("share:") }.map { ($0.rect, $0.target, row) } }
    }

    func testOwnForwardsRememberTheirSource() async throws {
        let post = try XCTUnwrap(account.history.messages(3001).last { $0.contentType == "messageText" }), me = try XCTUnwrap(account.store.myId)
        history.show(2001)
        account.forwardMessages([post.id], from: 3001, to: [2001])
        account.forwardMessages([post.id], from: 3001, to: [me], asCopy: true)
        try await wait(0.6)
        let sent = try XCTUnwrap(account.history.messages(2001).last)
        XCTAssertEqual(account.forwardSources.source(chat: 2001, message: sent.id)?.message, post.id)
        history.show(2001)
        let button = try XCTUnwrap(buttons().first)
        XCTAssertEqual(button.target, "goto:3001:\(post.id)")
        XCTAssertLessThan(button.rect.maxX, try XCTUnwrap(history.bubbleFrame(row: button.row)).minX, "the user's own have it on the left")
        // It is there after a restart; copies hide where they came from.
        let again = ForwardSources(url: folder.appendingPathComponent("alkugram/forward-sources.json"))
        XCTAssertEqual(again.source(chat: 2001, message: sent.id)?.chat, 3001)
        history.show(me)
        XCTAssertTrue(buttons().isEmpty)
    }

    func testSavedMessagesNameTheirSource() async throws {
        let post = try XCTUnwrap(account.history.messages(3001).last { $0.contentType == "messageText" }), me = try XCTUnwrap(account.store.myId)
        account.history.insert([TDObject("message", ["id": 1, "chat_id": me, "date": 1_700_000_000, "is_outgoing": true, "sender_id": ["@type": "messageSenderUser", "user_id": me] as [String: Any],
                                                    "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "first"] as [String: Any]] as [String: Any]])])
        history.show(me)
        account.forwardMessages([post.id], from: 3001, to: [me])
        try await wait(0.6)
        history.show(me)
        XCTAssertEqual(buttons().map(\.target), ["goto:3001:\(post.id)"])
    }

    func testTheForwardedNameLeadsToThePersonOrThePost() {
        func message(_ id: Int64, _ origin: [String: Any]) -> TDObject {
            TDObject("message", ["id": id, "chat_id": 2002, "date": 1_700_000_000, "is_outgoing": false, "sender_id": ["@type": "messageSenderUser", "user_id": 2002] as [String: Any],
                                 "forward_info": ["@type": "messageForwardInfo", "date": 1_699_000_000, "origin": origin] as [String: Any],
                                 "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "passed on"] as [String: Any]] as [String: Any]])
        }
        func targets() -> Set<String> { Set(history.rowsWithHits.flatMap { history.hits(row: $0).map(\.target) }) }
        account.history.insert([message(900_001, ["@type": "messageOriginUser", "sender_user_id": 2005])])
        history.show(2002)
        XCTAssertTrue(targets().contains("peer:2005"))
        account.history.insert([message(900_002, ["@type": "messageOriginChannel", "chat_id": 4001, "message_id": 77, "author_signature": ""])])
        history.show(2001)
        history.show(2002)
        XCTAssertTrue(targets().contains("goto:4001:77"))
        XCTAssertFalse(targets().contains("peer:4001"))
    }

    func testAPictureWithEverythingIsOneRow() throws {
        // A post with a picture, a caption and a forward line: one bubble, one button.
        let id = try XCTUnwrap(account.history.messages(4001).first { $0.photo != nil }?.id)
        history.show(4001)
        XCTAssertEqual(buttons().filter { $0.target == "share:4001:\(id)" }.count, 1)
        XCTAssertEqual(history.messageRows.filter { $0.1 == id }.count, 1)
    }

    func testEditedToday() {
        let zone = TimeZone(secondsFromGMT: 0)!, en = Locale(identifier: "en_US"), noon = Date(timeIntervalSince1970: 1_700_049_600) // 15 Nov 2023, 12:00
        XCTAssertEqual(TimeFormat.relative(1_700_042_400, now: noon, today: "today at %@", locale: en, timeZone: zone), "today at 10:00 AM")
        XCTAssertEqual(TimeFormat.relative(1_699_956_000, now: noon, today: "today at %@", locale: en, timeZone: zone), "Nov 14, 2023, 10:00:00 AM")
    }
}

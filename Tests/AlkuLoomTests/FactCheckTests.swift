@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

@MainActor
final class FactCheckTests: XCTestCase {
    private func record(_ value: Value?) -> LoomRecord? { if case .record(let r)? = value { return r }; return nil }

    func testShownUnderTheTextAndOpened() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fact-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let demo = DemoServer()
        demo.log = { _ in }
        let account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: Strings(language: "en"))
        history.loadsFromServer = false
        account.history.insert(Demo.messages())
        let chat: Int64 = 2001, id = try XCTUnwrap(account.history.messages(chat).first { $0.contentType == "messageText" }).id
        func message() -> HistoryMessage { account.history.messages(chat).first { $0.id == id }! }
        func row() -> (CGFloat, LoomRecord?) {
            let (height, value) = history.bubbleRow(message(), group: false, showsName: false, showsAvatar: false, neighbors: .make(mergedAbove: false, mergedBelow: false))
            return (height, record(record(record(value)?["chrome"])?["fc"]))
        }
        let before = row()
        XCTAssertNil(before.1)
        account.history.apply(DemoServer.factCheck(chat, id, long: true))
        XCTAssertEqual(message().factCheck?.country, "DE")
        let closed = row()
        XCTAssertGreaterThan(closed.0, before.0)
        XCTAssertNotNil(record(closed.1?["tx"])?["m"]?.asString)
        XCTAssertNotNil(record(closed.1?["ar"]))
        XCTAssertNil(record(closed.1?["cl"]))

        var said: String?
        XCTAssertTrue(history.handleFactCheck("factcheck:what:\(chat):\(id)") { said = $0 })
        XCTAssertEqual(said, "This clarification was provided by Germany.")
        XCTAssertTrue(history.handleFactCheck("factcheck:reveal:\(chat):\(id)") { _ in XCTFail() })
        let open = row()
        XCTAssertGreaterThan(open.0, closed.0)
        XCTAssertNil(record(open.1?["tx"])?["m"]?.asString)
        XCTAssertNotNil(record(open.1?["cl"]))
        XCTAssertFalse(history.handleFactCheck("url:x") { _ in })

        account.history.apply(DemoServer.factCheck(chat, id, long: false))
        XCTAssertNil(record(row().1?["ar"]))
        account.history.apply(TDObject("updateMessageFactCheck", ["chat_id": chat, "message_id": id]))
        XCTAssertNil(row().1)
    }
}

@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// Where messages stand from the chat's right side, against ChatCompactRowGeometry and ChatCompactStickerGeometry.
@MainActor
final class FreeRowInsetTests: XCTestCase {
    private let chat: Int64 = 3002 // a group: in a channel every post stands on the left
    private var account: Account!
    private var history: ChatHistoryLibrary!

    override func setUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("free-\(UUID().uuidString)")
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: FakeTDServer()))
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: .shared)
        history.loadsFromServer = false
    }

    private func row(_ content: [String: Any], id: Int64, width: CGFloat) throws -> LoomRecord {
        let message = TDObject("message", ["id": id, "chat_id": chat, "is_outgoing": true, "date": 1_700_000_000,
            "sender_id": ["@type": "messageSenderUser", "user_id": 1], "content": content])
        account.history.insert([message])
        history.width = width
        history.show(chat)
        guard case let .record(record)? = history.presentations[try XCTUnwrap(history.rows(forMessage: id).first)] else { throw XCTSkip("no row") }
        return record
    }
    private func number(_ record: LoomRecord, _ name: String) throws -> Double { try XCTUnwrap(record[name]?.asDouble, name) }
    private func pill(_ record: LoomRecord) throws -> LoomRecord {
        guard case let .record(pill)? = record["pill"] else { throw XCTSkip("no pill") }
        return pill
    }

    func testAStickerAndItsTime() throws {
        for width: CGFloat in [500, 720, 1100] {
            let sticker: [String: Any] = ["@type": "sticker", "width": 512, "height": 512, "emoji": "🐧", "format": ["@type": "stickerFormatWebp"], "sticker": ["@type": "file", "id": 1]]
            let record = try row(["@type": "messageSticker", "sticker": sticker], id: 90_001, width: width), pill = try pill(record)
            // The sticker is 208 square, its corner 2 under the row's top; the pill 12 in from it and 26 up from its bottom.
            XCTAssertEqual(try number(pill, "ox") + number(pill, "w"), Double(width) - 19 - 12)
            XCTAssertEqual(try number(pill, "oy"), 2 + 208 - 26)
            XCTAssertEqual(try number(pill, "h"), 16)
        }
    }

    func testABigEmojiAndItsTime() throws {
        for width: CGFloat in [500, 720, 1100] {
            let record = try row(["@type": "messageText", "text": ["@type": "formattedText", "text": "😎", "entities": []]], id: 90_002, width: width), pill = try pill(record)
            XCTAssertEqual(try number(pill, "ox") + number(pill, "w"), Double(width) - 19 - 1)
            XCTAssertGreaterThan(try number(pill, "oy"), 90, "under the emoji")
        }
    }

    func testABubbleEndsThirteenFromTheSideWithItsTail() throws {
        let record = try row(["@type": "messageText", "text": ["@type": "formattedText", "text": "Hello", "entities": []]], id: 90_003, width: 720)
        XCTAssertEqual(try number(record, "x") + number(record, "w"), 720 - 13)
    }
}

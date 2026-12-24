@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUICore
import TDClient
import XCTest

/// A message with pictures is one row and one bubble (ChatCompactMediaGeometry).
@MainActor
final class PictureRowTests: XCTestCase {
    var folder: URL!
    var account: Account!
    var history: ChatHistoryLibrary!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("picture-row-\(UUID().uuidString)")
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: FakeTDServer()))
        for update in Demo.updates() { account.store.apply(update) }
        for message in Demo.lookMessages(now: 1_700_000_000) { account.history.insert([message]) }
        let palette = try XCTUnwrap(Palette.builtIn("monochromeDark"))
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: .shared)
        history.loadsFromServer = false
        history.width = 700
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    func row(_ id: Int64, in chat: Int64) throws -> (height: Double, fields: LoomRecord, hits: [HistoryHit]) {
        var height = -1.0
        var rows: [Value] = []
        history.onRows = { if case let .list(items) = $0 { rows = items } }
        history.show(chat)
        XCTAssertEqual(history.rows(forMessage: id).count, 1, "\(id)")
        let k = try XCTUnwrap(history.rows(forMessage: id).first)
        for case let .record(item) in rows where item["k"]?.asDouble == Double(k) { height = item["h"]?.asDouble ?? -1 }
        guard case let .record(fields)? = history.presentations[k] else { throw XCTSkip("no record") }
        return (height, fields, history.hits[k] ?? [])
    }
    func number(_ r: LoomRecord, _ name: String) -> CGFloat { CGFloat(r[name]?.asDouble ?? -1) }
    func frame(_ r: LoomRecord) -> CGRect { CGRect(x: number(r, "x"), y: number(r, "y"), width: number(r, "w"), height: number(r, "h")) }
    func list(_ r: LoomRecord, _ name: String) -> [LoomRecord] { (r[name]?.asList ?? []).compactMap { if case let .record(c) = $0 { return c }; return nil } }

    func testAPhotoLiesInTheBubblesEdge() throws {
        account.history.insert([photo(900, 1280, 960)])
        let row = try row(900, in: 3002), bubble = frame(row.fields), cell = frame(try XCTUnwrap(list(row.fields, "cells").first))
        XCTAssertEqual(cell.size, CGSize(width: 320, height: 240))
        // One point of the bubble on each side, and the tail's six on the left of what others sent.
        XCTAssertEqual(cell.minX - bubble.minX, 7)
        XCTAssertEqual(bubble.maxX - cell.maxX, 1)
        XCTAssertEqual(cell.minY - bubble.minY, 1)
        XCTAssertEqual(bubble.maxY - cell.maxY, 1)
        XCTAssertEqual(row.height, 246)
        // Its corners are the bubble's, less the edge; the tail is the bubble's own.
        let first = try XCTUnwrap(list(row.fields, "cells").first)
        XCTAssertEqual(["tl", "tr", "bl", "br"].map { number(first, $0) }, [15, 15, 15, 15])
        guard case let .record(pill)? = row.fields["pill"] else { return XCTFail("no pill") }
        XCTAssertEqual(cell.maxX - frame(pill).maxX, 5)
        XCTAssertEqual(cell.maxY - frame(pill).maxY, 7)
    }

    func testACaptionStandsUnderThePictureInItsBubble() throws {
        account.history.insert([photo(901, 1280, 960, caption: "Words")])
        let row = try row(901, in: 3002), bubble = frame(row.fields), cell = frame(try XCTUnwrap(list(row.fields, "cells").first))
        let caption = try XCTUnwrap(list(row.fields, "parts").first { $0["k"]?.asString == "caption" })
        XCTAssertEqual(number(caption, "x"), cell.minX + 11)
        XCTAssertEqual(number(caption, "y"), cell.maxY + 7)
        XCTAssertEqual(row.fields["pill"], .null)
        XCTAssertTrue(bubble.contains(cell))
        XCTAssertEqual(row.height, Double(bubble.height) + 4)
        XCTAssertEqual(Double(bubble.maxY), Double(cell.maxY) + 7 + 16 + 8, accuracy: 1, "one line of 13 points, 10 under it to the row's end")
        // The lower corners are the album's inner ones.
        XCTAssertEqual(number(try XCTUnwrap(list(row.fields, "cells").first), "bl"), 5)
        // The words can be selected, and a click on them does not open the picture.
        XCTAssertEqual(history.selectables.values.flatMap { $0 }.filter { $0.message.id == 901 }.count, 1)
        let k = try XCTUnwrap(history.rows(forMessage: 901).first)
        XCTAssertNil(history.target(row: k, at: CGPoint(x: number(caption, "x") + 5, y: number(caption, "y") + 8)))
        XCTAssertEqual(history.target(row: k, at: CGPoint(x: cell.midX, y: cell.midY)), "media:3002:901")
        XCTAssertFalse(history.isBeside(row: k, at: CGPoint(x: number(caption, "x") + 5, y: number(caption, "y") + 8)))
    }

    func testANarrowPictureLiesOnABlurredCopy() throws {
        account.history.insert([photo(902, 600, 1200, caption: "Words"), photo(903, 600, 1200)])
        let with = list(try row(902, in: 3002).fields, "cells"), without = list(try row(903, in: 3002).fields, "cells")
        XCTAssertEqual(with.map { $0["img"]?.asString }, ["media:cards:blur:photo:902:demo", "photo:902:demo"])
        XCTAssertEqual(frame(with[0]).width, 320)
        XCTAssertEqual(number(with[1], "iw"), 160)
        XCTAssertEqual(number(with[1], "ix"), 80)
        XCTAssertEqual(without.count, 1)
        XCTAssertEqual(frame(without[0]).width, 160)
    }

    func testSizes() {
        // ChatLayoutUtils: a small picture is not blown up; a tiny one is.
        XCTAssertEqual(ChatHistoryLibrary.photoSize(CGSize(width: 200, height: 150), block: 450, captioned: false), CGSize(width: 200, height: 150))
        XCTAssertEqual(ChatHistoryLibrary.photoSize(CGSize(width: 50, height: 40), block: 450, captioned: false), CGSize(width: 200, height: 160))
        XCTAssertEqual(ChatHistoryLibrary.photoSize(CGSize(width: 2000, height: 100), block: 250, captioned: false), CGSize(width: 250, height: 46))
        XCTAssertEqual(ChatHistoryLibrary.clipSize(CGSize(width: 1280, height: 720), isVideo: true, block: 450, captioned: false), CGSize(width: 420, height: 236))
        XCTAssertEqual(ChatHistoryLibrary.clipSize(CGSize(width: 720, height: 1280), isVideo: true, block: 450, captioned: true), CGSize(width: 320, height: 320))
    }

    /// A file and a map under a channel's post keep their comments in their own bubble too.
    func testCommentsOfAFile() throws {
        let content: [String: Any] = ["@type": "messageDocument", "caption": ["@type": "formattedText", "text": ""] as [String: Any],
                                      "document": ["@type": "document", "file_name": "a.txt", "mime_type": "text/plain", "document": ["@type": "file", "id": 9, "size": 10] as [String: Any]] as [String: Any]]
        account.history.insert([TDObject(["@type": "message", "id": 60_070, "chat_id": Demo.lookChat, "date": 1_700_000_000, "is_channel_post": true,
            "sender_id": ["@type": "messageSenderChat", "chat_id": Demo.lookChat] as [String: Any], "content": content,
            "interaction_info": ["@type": "messageInteractionInfo", "view_count": 5, "reply_info": ["@type": "messageReplyInfo", "reply_count": 3] as [String: Any]] as [String: Any]])])
        let row = try row(60_070, in: Demo.lookChat), bubble = frame(row.fields)
        XCTAssertEqual(row.height, Double(bubble.height) + 4)
        guard case let .record(backdrop)? = row.fields["bubble"] else { return XCTFail("no bubble") }
        XCTAssertEqual(frame(backdrop), bubble)
        let comments = try XCTUnwrap(row.hits.first { $0.target == "comments:60070" })
        XCTAssertEqual(comments.rect, CGRect(x: bubble.minX, y: bubble.maxY - 42, width: bubble.width, height: 42))
        XCTAssertTrue(row.hits.contains { $0.target.hasPrefix("share:") }, "a post with a file can be shared")
    }

    func photo(_ id: Int64, _ width: Int, _ height: Int, caption: String = "") -> TDObject {
        TDObject(["@type": "message", "id": id, "chat_id": 3002, "date": Int(id), "is_outgoing": false, "sender_id": ["@type": "messageSenderUser", "user_id": 2001] as [String: Any],
            "content": ["@type": "messagePhoto", "caption": ["@type": "formattedText", "text": caption] as [String: Any], "photo": ["@type": "photo", "sizes": [["@type": "photoSize", "width": width, "height": height,
                "photo": ["@type": "file", "id": id, "local": ["@type": "localFile", "is_downloading_completed": true, "path": "demo"] as [String: Any]] as [String: Any]] as [String: Any]]] as [String: Any]] as [String: Any]])
    }
}

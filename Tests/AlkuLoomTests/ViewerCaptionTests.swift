@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// The caption over the media viewer's picture (MediaViewer+Caption.swift, the Mac's GalleryCaptionPanel).
@MainActor
final class ViewerCaptionTests: XCTestCase {
    private func message(_ text: String) -> HistoryMessage {
        HistoryMessage(TDObject([
            "@type": "message", "id": 5, "chat_id": 2001, "date": 1_700_000_000, "sender_id": ["@type": "messageSenderUser", "user_id": 2001],
            "content": ["@type": "messagePhoto",
                        "caption": ["@type": "formattedText", "text": text,
                                    "entities": [["@type": "textEntity", "offset": 0, "length": 4, "type": ["@type": "textEntityTypeTextUrl", "url": "https://telegram.org"]]]] as [String: Any],
                        "photo": ["@type": "photo", "sizes": [["@type": "photoSize", "type": "x", "width": 320, "height": 240,
                                                               "photo": ["@type": "file", "id": 9, "local": ["@type": "localFile"]] as [String: Any]] as [String: Any]]] as [String: Any]] as [String: Any],
        ]))
    }

    private func field(_ record: Value, _ name: String) -> Value? {
        guard case let .record(fields) = record else { return nil }
        return fields[name]
    }

    private func viewer() -> MediaViewer {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("caption-\(UUID().uuidString)")
        let account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: FakeTDServer()))
        let viewer = MediaViewer(account: account, avatars: Avatars(account: account, palette: Palette.builtIn("day")!, scale: 1), strings: Strings(language: "en"))
        viewer.loadsFromServer = false
        viewer.size = CGSize(width: 1200, height: 800)
        return viewer
    }

    func testTheCaptionStandsWhereTheMacPutsIt() throws {
        let viewer = viewer()
        var frame: CGRect?, record = Value.null
        viewer.onCaption = { record = $0; frame = $1 }
        viewer.openAlone([message("Link and the rest")], message: 5)
        let box = try XCTUnwrap(frame)
        XCTAssertEqual(box.maxY, 700)
        XCTAssertEqual(box.midX, 600, accuracy: 1)
        XCTAssertEqual(Double(box.width), try XCTUnwrap(field(record, "tw")?.asDouble) + 10)
        XCTAssertEqual(field(record, "on"), .bool(true))

        viewer.pointerMoved(to: CGPoint(x: 40, y: 40))
        XCTAssertEqual(field(record, "on"), .bool(false))
        viewer.pointerMoved(to: CGPoint(x: 600, y: 600))
        XCTAssertEqual(field(record, "on"), .bool(true))

        var target: String?
        viewer.onTarget = { target = $0 }
        viewer.handle([.string("captionLink"), .int(0)])
        XCTAssertEqual(target, "url:https://telegram.org")
        XCTAssertFalse(viewer.isOpen)
        XCTAssertNil(frame)
    }

    func testALongCaptionScrollsInAHundredAndTwentyPoints() throws {
        let viewer = viewer()
        var frame: CGRect?
        viewer.onCaption = { frame = $1 }
        viewer.openAlone([message(Array(repeating: "Many words in a long caption.", count: 80).joined(separator: " "))], message: 5)
        XCTAssertEqual(try XCTUnwrap(frame).height, 130)
        XCTAssertLessThanOrEqual(try XCTUnwrap(frame).width, 570)
    }

    func testTheStripKeepsOffTheNameAndTheButtons() {
        let wide = MediaViewer.strip(count: 20, width: 1920)
        XCTAssertEqual([wide.x, wide.width], [760, 400], "the Mac's place")
        XCTAssertEqual(MediaViewer.strip(count: 3, width: 1920).width, 172)
        XCTAssertEqual(MediaViewer.strip(count: 1, width: 1920).width, 0)
        for width in stride(from: CGFloat(380), through: 2000, by: 20) {
            let strip = MediaViewer.strip(count: 9, width: width)
            guard strip.width > 0 else { XCTAssertLessThan(width, 1000); continue }
            XCTAssertGreaterThanOrEqual(strip.x, 360)
            XCTAssertLessThanOrEqual(strip.x + strip.width, width - 510)
        }
    }
}

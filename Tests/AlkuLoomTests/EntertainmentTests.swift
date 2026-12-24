@testable import AlkuLoom
import AlkuCore
import XCTest

final class EntertainmentTests: XCTestCase {
    func testSkinTones() {
        XCTAssertTrue(Entertainment.takesSkinTone("👍"))
        XCTAssertFalse(Entertainment.takesSkinTone("😀"))
        XCTAssertEqual(Entertainment.withSkinTone("👍", "🏽"), "👍🏽")
        XCTAssertEqual(Entertainment.stripped("👍🏽"), "👍")
        XCTAssertEqual(Entertainment.stripped("❤️"), "❤")
    }

    func testSectionsFollowTheMacOrderAndLeaveOutWhatTheFontLacks() {
        XCTAssertEqual(Entertainment.sections.count, 8)
        XCTAssertEqual(Entertainment.sections[0].first, "😀")
        XCTAssertFalse(Entertainment.drawable("\u{1FAEA}"))
        XCTAssertTrue(Entertainment.drawable("\u{1FAE9}"))
        XCTAssertFalse(Entertainment.sections.joined().contains { !Entertainment.drawable($0) })
    }

    func testFilesAreSentAsMediaOnlyWhenAsked() {
        XCTAssertEqual(Account.fileContent(path: "/a/b.JPG", asMedia: true)["@type"] as? String, "inputMessagePhoto")
        XCTAssertEqual(Account.fileContent(path: "/a/b.mp4", asMedia: true)["@type"] as? String, "inputMessageVideo")
        XCTAssertEqual(Account.fileContent(path: "/a/b.jpg", asMedia: false)["@type"] as? String, "inputMessageDocument")
        XCTAssertEqual(Account.fileContent(path: "/a/b.pdf", asMedia: true)["@type"] as? String, "inputMessageDocument")
    }
}

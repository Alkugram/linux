import XCTest
@testable import AlkuLoom

final class TrayPictureTests: XCTestCase {
    func testTheCountIsDrawnOnTheIcon() throws {
        for side in [22, 32, 48, 64] {
            let plain = try XCTUnwrap(TrayPicture.draw(side: side, unread: 0)), three = try XCTUnwrap(TrayPicture.draw(side: side, unread: 3))
            XCTAssertEqual(plain.argb.count, side * side * 4)
            // The right edge at the badge's middle is red: A, R, G, B.
            let at = ((side - Int(Double(side) * 0.28)) * side + side - 2) * 4
            XCTAssertGreaterThan(three.argb[at], 200)
            XCTAssertGreaterThan(three.argb[at + 1], 200)
            XCTAssertLessThan(three.argb[at + 2], 90)
            XCTAssertNotEqual(plain.argb, three.argb)
        }
        XCTAssertEqual(TrayPicture.text(99), "99")
        XCTAssertEqual(TrayPicture.text(1204), "99+")
        XCTAssertEqual(TrayPicture.argb([10, 20, 30, 60, 0, 0, 0, 0]), [60, 128, 85, 43, 0, 0, 0, 0])
    }
}

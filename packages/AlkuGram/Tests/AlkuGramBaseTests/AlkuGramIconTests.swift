import AlkuGramBase
import XCTest

final class AlkuGramIconTests: XCTestCase {
    func testTheIconIsARoundPictureOfTheRightSize() {
        let side = AlkuGramIcon.side, pixels = AlkuGramIcon.pixels
        XCTAssertEqual(pixels.count, side * side * 4)
        XCTAssertEqual(pixels[3], 0)
        XCTAssertEqual(pixels[(side / 2 * side + side / 2) * 4 + 3], 255)
    }
}

import AlkuDesktop
import XCTest

final class WindowRaiseTests: XCTestCase {
    func testOnlyACoveredWaylandWindowWithoutATokenIsShownAnew() {
        XCTAssertTrue(WindowRaise.hidesFirst(isWayland: true, isShown: true, isFront: false, token: nil))
        XCTAssertTrue(WindowRaise.hidesFirst(isWayland: true, isShown: true, isFront: false, token: ""))
        XCTAssertFalse(WindowRaise.hidesFirst(isWayland: true, isShown: true, isFront: false, token: "abc"), "the click's token does it")
        XCTAssertFalse(WindowRaise.hidesFirst(isWayland: true, isShown: true, isFront: true, token: nil), "no flicker in front")
        XCTAssertFalse(WindowRaise.hidesFirst(isWayland: true, isShown: false, isFront: false, token: nil))
        XCTAssertFalse(WindowRaise.hidesFirst(isWayland: false, isShown: true, isFront: false, token: nil), "X11 raises it")
    }
}

import AlkuCore
import Foundation
import XCTest

final class TimerAfterTests: XCTestCase {
    func testItWaits() {
        let start = Date(), fired = expectation(description: "fired")
        nonisolated(unsafe) var after = 0.0
        RunLoop.main.add(Timer.after(0.3) { _ in after = Date().timeIntervalSince(start); fired.fulfill() }, forMode: .common)
        wait(for: [fired], timeout: 5)
        XCTAssertGreaterThan(after, 0.25)
    }
}

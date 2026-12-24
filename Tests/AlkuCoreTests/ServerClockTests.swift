@testable import AlkuCore
import TDClient
import XCTest

final class ServerClockTests: XCTestCase {
    /// Whole seconds from the server narrow the difference to a part of one.
    func testDifferenceOfWholeSeconds() {
        let clock = ServerClock(client: TDClient(fake: FakeTDServer())), ahead = 1.37
        for step in 0..<13 {
            let sent = 1_700_000_000 + Double(step) * 0.08, received = sent + 0.002
            clock.take((sent + 0.001 + ahead).rounded(.down), sent: sent, received: received)
        }
        XCTAssertEqual(clock.difference, ahead, accuracy: 0.06)
    }

    func testAClockSetMeanwhileStartsAnew() {
        let clock = ServerClock(client: TDClient(fake: FakeTDServer()))
        clock.take(100, sent: 100, received: 100)
        clock.take(500, sent: 100, received: 100)
        XCTAssertEqual(clock.difference, 400.5, accuracy: 0.01)
    }
}

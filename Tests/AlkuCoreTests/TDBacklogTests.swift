import Foundation
@testable import TDClient
import XCTest

final class TDBacklogTests: XCTestCase {
    /// Whether `waitForRoom` returns within `time`.
    private func passes(_ backlog: TDBacklog, within time: TimeInterval) -> (Bool, DispatchSemaphore) {
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread { backlog.waitForRoom(); done.signal() }
        return (done.wait(timeout: .now() + time) == .success, done)
    }

    func testWaitsAtTheLimitAndGoesOnWhenAnObjectWasHandled() {
        let backlog = TDBacklog(limit: 2)
        var tickets = [backlog.ticket()]
        XCTAssertTrue(passes(backlog, within: 5).0)
        tickets.append(backlog.ticket())
        let (passed, done) = passes(backlog, within: 0.2)
        XCTAssertFalse(passed)
        tickets.removeLast()
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(tickets.count, 1)
    }

    /// A thread that waits for one answer, which comes after a full backlog, must get it.
    func testSomebodyInAHurryIsNotHeldUp() {
        let backlog = TDBacklog(limit: 1)
        let ticket = backlog.ticket()
        let (passed, done) = passes(backlog, within: 0.2)
        XCTAssertFalse(passed)
        backlog.hurry(true)
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        backlog.hurry(false)
        XCTAssertFalse(passes(backlog, within: 0.2).0)
        withExtendedLifetime(ticket) {}
    }

    /// The ticket goes with the work, run or thrown away.
    func testAClosureHoldsItsTicket() {
        let backlog = TDBacklog(limit: 1)
        var work: (() -> Void)? = { [ticket = backlog.ticket()] in withExtendedLifetime(ticket) {} }
        work?()
        XCTAssertFalse(passes(backlog, within: 0.2).0)
        work = nil
        XCTAssertTrue(passes(backlog, within: 5).0)
    }
}

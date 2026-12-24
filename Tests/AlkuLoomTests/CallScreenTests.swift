import AlkuCalls
@testable import AlkuLoom
import LoomCore
import TDClient
import XCTest

final class CallScreenTests: XCTestCase {
    func testDocumentsCompile() throws {
        _ = try Screens.compile("call.peer", libraries: Screens.declarations(CallScreenLibrary.names))
        _ = try Screens.compile("calls.rating", libraries: Screens.declarations(["callRating", "ui"]))
        _ = try Screens.compile("calls.feedback", libraries: Screens.declarations(["calls", "ui"]))
        _ = try Screens.compile("alkugram.calls.modal", libraries: Screens.declarations(["ui"]))
    }

    func testBackdropFollowsTheCall() {
        var call = CallState(id: 1, userId: 2, outgoing: true, isVideo: false, phase: .requesting(ringing: true))
        XCTAssertEqual(CallScreenLibrary.colors(call)[0], "#568fd6")
        call.phase = .active(since: Date(timeIntervalSinceNow: -10))
        XCTAssertEqual(CallScreenLibrary.colors(call)[0], "#acbd65")
        call.signalBars = 1
        XCTAssertEqual(CallScreenLibrary.colors(call)[0], "#c0508d")
        call.phase = .ended(.hungUp)
        XCTAssertEqual(CallScreenLibrary.colors(call)[0], "#568fd6")
    }

    func testFeedback() {
        let both = CallScreenLibrary.feedback("Too quiet\n#echo #dropped")
        XCTAssertEqual(both.comment, "Too quiet")
        XCTAssertEqual(both.problems, ["callProblemEcho", "callProblemDropped"])
        XCTAssertEqual(CallScreenLibrary.feedback("#noise").problems, ["callProblemNoise"])
        XCTAssertEqual(CallScreenLibrary.feedback("all #fine").comment, "all #fine")
        XCTAssertTrue(CallScreenLibrary.feedback("").problems.isEmpty)
    }

    func testTonesExist() {
        for tone in [CallTone.ringback, .busy, .connecting, .failed, .ended, .ringing] { XCTAssertNotNil(CallTones.url(tone), "\(tone)") }
    }
}

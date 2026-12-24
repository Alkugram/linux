@testable import AlkuCalls
import Foundation
import TDClient
import XCTest

/// Two controllers with the real engine call each other in one process: a scripted TDLib passes their requests on.
/// Skipped without libalkucalls.so.
final class EngineCallTests: XCTestCase {
    private final class Side {
        let id: Int64
        let server: ScriptedCallServer
        let engine: TgcallsEngine
        var controller: CallController!
        weak var peer: Side?

        init(id: Int64, tone: Double) throws {
            self.id = id
            server = ScriptedCallServer(callId: id)
            engine = try TgcallsEngine()
            engine.testTone = tone
            controller = CallController(engine: engine, send: { [unowned self] request, completion in
                self.server.send(request, completion)
                // What Telegram's server does with it.
                if request.type == "sendCallSignalingData", let peer = self.peer, let data = Data(base64Encoded: request.string("data") ?? "") {
                    DispatchQueue.main.async { peer.server.signaling(data) }
                }
                if request.type == "discardCall", let peer = self.peer { DispatchQueue.main.async { peer.server.discarded("callDiscardReasonHungUp") } }
            })
            server.onUpdate = { [unowned self] in self.controller.handle($0) }
            controller.cameraDevice = "test"
        }
        var media: TgcallsMedia? { controller.media as? TgcallsMedia }
    }

    private func run(_ limit: Double, until done: () -> Bool) {
        let end = Date().addingTimeInterval(limit)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    func testCallBetweenTwoControllers() throws {
        let caller: Side, callee: Side
        do { caller = try Side(id: 1, tone: 440); callee = try Side(id: 2, tone: 1000) } catch { throw XCTSkip("no call library: \(error)") }
        caller.peer = callee
        callee.peer = caller
        XCTAssertTrue(caller.engine.versions.contains("13.0.0"))

        caller.controller.start(userId: 2)
        callee.server.incoming(from: 1)
        caller.server.pending(received: true)
        callee.controller.accept()
        for side in [caller, callee] {
            side.server.versions = ["13.0.0"]
            side.server.exchangingKeys()
            side.server.ready()
        }
        run(20) { caller.controller.state?.since != nil && callee.controller.state?.since != nil }
        XCTAssertNotNil(caller.controller.state?.since, "connected")
        XCTAssertNotNil(callee.controller.state?.since, "connected")

        run(10) { (caller.media?.heard(1000) ?? 0) > 0.05 && (callee.media?.heard(440) ?? 0) > 0.05 }
        XCTAssertGreaterThan(caller.media?.heard(1000) ?? 0, 0.05)
        XCTAssertGreaterThan(callee.media?.heard(440) ?? 0, 0.05)
        XCTAssertLessThan(callee.media?.heard(1000) ?? 1, 0.02, "no one hears themselves")

        // Video turned on in the call.
        var frames = 0
        var size = (0, 0)
        callee.controller.media?.frames.observe { frames += 1; size = ($0.width, $0.height) }
        caller.controller.toggleCamera()
        run(20) { frames > 10 && callee.controller.state?.remoteVideo == .active }
        XCTAssertGreaterThan(frames, 10)
        XCTAssertGreaterThan(size.0, 0)
        XCTAssertEqual(callee.controller.state?.remoteVideo, .active)
        caller.controller.toggleCamera()
        run(10) { callee.controller.state?.remoteVideo == .inactive }
        XCTAssertEqual(callee.controller.state?.remoteVideo, .inactive)

        caller.controller.toggleMute()
        run(10) { callee.controller.state?.remoteAudio == false && (callee.media?.heard(440) ?? 1) < 0.01 }
        XCTAssertEqual(callee.controller.state?.remoteAudio, false)
        XCTAssertLessThan(callee.media?.heard(440) ?? 1, 0.01)

        callee.controller.closeDelay = 0.1
        caller.controller.closeDelay = 0.1
        caller.controller.hangUp()
        XCTAssertNil(caller.controller.state)
        run(5) { callee.controller.state == nil }
        XCTAssertNil(callee.controller.state, "the other side's end closes the call")
    }
}

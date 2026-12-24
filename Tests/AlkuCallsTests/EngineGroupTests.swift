@testable import AlkuCalls
import Foundation
import XCTest

/// The controller with the real engine, as far as it goes without a media server. Hearing and seeing others is checked by
/// scripts/linux/calls/src/group_test.c, which has a small server of its own. Skipped without a library that has group calls.
final class EngineGroupTests: XCTestCase {
    func testJoinParametersAndTheClosedMicrophone() throws {
        let engine: TgcallsGroupEngine
        do { engine = try TgcallsGroupEngine() } catch { throw XCTSkip("\(error)") }
        engine.testTone = 440
        for custom in [false, true] {
            let server = ScriptedGroupServer()
            let controller = GroupCallController(engine: engine, ownId: 1, send: { server.send($0, $1) })
            server.onUpdate = { controller.handle($0) }
            controller.customEngine = custom
            controller.join(chatId: -100, groupCallId: 5)
            let end = Date().addingTimeInterval(10)
            while !server.requests.contains(where: { $0.type == "joinVideoChat" }), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            let request = try XCTUnwrap(server.requests.first { $0.type == "joinVideoChat" }), parameters = try XCTUnwrap(request.object("join_parameters"))
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data((parameters.string("payload") ?? "").utf8)) as? [String: Any])
            XCTAssertNotNil(payload["ufrag"])
            XCTAssertEqual((payload["fingerprints"] as? [Any])?.count, 1)
            XCTAssertEqual((payload["ssrc-groups"] as? [Any])?.count, 4, "three layers of video")
            XCTAssertEqual((payload["ssrc"] as? NSNumber)?.int64Value, parameters.int("audio_source_id"))
            XCTAssertTrue(parameters.bool("is_muted"))
            let media = try XCTUnwrap(controller.media as? TgcallsGroupMedia)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            XCTAssertFalse(media.microphone)
            controller.leave()
            XCTAssertNil(controller.media)
        }
    }
}

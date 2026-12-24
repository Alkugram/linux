@testable import AlkuCalls
import Foundation
import TDClient
import XCTest

final class CallControllerTests: XCTestCase {
    var server = ScriptedCallServer()
    var engine = FakeCallEngine()
    var controller: CallController!
    var tones: [CallTone?] = []
    var ratings: [Int64] = []
    var problems: [CallController.Problem] = []

    override func setUp() {
        server = ScriptedCallServer(callId: 7)
        engine = FakeCallEngine()
        tones = []; ratings = []; problems = []
        connect(CallController(engine: engine, send: { [unowned self] in server.send($0, $1) }))
    }

    func connect(_ controller: CallController) {
        self.controller = controller
        controller.closeDelay = 0.05
        controller.onTone = { [unowned self] in tones.append($0) }
        controller.onRating = { [unowned self] id, _ in ratings.append(id) }
        controller.onProblem = { [unowned self] in problems.append($0) }
        server.onUpdate = { [unowned controller] in controller.handle($0) }
    }

    func requests(_ type: String) -> [TDObject] { server.requests.filter { $0.type == type } }
    func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    func testOutgoingCall() throws {
        controller.start(userId: 100)
        XCTAssertEqual(controller.state?.phase, .requesting(ringing: false))
        let create = try XCTUnwrap(requests("createCall").first)
        XCTAssertEqual(create.int("user_id"), 100)
        let offered = try XCTUnwrap(create.object("protocol"))
        XCTAssertEqual(offered.fields["library_versions"] as? [String], engine.versions)
        XCTAssertEqual(offered.int("max_layer"), 92)
        XCTAssertEqual(controller.state?.id, 7)

        server.pending(received: true)
        XCTAssertEqual(controller.state?.phase, .requesting(ringing: true))
        server.exchangingKeys()
        XCTAssertEqual(controller.state?.phase, .connecting)
        server.signaling(Data([1, 2])) // before the engine has started
        server.ready()
        let media = try XCTUnwrap(engine.media)
        XCTAssertEqual(media.config.version, "13.0.0")
        XCTAssertEqual(media.config.key.count, 256)
        XCTAssertTrue(media.config.outgoing)
        XCTAssertEqual(media.received, [Data([1, 2])])
        XCTAssertEqual(controller.state?.emojis.count, 4)

        media.emit(.signaling(Data([9])))
        XCTAssertEqual(requests("sendCallSignalingData").first?.string("data"), Data([9]).base64EncodedString())
        server.signaling(Data([3]))
        XCTAssertEqual(media.received.last, Data([3]))

        media.emit(.reconnecting)
        XCTAssertEqual(controller.state?.phase, .connecting, "no timer before the first connection")
        media.emit(.connected)
        let since = try XCTUnwrap(controller.state?.since)
        media.emit(.reconnecting)
        media.emit(.connected)
        XCTAssertEqual(controller.state?.since, since, "the timer goes on after a reconnection")
        controller.toggleMute()
        XCTAssertTrue(media.muted)
        media.emit(.remoteMedia(audio: false, video: .active))
        XCTAssertEqual(controller.state?.remoteAudio, false)
        XCTAssertEqual(controller.state?.remoteVideo, .active)

        server.discarded("callDiscardReasonHungUp", rating: true)
        XCTAssertEqual(controller.state?.end, .hungUp)
        XCTAssertTrue(media.stopped)
        XCTAssertEqual(ratings, [7])
        XCTAssertEqual(tones, [.ringback, .connecting, nil, .connecting, nil, .ended])
        wait(0.15)
        XCTAssertNil(controller.state)
        XCTAssertTrue(requests("discardCall").isEmpty)
    }

    func testIncomingCallAccepted() throws {
        server.incoming(from: 200, video: true)
        XCTAssertEqual(controller.state?.phase, .ringing)
        XCTAssertEqual(tones, [.ringing])
        XCTAssertTrue(server.requests.isEmpty, "nothing is answered by itself")
        controller.accept()
        XCTAssertEqual(requests("acceptCall").first?.int("call_id"), 7)
        XCTAssertEqual(controller.state?.videoOn, true)
        server.exchangingKeys()
        server.ready()
        let media = try XCTUnwrap(engine.media)
        XCTAssertFalse(media.config.outgoing)
        XCTAssertNotNil(media.camera)
        media.emit(.connected)
        controller.toggleCamera()
        XCTAssertNil(media.camera)
        controller.hangUp()
        XCTAssertNil(controller.state)
        XCTAssertEqual(requests("discardCall").first?.bool("is_disconnected"), false)
        // The rating is asked for when TDLib reports the end, after the window has closed.
        server.discarded("callDiscardReasonHungUp", rating: true)
        XCTAssertEqual(ratings, [7])
        controller.rate(callId: 7, stars: 3, comment: "x", problems: ["callProblemEcho"])
        XCTAssertEqual(requests("sendCallRating").first?.int("rating"), 3)
    }

    func testDeclineAndMissed() {
        server.incoming(from: 200)
        controller.hangUp()
        XCTAssertNil(controller.state)
        XCTAssertEqual(requests("discardCall").count, 1)
        XCTAssertEqual(tones, [.ringing, nil])
        server.incoming(from: 200)
        server.discarded("callDiscardReasonMissed")
        XCTAssertEqual(controller.state?.end, .missed)
        XCTAssertEqual(requests("discardCall").count, 1)
    }

    func testBusyKeepsTheWindowForRedial() {
        controller.start(userId: 100)
        server.discarded("callDiscardReasonDeclined")
        wait(0.15)
        XCTAssertEqual(controller.state?.end, .busy)
        controller.redial()
        XCTAssertEqual(controller.state?.phase, .requesting(ringing: false))
        XCTAssertEqual(requests("createCall").count, 2)
    }

    func testEngineFailureEndsTheCall() throws {
        controller.start(userId: 100)
        server.ready()
        try XCTUnwrap(engine.media).emit(.failed)
        XCTAssertEqual(controller.state?.end, .disconnected)
        XCTAssertEqual(requests("discardCall").first?.bool("is_disconnected"), true)
    }

    func testRefusedCall() {
        server.refusal = "USER_PRIVACY_RESTRICTED"
        controller.start(userId: 100)
        XCTAssertEqual(controller.state?.end, .failed("USER_PRIVACY_RESTRICTED"))
        XCTAssertEqual(problems, [.refused(userId: 100, "USER_PRIVACY_RESTRICTED")])
    }

    func testNoCommonVersion() {
        server.versions = ["2.4.4"]
        controller.start(userId: 100)
        server.ready()
        XCTAssertEqual(controller.state?.end, .failed("NO_COMMON_VERSION"))
        XCTAssertEqual(requests("discardCall").count, 1)
    }

    func testHungUpBeforeTheServerAnswers() {
        var answer: ((TDObject) -> Void)?
        var sent: [TDObject] = []
        connect(CallController(engine: engine, send: { request, completion in
            sent.append(request)
            if request.type == "createCall" { answer = completion }
        }))
        controller.start(userId: 100)
        controller.hangUp()
        XCTAssertNil(controller.state)
        XCTAssertFalse(sent.contains { $0.type == "discardCall" })
        answer?(TDObject("callId", ["id": 5]))
        XCTAssertEqual(sent.last?.type, "discardCall")
        XCTAssertEqual(sent.last?.int("call_id"), 5)
    }

    func testSecondCalls() {
        controller.start(userId: 100)
        server.pending(received: true)
        controller.handle(TDObject("updateCall", ["call": ["id": 8, "user_id": 300, "is_outgoing": false, "is_video": false,
                                                           "state": ["@type": "callStatePending"]] as [String: Any]]))
        XCTAssertEqual(controller.state?.userId, 100, "a second caller hears busy")
        XCTAssertEqual(requests("discardCall").first?.int("call_id"), 8)
        var asked = 0
        var proceed: (() -> Void)?
        controller.onReplace = { asked += 1; XCTAssertEqual($0, 100); XCTAssertEqual($1, 400); proceed = $2 }
        controller.start(userId: 100)
        XCTAssertEqual(asked, 0)
        controller.start(userId: 400)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(controller.state?.userId, 100)
        proceed?()
        XCTAssertEqual(controller.state?.userId, 400)
        XCTAssertEqual(requests("discardCall").last?.int("call_id"), 7)
    }

    func testWithoutAnEngine() {
        connect(CallController(engine: nil, engineProblem: "no library", send: { [unowned self] in server.send($0, $1) }))
        controller.start(userId: 100)
        XCTAssertEqual(problems, [.noEngine("no library")])
        server.incoming(from: 200)
        XCTAssertNil(controller.state)
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testServers() {
        let tag = Data([0xab, 0x01]).base64EncodedString()
        let list = [
            TDObject("callServer", ["id": "20", "ip_address": "10.0.0.2", "ipv6_address": "::2", "port": 599,
                                    "type": ["@type": "callServerTypeTelegramReflector", "peer_tag": tag, "is_tcp": true] as [String: Any]]),
            TDObject("callServer", ["id": "10", "ip_address": "10.0.0.1", "ipv6_address": "", "port": 598,
                                    "type": ["@type": "callServerTypeTelegramReflector", "peer_tag": tag, "is_tcp": false] as [String: Any]]),
            TDObject("callServer", ["id": "30", "ip_address": "10.0.0.3", "ipv6_address": "", "port": 1400,
                                    "type": ["@type": "callServerTypeWebrtc", "username": "u", "password": "p", "supports_turn": true, "supports_stun": true] as [String: Any]]),
        ]
        XCTAssertEqual(CallController.servers(list), [
            CallServer(id: 2, host: "10.0.0.2", port: 599, login: "reflector", password: "ab01", turn: true, tcp: true),
            CallServer(id: 2, host: "::2", port: 599, login: "reflector", password: "ab01", turn: true, tcp: true),
            CallServer(id: 1, host: "10.0.0.1", port: 598, login: "reflector", password: "ab01", turn: true, tcp: false),
            CallServer(id: 0, host: "10.0.0.3", port: 1400),
            CallServer(id: 0, host: "10.0.0.3", port: 1400, login: "u", password: "p", turn: true),
        ])
    }
}

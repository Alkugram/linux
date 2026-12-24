@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// Holding, locking, cancelling and sending by the pointer, and who may be sent a recording.
final class RecordingPointerTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")
    private let capture = ScriptedCapture()
    private let server = FakeTDServer()
    private var controller: RecordingController!
    private var ui: RecordingUI!
    private var pointer: RecordingPointer!
    private var calls: [String] = []
    private var button = CGPoint.zero

    override func setUp() {
        folder = recordingTestFolder()
        let account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        server.on("sendMessage", TDObject("message", ["id": 77, "chat_id": 10]))
        controller = RecordingController(account: account, devices: capture, files: RecordingFiles(folder: folder))
        ui = RecordingUI(controller: controller, strings: Strings(language: "en"), palette: { Palette.builtIn("day")! }, scale: 2)
        ui.window = CGSize(width: 1000, height: 800)
        ui.chat = CGRect(x: 400, y: 0, width: 600, height: 800)
        button = ui.centre
        pointer = RecordingPointer(ui: ui)
        pointer.onStart = { [unowned self] in calls.append("start"); ui.began(); controller.start(ui.mode, in: 10, locked: false) }
        pointer.onSend = { [unowned self] in calls.append("send"); controller.send(options: SendOptions()) }
        pointer.onDiscard = { [unowned self] in calls.append("ask") }
        pointer.onToggle = { [unowned self] in calls.append("toggle") }
        capture.speed = 6
    }

    override func tearDown() {
        controller.cancel()
        try? FileManager.default.removeItem(at: folder)
    }

    private func until(_ what: String, _ done: () -> Bool, line: UInt = #line) {
        let end = Date().addingTimeInterval(8)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(done(), what, line: line)
    }

    private func hold() {
        XCTAssertTrue(pointer.down(at: button, onButton: true))
        XCTAssertEqual(capture.opens, 0, "nothing opens before the button was held")
        until("recording") { self.controller.duration > 1 }
    }

    func testAShortClickSwitchesTheKindAndOpensNothing() {
        XCTAssertTrue(pointer.down(at: button, onButton: true))
        XCTAssertTrue(pointer.up(at: button))
        RunLoop.main.run(until: Date().addingTimeInterval(RecordingPointer.hold + 0.1))
        XCTAssertEqual(calls, ["toggle"])
        XCTAssertEqual(capture.opens, 0)
        XCTAssertFalse(pointer.down(at: CGPoint(x: 500, y: 300), onButton: false), "other clicks are the window's")
    }

    func testLettingGoOverTheCircleSends() {
        hold()
        XCTAssertTrue(pointer.up(at: button))
        XCTAssertEqual(calls, ["start", "send"])
        XCTAssertEqual(capture.openMicrophones, 0)
        until("sent") { self.server.requests("sendMessage").count == 1 }
    }

    func testLettingGoElsewhereThrowsAway() throws {
        hold()
        let away = CGPoint(x: button.x - 200, y: button.y)
        XCTAssertTrue(pointer.dragged(to: away))
        XCTAssertFalse(ui.pointerInside)
        XCTAssertTrue(pointer.up(at: away))
        XCTAssertEqual(calls, ["start"])
        XCTAssertFalse(controller.isActive)
        XCTAssertEqual(capture.openMicrophones, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix("wav") || $0.hasSuffix("ogg") }, [])
        XCTAssertEqual(server.requests("sendMessage").count, 0)
    }

    func testGoingUpLocksAndThenClicksDecide() {
        hold()
        _ = pointer.dragged(to: CGPoint(x: button.x, y: button.y - 60))
        XCTAssertEqual(ui.lockness, 60 / RecordingUI.lockDistance, accuracy: 0.001)
        XCTAssertTrue(ui.pointerInside)
        _ = pointer.dragged(to: CGPoint(x: button.x, y: button.y - 111))
        XCTAssertTrue(controller.locked)
        XCTAssertTrue(pointer.up(at: CGPoint(x: button.x, y: button.y - 111)))
        XCTAssertEqual(controller.phase, .recording, "letting go no longer ends it")
        // The pause button takes its own clicks; elsewhere asks.
        XCTAssertFalse(pointer.down(at: ui.place("pause")!, onButton: false))
        XCTAssertTrue(pointer.down(at: CGPoint(x: 700, y: 300), onButton: false))
        XCTAssertTrue(pointer.up(at: CGPoint(x: 700, y: 300)))
        XCTAssertEqual(calls, ["start", "ask"])
        XCTAssertEqual(controller.phase, .recording)
        XCTAssertTrue(pointer.down(at: button, onButton: false))
        XCTAssertEqual(calls, ["start", "ask", "send"])
        XCTAssertEqual(capture.openMicrophones, 0)
    }

    func testPausedTheCircleIsSmallAndTheHandlesAreTheBars() {
        hold()
        controller.lock()
        until("long enough to trim") { self.controller.duration > 2.5 }
        controller.pause()
        XCTAssertFalse(ui.sends(at: CGPoint(x: button.x - 30, y: button.y)))
        XCTAssertTrue(ui.sends(at: CGPoint(x: button.x - 15, y: button.y)))
        let end = ui.place("trimEnd")!
        XCTAssertFalse(pointer.down(at: end, onButton: false), "the bar's document takes the handle")
        XCTAssertFalse(ui.onRound(end))
        let length = controller.duration
        ui.dragTrim(isEnd: true, dx: -100, ended: false, width: 400)
        ui.dragTrim(isEnd: true, dx: -150, ended: true, width: 400)
        XCTAssertEqual(controller.trim.upperBound, length * (1 - 150.0 / 368), accuracy: 0.02)
    }

    func testRulesOfAChat() {
        let strings = Strings(language: "en")
        func refusal(_ kind: RecordingController.Kind, _ fields: [String: Any], status: TDObject? = nil, privacy: Bool = false, slowMode: Double = 0) -> String? {
            let store = Store()
            store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": 5, "title": "Anna"].merging(fields) { $1 }]))
            return RecordingRules.refusal(kind, chat: store.chats[5]!, status: status, privacy: privacy, slowMode: slowMode, strings: strings)
        }
        let person: [String: Any] = ["type": ["@type": "chatTypePrivate", "user_id": 5]]
        XCTAssertNil(refusal(.voice, person))
        XCTAssertEqual(refusal(.voice, person, privacy: true), "Anna doesn't accept voice and video messages")
        let group: [String: Any] = ["type": ["@type": "chatTypeSupergroup", "supergroup_id": 5, "is_channel": false],
                                    "permissions": ["@type": "chatPermissions", "can_send_voice_notes": false, "can_send_video_notes": true]]
        XCTAssertEqual(refusal(.voice, group), "Sending voice messages isn't allowed in this group.")
        XCTAssertNil(refusal(.round, group))
        XCTAssertEqual(refusal(.round, group, slowMode: 64.2), "Slow Mode is active. Try again in 1:05.")
        XCTAssertNil(refusal(.round, group, status: TDObject("chatMemberStatusAdministrator"), slowMode: 64.2))
        XCTAssertNil(refusal(.voice, group, status: TDObject("chatMemberStatusAdministrator")))
        XCTAssertNotNil(refusal(.round, group, status: TDObject("chatMemberStatusRestricted", ["permissions": ["@type": "chatPermissions", "can_send_video_notes": false]])))
    }

    func testTheTimer() {
        XCTAssertEqual(RecordingUI.timer(0), "0:00,00")
        XCTAssertEqual(RecordingUI.timer(65.257), "1:05,25")
        XCTAssertEqual(RecordingUI.timer(3725.5), "1:02:05,50")
    }
}

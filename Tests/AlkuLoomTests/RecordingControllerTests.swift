@testable import AlkuLoom
import AlkuCore
import Foundation
import TDClient
import XCTest

final class RecordingControllerTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")
    private let capture = ScriptedCapture()
    private let server = FakeTDServer()
    private var controller: RecordingController!
    private var activity: [String] = []
    private var failures: [RecordingController.Failure] = []

    override func setUp() {
        folder = recordingTestFolder()
        let account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        server.on("sendMessage", TDObject("message", ["id": 77, "chat_id": 10]))
        controller = RecordingController(account: account, devices: capture, files: RecordingFiles(folder: folder))
        controller.onActivity = { [unowned self] on, kind, chat in self.activity.append("\(on) \(kind) \(chat)") }
        controller.onFailure = { [unowned self] in self.failures.append($0) }
        capture.speed = 4
    }

    override func tearDown() {
        controller.cancel()
        try? FileManager.default.removeItem(at: folder)
    }

    private var left: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    private func until(_ what: String, _ seconds: Double = 8, _ done: () -> Bool, file: StaticString = #filePath, line: UInt = #line) {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(done(), what, file: file, line: line)
    }

    private func record(_ seconds: Double, _ kind: RecordingController.Kind = .voice, locked: Bool = true) {
        XCTAssertTrue(controller.start(kind, in: 10, locked: locked))
        until("recording") { self.controller.duration >= seconds }
    }

    private func assertReleased(file: StaticString = #filePath, line: UInt = #line) {
        // No waiting: the devices are closed when the call returns.
        XCTAssertEqual(capture.openMicrophones, 0, "microphone", file: file, line: line)
        XCTAssertEqual(capture.openCameras, 0, "camera", file: file, line: line)
        XCTAssertFalse(controller.isCapturing, file: file, line: line)
    }

    func testNothingOpensBeforeThePress() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(capture.opens, 0)
        XCTAssertEqual(controller.phase, .idle)
        controller.cancel(); controller.pause(); controller.resume(); controller.lock(); controller.togglePreview()
        XCTAssertFalse(controller.send(options: SendOptions()))
        XCTAssertEqual(capture.opens, 0)
        XCTAssertEqual(left, [])
    }

    func testAVoiceMessageIsSentWithTheOptionsAndItsFilesGo() throws {
        record(2)
        XCTAssertEqual(capture.openCameras, 0)
        controller.once = true
        XCTAssertEqual(activity, ["true voice 10"])
        let options = SendOptions(reply: .message(5), topic: .forum(3), schedule: .at(Date(timeIntervalSince1970: 2_000_000_000)), silent: true)
        XCTAssertTrue(controller.send(options: options))
        assertReleased()
        XCTAssertEqual(activity.last, "false voice 10")
        until("sent") { !self.server.requests("sendMessage").isEmpty }
        let request = try XCTUnwrap(server.requests("sendMessage").first)
        XCTAssertEqual(try XCTUnwrap(TDSchema.shared).problems(request), [])
        XCTAssertEqual(request.int("chat_id"), 10)
        XCTAssertEqual(request.object("reply_to")?.int("message_id"), 5)
        XCTAssertEqual(request.object("topic_id")?.int("forum_topic_id"), 3)
        XCTAssertEqual(request.object("options")?.bool("disable_notification"), true)
        XCTAssertEqual(request.object("options")?.object("scheduling_state")?.int("send_date"), 2_000_000_000)
        let content = try XCTUnwrap(request.object("input_message_content"))
        XCTAssertEqual(content.object("self_destruct_type")?.type, "messageSelfDestructTypeImmediately")
        let note = try XCTUnwrap(content.object("voice_note"))
        XCTAssertGreaterThanOrEqual(note.int("duration") ?? 0, 2)
        XCTAssertEqual(Data(base64Encoded: note.string("waveform") ?? "")?.count, 63)
        let path = try XCTUnwrap(note.object("voice_note")?.string("path"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertEqual(left, [(path as NSString).lastPathComponent], "only the encoded file waits")
        until("known") { RunLoop.main.run(until: Date().addingTimeInterval(0.05)); return true }
        controller.files.handle(TDObject("updateMessageSendSucceeded", ["old_message_id": 77, "message": ["@type": "message", "id": 78] as [String: Any]]))
        XCTAssertEqual(left, [])
    }

    func testCancelReleasesAndDeletes() {
        for locked in [false, true] {
            record(0.6, locked: locked)
            XCTAssertEqual(left.count, 1)
            controller.cancel()
            assertReleased()
            XCTAssertEqual(left, [])
        }
        // While the microphone is still opening.
        controller.start(.voice, in: 10, locked: false)
        XCTAssertEqual(controller.phase, .opening)
        controller.cancel()
        assertReleased()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertEqual(left, [])
        XCTAssertTrue(server.requests("sendMessage").isEmpty)
        XCTAssertEqual(activity.filter { $0.hasPrefix("true") }.count, activity.filter { $0.hasPrefix("false") }.count)
    }

    func testTooShortIsDropped() {
        record(0.05)
        if controller.duration < 0.5 {
            XCTAssertFalse(controller.send(options: SendOptions()))
            XCTAssertEqual(left, [])
        }
        assertReleased()
        XCTAssertTrue(server.requests("sendMessage").isEmpty)
    }

    func testPauseTrimAndResume() throws {
        record(3, locked: false)
        controller.pause()
        assertReleased()
        XCTAssertEqual(activity.last, "false voice 10")
        XCTAssertTrue(controller.locked)
        XCTAssertTrue(controller.canTrim)
        let whole = controller.duration
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(controller.duration, whole, "nothing is recorded in a pause")
        XCTAssertEqual(controller.trim, 0..<whole)
        controller.setTrim(1..<2, applied: true)
        XCTAssertTrue(controller.isTrimmed)
        XCTAssertEqual(controller.position, 1)
        controller.seek(to: 9)
        XCTAssertEqual(controller.position, 2)
        controller.togglePreview()
        XCTAssertTrue(controller.isPreviewing)
        XCTAssertTrue(controller.resume())
        XCTAssertFalse(controller.isPreviewing)
        XCTAssertEqual(controller.duration, 1, accuracy: 0.001)
        until("goes on") { self.controller.duration > 2.1 }
        XCTAssertEqual(activity.last, "true voice 10")
        controller.pause()
        controller.setTrim(0.25..<1.25, applied: true)
        XCTAssertTrue(controller.send(options: SendOptions()))
        until("sent") { !self.server.requests("sendMessage").isEmpty }
        let path = server.requests("sendMessage")[0].object("input_message_content")?.object("voice_note")?.object("voice_note")?.string("path")
        XCTAssertEqual(try XCTUnwrap(SoundPlayer(path: path ?? "")).duration, 1, accuracy: 0.05)
    }

    func testARoundMessage() throws {
        capture.speed = 1
        record(1.2, .round)
        XCTAssertEqual(capture.openCameras, 1)
        XCTAssertNotNil(controller.picture(after: -1))
        controller.pause()
        assertReleased()
        XCTAssertTrue(controller.resume())
        until("goes on") { self.controller.duration >= 1.6 }
        XCTAssertTrue(controller.send(options: SendOptions(silent: true)))
        assertReleased()
        until("sent", 20) { !self.server.requests("sendMessage").isEmpty }
        let request = server.requests("sendMessage")[0]
        XCTAssertEqual(try XCTUnwrap(TDSchema.shared).problems(request), [])
        let note = try XCTUnwrap(request.object("input_message_content")?.object("video_note"))
        XCTAssertEqual(note.int("length"), 384)
        XCTAssertEqual(left.count, 2, "the video and its thumbnail")
        controller.files.handle(TDObject("updateMessageSendSucceeded", ["old_message_id": 77, "message": ["@type": "message", "id": 78] as [String: Any]]))
        until("deleted") { RunLoop.main.run(until: Date().addingTimeInterval(0.02)); return true }
    }

    func testDevicesThatFail() {
        capture.microphoneProblem = "refused"
        controller.start(.voice, in: 10, locked: false)
        until("told") { !self.failures.isEmpty }
        XCTAssertEqual(failures, [.microphone("refused")])
        assertReleased()
        XCTAssertEqual(left, [])
        capture.microphoneProblem = nil
        capture.hasCamera = false
        XCTAssertFalse(controller.start(.round, in: 10, locked: false))
        XCTAssertEqual(failures.last, .noCamera)
        capture.hasCamera = true
        capture.cameraProblem = "busy"
        controller.start(.round, in: 10, locked: false)
        until("told") { self.failures.count == 3 }
        XCTAssertEqual(failures.last, .camera("busy"))
        assertReleased()
        XCTAssertEqual(activity, [])
        XCTAssertEqual(left, [])
    }

    func testARefusedSendLeavesNoFile() {
        server.fail("sendMessage", "CHAT_SEND_VOICES_FORBIDDEN")
        record(1)
        XCTAssertTrue(controller.send(options: SendOptions()))
        until("asked") { !self.server.requests("sendMessage").isEmpty }
        until("deleted") { self.left.isEmpty }
    }

    func testTrimGeometry() {
        // A 332-point bar: 300 points of track for ten seconds.
        XCTAssertEqual(RecordingTrim.value(at: 166, trim: 0..<10, duration: 10, width: 332), 5)
        XCTAssertEqual(RecordingTrim.dragged(0..<10, dx: 60, isEnd: false, duration: 10, width: 332), 2..<10)
        // Never shorter than 56 points or a second.
        let short = RecordingTrim.dragged(0..<10, dx: -400, isEnd: true, duration: 10, width: 332)
        XCTAssertEqual(short.upperBound, 56.0 / 30, accuracy: 0.001)
        let frames = RecordingTrim.frames(width: 332, height: 34, trim: 2..<8, position: 5, duration: 10, scale: 2)
        XCTAssertEqual(frames, .init(left: 60, right: 256, played: 166, gap: 180, gripY: 11, kept: 60..<240))
        XCTAssertTrue(RecordingTrim.pill(gap: 60, left: 0, height: 34, text: 34, video: false, scale: 2).collapsed)
    }
}

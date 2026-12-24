@testable import AlkuLoom
import AlkuCore
import Foundation
import Glibc
import TDClient
import XCTest

/// The real microphone path against a PulseAudio server with virtual devices (scripts/linux/recording/pulse_test.sh);
/// skipped without one. The server itself says how many streams record.
final class RecordingPulseTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")
    private let server = FakeTDServer()
    private var controller: RecordingController!
    private var failures: [RecordingController.Failure] = []
    private var port: UInt16 = 0

    override func setUpWithError() throws {
        guard let text = ProcessInfo.processInfo.environment["ALKUGRAM_PULSE_TEST"], let port = UInt16(text) else { throw XCTSkip("no PulseAudio test server") }
        self.port = port
        folder = recordingTestFolder()
        let account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        server.on("sendMessage", TDObject("message", ["id": 77, "chat_id": 10]))
        controller = RecordingController(account: account, devices: SystemCaptureDevices(), files: RecordingFiles(folder: folder))
        controller.onFailure = { [unowned self] in failures.append($0) }
    }

    override func tearDown() {
        controller?.cancel()
        try? FileManager.default.removeItem(at: folder)
    }

    /// Asks PulseAudio's command line over TCP.
    private func pulse(_ command: String) -> String {
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard ok == 0 else { return "" }
        // It answers and closes once it has read to the end; at most a second.
        var wait = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        _ = (command + "\n").withCString { write(fd, $0, strlen($0)) }
        shutdown(fd, Int32(SHUT_WR))
        var out = [UInt8](), part = [UInt8](repeating: 0, count: 4096)
        while true { let n = read(fd, &part, part.count); if n <= 0 { break }; out += part[0..<n] }
        return String(decoding: out, as: UTF8.self)
    }

    private var recordingStreams: Int { count(pulse("list-source-outputs"), "source output(s) available") }
    private var playingStreams: Int { count(pulse("list-sink-inputs"), "sink input(s) available") }
    private func count(_ text: String, _ words: String) -> Int {
        text.components(separatedBy: "\n").first { $0.contains(words) }.flatMap { line in
            line.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }.last
        } ?? -1
    }

    /// Settings ▸ General ▸ Calls lists the server's devices, without the monitors of speakers, and opens none of them.
    func testTheDevicesAreListed() {
        let found = CallDevices.system()
        XCTAssertEqual(found[.output]?.map(\.id).sorted(), ["mic", "speaker"])
        XCTAssertEqual(found[.output]?.first { $0.isDefault }?.id, "speaker")
        XCTAssertEqual(found[.input], [], "both microphones here are monitors")
        XCTAssertEqual(recordingStreams, 0)
    }

    private func until(_ what: String, _ done: () -> Bool, line: UInt = #line) {
        let end = Date().addingTimeInterval(10)
        while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(done(), what, line: line)
    }

    private func record(_ seconds: Double, line: UInt = #line) {
        XCTAssertEqual(recordingStreams, 0, "before the press", line: line)
        XCTAssertTrue(controller.start(.voice, in: 10, locked: true), line: line)
        until("recorded", { self.controller.duration >= seconds }, line: line)
        XCTAssertEqual(recordingStreams, 1, line: line)
    }

    func testTheMicrophoneIsHeardAndLetGoAtOnce() throws {
        record(2.5)
        controller.pause()
        XCTAssertEqual(recordingStreams, 0, "paused")
        let wav = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: folder.path).first { $0.hasSuffix(".wav") })
        let samples = try Data(contentsOf: folder.appendingPathComponent(wav)).dropFirst(44 + 48000)
        var rises = 0, previous: Int16 = 0, n = 0
        Array(samples).withUnsafeBytes { for s in $0.bindMemory(to: Int16.self) { if previous < 0, s >= 0 { rises += 1 }; previous = s; n += 1 } }
        XCTAssertEqual(Double(rises) / (Double(n) / 48000), 440, accuracy: 4, "the tone in the microphone")
        // A steady tone stands at 31 / 1.8: the ceiling is 1.8 times the average peak.
        XCTAssertGreaterThan(controller.waveform(count: 20).max() ?? 0, 15)
        // The preview plays through the server.
        let before = playingStreams
        controller.togglePreview()
        until("the preview is heard") { self.playingStreams == before + 1 }
        until("and moves") { self.controller.position > 0.3 }
        controller.cancel()
        XCTAssertEqual(playingStreams, before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix("wav") }, [])
        XCTAssertEqual(failures, [])
    }

    func testSendingAndCancellingLetGo() {
        record(1)
        XCTAssertTrue(controller.send(options: SendOptions()))
        XCTAssertEqual(recordingStreams, 0, "sent")
        until("sent") { self.server.requests("sendMessage").count == 1 }
        record(0.6)
        controller.cancel()
        XCTAssertEqual(recordingStreams, 0, "cancelled")
        // Cancelled before the device answered.
        controller.start(.voice, in: 10, locked: false)
        controller.cancel()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(recordingStreams, 0, "cancelled while opening")
        XCTAssertEqual(failures, [])
    }

    func testAMicrophoneThatGoesAwayKeepsWhatWasSaid() throws {
        record(1)
        let id = try XCTUnwrap(pulse("list-source-outputs").components(separatedBy: "index: ").dropFirst().first.flatMap { Int($0.prefix { $0.isNumber }) })
        _ = pulse("kill-source-output \(id)")
        until("told") { !self.failures.isEmpty }
        XCTAssertEqual(controller.phase, .paused)
        XCTAssertGreaterThan(controller.duration, 0.9)
        XCTAssertEqual(recordingStreams, 0)
    }
}

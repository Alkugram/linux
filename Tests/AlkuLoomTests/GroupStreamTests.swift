@testable import AlkuLoom
import AlkuCalls
import CAlkuMedia
import Foundation
import TDClient
import XCTest

/// Live streams: the parts' header, asking for them in order, and playing them, with parts made here (H.264 and AAC in MP4,
/// as the server sends). Telegram's own servers are not part of this.
final class GroupStreamTests: XCTestCase {
    private func number(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * UInt32($0))) } }
    private func text(_ text: String) -> [UInt8] {
        var bytes = [UInt8(text.utf8.count)] + Array(text.utf8)
        while bytes.count % 4 != 0 { bytes.append(0) }
        return bytes
    }
    private func header(events: UInt32 = 1, offset: UInt32 = 0, signature: UInt32 = 0xA12E_810D) -> [UInt8] {
        number(signature) + text("mp4") + number(1) + number(events) + number(offset) + text("unified") + number(0) + number(0)
    }

    func testHeader() {
        let body: [UInt8] = [1, 2, 3, 4, 5]
        XCTAssertEqual(StreamPart.slice(Data(header() + body)).map(Array.init), body)
        XCTAssertEqual(StreamPart.slice(Data(header(offset: 2) + body)).map(Array.init), [3, 4, 5])
        XCTAssertNil(StreamPart.slice(Data(header(signature: 1) + body)))
        XCTAssertNil(StreamPart.slice(Data(header(events: 0) + body)))
        XCTAssertNil(StreamPart.slice(Data(header(offset: 5) + body)), "nothing left")
        for cut in 0..<header().count { XCTAssertNil(StreamPart.slice(Data(header().prefix(cut))), "cut at \(cut)") }
    }

    /// A second of a plain picture and a tone.
    private func part(_ shade: UInt8) throws -> Data {
        let path = NSTemporaryDirectory() + "alkugram-part-\(UUID().uuidString).mp4"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let side = 160, round = try XCTUnwrap(am_round_create(path, Int32(side), 200_000, 64_000))
        let pixels = [UInt8](repeating: shade, count: side * side * 4)
        for i in 0..<25 { XCTAssertEqual(am_round_picture(round, pixels, Double(i) / 25), 0) }
        let tone = (0..<48000).map { Int16(8000 * sin(Double($0) * 2 * .pi * 440 / 48000)) }
        XCTAssertEqual(am_round_sound(round, tone, Int32(tone.count)), 0)
        XCTAssertEqual(am_round_finish(round), 0)
        return Data(header()) + (try Data(contentsOf: URL(fileURLWithPath: path)))
    }

    func testSoundOfPartsRunsOn() throws {
        let sound = try XCTUnwrap(am_sound_create())
        defer { am_sound_free(sound) }
        let file = try XCTUnwrap(MemoryFile(try XCTUnwrap(StreamPart.slice(try part(100)))))
        for _ in 0..<3 {
            var samples: UnsafePointer<Int16>?
            let count = Int(am_sound_decode(sound, file.path, &samples))
            XCTAssertEqual(Double(count) / 48000, 1, accuracy: 0.15)
            let loud = (0..<count).map { abs(Int(samples![$0 * 2])) }.max() ?? 0
            XCTAssertGreaterThan(loud, 4000)
        }
    }

    func testPlaysPartsInOrder() throws {
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl")
        let parts = try [part(60), part(120), part(200)]
        var end: Int64 = 0, tooEarly = 0, requests: [TDObject] = []
        let stream = GroupStream(groupCallId: 7, output: "", silent: true) { request, done in
            requests.append(request)
            switch request.type {
            case "getGroupCallStreams":
                // Nothing yet at first.
                end = end == 0 ? 1 : 1_700_000_005_400
                done(TDObject("groupCallStreams", ["streams": end == 1 ? [] : [["@type": "groupCallStream", "channel_id": 1, "scale": 0, "time_offset": end]]]))
            default:
                let index = Int((request.int("time_offset")! - 1_700_000_003_000) / 1000)
                if index >= parts.count { done(TDObject("error", ["code": 400, "message": "TIME_TOO_BIG"])); return }
                if index == 1, tooEarly < 2 { tooEarly += 1; done(TDObject("error", ["code": 400, "message": "TIME_TOO_BIG"])); return }
                done(TDObject("data", ["data": parts[index].base64EncodedString()]))
            }
        }
        stream.pause = 0.02
        var shades: [UInt8] = [], started = 0
        stream.frames.observe { frame in
            XCTAssertEqual(frame.width, 160)
            let shade = frame.pixels[(80 * 160 + 80) * 4]
            if shades.last.map({ abs(Int($0) - Int(shade)) > 10 }) ?? true { shades.append(shade) }
        }
        stream.onStart = { started += 1 }
        stream.start()
        let limit = Date().addingTimeInterval(8)
        while shades.count < 3, Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        stream.stop()
        XCTAssertEqual(started, 1)
        XCTAssertEqual(shades.count, 3, "\(shades)")
        for (shade, wanted) in zip(shades, [60, 120, 200]) { XCTAssertEqual(Int(shade), wanted, accuracy: 8) }
        XCTAssertEqual(Array(stream.asked.prefix(5)), [1_700_000_003_000, 1_700_000_004_000, 1_700_000_004_000, 1_700_000_004_000, 1_700_000_005_000])
        for request in requests { XCTAssertEqual(schema.problems(request), [], request.type) }
    }
}

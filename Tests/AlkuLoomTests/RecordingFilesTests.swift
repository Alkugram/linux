@testable import AlkuLoom
import Foundation
import TDClient
import XCTest

func recordingTestFolder() -> URL { URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("alkugram-rec-\(UUID().uuidString)") }

func tone(_ frequency: Double, seconds: Double, amplitude: Double = 12000) -> [Int16] {
    (0..<Int(seconds * 48000)).map { Int16(amplitude * sin(2 * .pi * frequency * Double($0) / 48000)) }
}

final class RecordingFilesTests: XCTestCase {
    private var folder = URL(fileURLWithPath: "/")
    override func setUp() { folder = recordingTestFolder() }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testTheWaveformIsPackedAsTelegramReadsIt() {
        let values = (0..<100).map { UInt8($0 % 32) }
        let data = VoiceWaveform.pack(values)
        XCTAssertEqual(data.count, 63)
        XCTAssertEqual(ChatHistoryLibrary.waveformSamples(data.base64EncodedString()).prefix(100).map { Int($0) }, values.map { Int($0) })
        // A quiet recording stays low: the ceiling is never under 2500.
        XCTAssertEqual(VoiceWaveform.values(peaks: [UInt16](repeating: 250, count: 500)).max(), 3)
        XCTAssertEqual(VoiceWaveform.values(peaks: [UInt16](repeating: 0, count: 90) + [UInt16](repeating: 20000, count: 10)).last, 31)
        XCTAssertEqual(VoiceWaveform.values(peaks: [UInt16]()).count, 100)
    }

    func testATakeIsPrivateCropsAndEncodesOpus() throws {
        let files = RecordingFiles(folder: folder)
        let take = try XCTUnwrap(AudioTake(url: XCTUnwrap(files.make("wav"))))
        for part in [tone(300, seconds: 1), tone(1000, seconds: 2), tone(300, seconds: 1)] { part.withUnsafeBufferPointer { take.append($0) } }
        XCTAssertEqual(take.duration, 4)
        XCTAssertGreaterThan(take.takeLevel(), 11000)
        XCTAssertEqual(take.takeLevel(), 0)
        let rights = try FileManager.default.attributesOfItem(atPath: take.url.path)[.posixPermissions] as? Int
        XCTAssertEqual(rights, 0o600)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int, 0o700)
        // The paused recording plays from the file.
        take.seal()
        XCTAssertEqual(try XCTUnwrap(SoundPlayer(path: take.url.path)).duration, 4, accuracy: 0.01)
        // The middle part as Opus.
        let ogg = try XCTUnwrap(files.make("ogg"))
        XCTAssertTrue(take.encodeVoice(1..<3, to: ogg))
        let bytes = try Data(contentsOf: ogg)
        XCTAssertEqual(bytes.prefix(4), Data("OggS".utf8))
        XCTAssertNotNil(bytes.prefix(100).range(of: Data("OpusHead".utf8)))
        XCTAssertEqual(try XCTUnwrap(SoundPlayer(path: ogg.path)).duration, 2, accuracy: 0.05)
        // Cropping keeps the same part and goes on.
        XCTAssertTrue(take.crop(to: 1..<3))
        XCTAssertEqual(take.duration, 2)
        var rises = 0, previous: Int16 = 0
        XCTAssertTrue(take.read(0..<2, size: 4800) { for s in $0 { if previous < 0, s >= 0 { rises += 1 }; previous = s }; return true })
        XCTAssertEqual(Double(rises) / 2, 1000, accuracy: 2)
        tone(300, seconds: 0.5).withUnsafeBufferPointer { take.append($0) }
        XCTAssertEqual(take.duration, 2.5)
        take.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: take.url.path))
    }

    func testRoundVideoHasPicturesAndSound() throws {
        let files = RecordingFiles(folder: folder)
        let take = try XCTUnwrap(AudioTake(url: XCTUnwrap(files.make("wav"))))
        let pictures = try XCTUnwrap(PictureTake())
        tone(440, seconds: 3).withUnsafeBufferPointer { take.append($0) }
        let side = PictureTake.side
        for i in 0..<90 {
            // Red for the first second, then green, then blue.
            let color: [UInt8] = i < 30 ? [0, 0, 255, 255] : i < 60 ? [0, 255, 0, 255] : [255, 0, 0, 255]
            let bgra = (0..<side * side).flatMap { _ in color }
            bgra.withUnsafeBufferPointer { pictures.append($0, at: Double(i) / 30) }
        }
        let green = try XCTUnwrap(pictures.picture(at: 1.5))
        XCTAssertLessThan(green[0], 30); XCTAssertGreaterThan(green[1], 220); XCTAssertLessThan(green[2], 30)
        let mp4 = try XCTUnwrap(files.make("mp4"))
        XCTAssertTrue(pictures.encode(1..<3, sound: take, to: mp4))
        XCTAssertEqual(try XCTUnwrap(SoundPlayer(path: mp4.path)).duration, 2, accuracy: 0.06)
        XCTAssertNotNil(try Data(contentsOf: mp4).range(of: Data("avc1".utf8)))
        XCTAssertLessThanOrEqual(try XCTUnwrap(pictures.thumbnail(at: 1)).side, 320)
        XCTAssertFalse(pictures.encode(5..<6, sound: take, to: mp4))
    }

    func testFilesGoWhenTheirMessageIsSentOrDeleted() throws {
        let files = RecordingFiles(folder: folder)
        func file(_ kind: String) throws -> String {
            let url = try XCTUnwrap(files.make(kind))
            try Data([1]).write(to: url)
            return url.path
        }
        let there = { FileManager.default.fileExists(atPath: $0) }
        let sent = try file("ogg"), failed = try file("ogg"), deleted = try file("mp4")
        try Data([1]).write(to: URL(fileURLWithPath: deleted + ".jpg"))
        files.sending(sent, message: 11)
        files.sending(failed, message: 12)
        files.sending(deleted, message: 13)
        files.handle(TDObject("updateMessageSendSucceeded", ["old_message_id": 11, "message": ["@type": "message", "id": 21] as [String: Any]]))
        XCTAssertFalse(there(sent))
        files.handle(TDObject("updateMessageSendFailed", ["old_message_id": 12, "message": ["@type": "message", "id": 22] as [String: Any]]))
        XCTAssertTrue(there(failed), "a failed message can be sent again")
        files.handle(TDObject("updateDeleteMessages", ["message_ids": [13], "is_permanent": true, "from_cache": false]))
        XCTAssertFalse(there(deleted)); XCTAssertFalse(there(deleted + ".jpg"))
        files.handle(TDObject("updateMessageSendSucceeded", ["old_message_id": 22, "message": ["@type": "message", "id": 32] as [String: Any]]))
        XCTAssertFalse(there(failed))
        XCTAssertFalse(files.isSending)
        // What a crashed run left: takes at once, encoded files after a day. A running process's are left alone.
        let take = try file("wav"), encoded = try file("ogg")
        files.clean(isRunning: { _ in true })
        XCTAssertTrue(there(take))
        files.clean(isRunning: { _ in false })
        XCTAssertFalse(there(take)); XCTAssertTrue(there(encoded))
        files.clean(isRunning: { _ in false }, now: Date().addingTimeInterval(90000))
        XCTAssertFalse(there(encoded))
    }
}

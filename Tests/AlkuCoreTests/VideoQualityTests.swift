@testable import AlkuCore
import Foundation
import TDClient
import XCTest

final class VideoQualityTests: XCTestCase {
    private func level(_ key: Int, _ bandwidth: Int) -> VideoLevel { VideoLevel(key: key, width: key * 16 / 9, height: key, bandwidth: bandwidth, file: Int64(key), size: 1000, playlist: Int64(key) + 1) }
    private lazy var levels = [level(360, 400_000), level(480, 900_000), level(720, 2_400_000), level(1080, 5_000_000)]

    func testLevelsOfAMessage() {
        func item(_ width: Int, _ height: Int, _ codec: String, _ id: Int, size: Int = 1_000_000) -> [String: Any] {
            ["@type": "alternativeVideo", "width": width, "height": height, "codec": codec, "video": ["@type": "file", "id": id, "size": size] as [String: Any], "hls_file": ["@type": "file", "id": id + 100] as [String: Any]]
        }
        var content = TDObject(["@type": "messageVideo", "video": ["@type": "video", "duration": 10] as [String: Any],
                                "alternative_videos": [item(1280, 720, "h264", 1), item(640, 360, "h265", 2), item(1920, 1080, "av01", 3), item(720, 1280, "h264", 4, size: 2_000_000)]])
        let found = VideoLevels.read(content)
        XCTAssertEqual(found.map(\.key), [360, 720], "AV1 does not count; one file a quality, by the shorter side")
        XCTAssertEqual(found.map(\.file), [2, 4])
        XCTAssertEqual(found[0].bandwidth, 800_000)
        XCTAssertEqual(found.map(\.title), ["360p", "720p"])
        content["alternative_videos"] = []
        XCTAssertEqual(VideoLevels.read(content), [])
    }

    func testChoosing() {
        XCTAssertEqual(VideoLevels.first(levels), 2, "the smallest of at least 600")
        XCTAssertEqual(VideoLevels.first(Array(levels.prefix(2))), 0, "else the smallest")
        XCTAssertEqual(VideoLevels.nearest(levels, to: 700), 2)
        XCTAssertEqual(VideoLevels.nearest(levels, to: 2160), 3)
        XCTAssertEqual(VideoLevels.first(levels, bandwidth: 1_000_000), 0, "the first piece of 480 would take over four seconds")
        XCTAssertEqual(VideoLevels.first(levels, bandwidth: 1_200_000), 1)
        // Up only when the connection has plenty to spare, down as soon as it does not carry it.
        XCTAssertEqual(VideoLevels.next(levels, current: 1, bandwidth: 3_000_000, segment: 4, buffered: 20), 1)
        XCTAssertEqual(VideoLevels.next(levels, current: 1, bandwidth: 4_000_000, segment: 4, buffered: 20), 2)
        XCTAssertEqual(VideoLevels.next(levels, current: 2, bandwidth: 2_600_000, segment: 4, buffered: 10), 2)
        XCTAssertEqual(VideoLevels.next(levels, current: 2, bandwidth: 1_000_000, segment: 4, buffered: 0), 1)
        XCTAssertEqual(VideoLevels.next(levels, current: 2, bandwidth: 50_000, segment: 4, buffered: 0), 0)
    }

    func testBandwidthFallsQuickly() throws {
        var estimate = BandwidthEstimate()
        XCTAssertNil(estimate.bitsPerSecond)
        for _ in 0..<20 { estimate.add(bytes: 1_000_000, seconds: 1) }
        XCTAssertEqual(try XCTUnwrap(estimate.bitsPerSecond), 8_000_000, accuracy: 1000)
        for _ in 0..<3 { estimate.add(bytes: 100_000, seconds: 1) }
        XCTAssertLessThan(try XCTUnwrap(estimate.bitsPerSecond), 4_600_000)
    }

    func testFragments() throws {
        let text = "#EXTM3U\n#EXT-X-MAP:URI=\"mtproto\",BYTERANGE=\"100@0\"\n#EXTINF:4,\n#EXT-X-BYTERANGE:200@100\nx\n#EXTINF:4,\n#EXT-X-BYTERANGE:300\nx\n#EXTINF:2.5,\n#EXT-X-BYTERANGE:50@600\nx\n#EXT-X-ENDLIST\n"
        let list = try XCTUnwrap(FragmentList(text, size: 650))
        XCTAssertEqual(list.header, 0..<100)
        XCTAssertEqual(list.fragments.map(\.bytes), [100..<300, 300..<600, 600..<650])
        XCTAssertEqual(list.duration, 10.5)
        XCTAssertEqual([0, 3.9, 4, 9, 99].map(list.index(at:)), [0, 0, 1, 2, 2])
        XCTAssertEqual(list.pieces(from: 5), [0..<100, 300..<650])
        XCTAssertEqual(list.time(reached: 450, from: 4), 6, accuracy: 0.001)
        XCTAssertEqual(list.time(reached: 650, from: 4), 10.5)
        XCTAssertNil(FragmentList(text, size: 640), "a piece outside the file")
        XCTAssertNil(FragmentList("<html>", size: 650))
        XCTAssertNil(FragmentList("#EXTM3U\n#EXTINF:4,\n#EXT-X-BYTERANGE:9223372036854775807@9223372036854775807\nx\n", size: 650))
    }
}

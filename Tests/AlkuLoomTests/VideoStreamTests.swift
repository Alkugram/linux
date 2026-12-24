@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import CAlkuMedia
import Foundation
import LoomCore
import TDClient
import XCTest

/// Videos that play while they come: from an invented clip whose server gives it in parts.
@MainActor
final class VideoStreamTests: XCTestCase {
    private static let qualities = [DemoVideos.Quality(width: 128, height: 128, rate: 200_000), .init(width: 480, height: 480, rate: 1_200_000)]
    private static let folder: String? = {
        let folder = NSTemporaryDirectory() + "video-stream-tests-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        // Twelve seconds, brighter each second, with a tone.
        guard let round = am_round_create(folder + "/clip.mp4", 128, 600_000, 64_000) else { return nil }
        for i in 0..<240 {
            var p = [UInt8](repeating: UInt8(10 + i / 20 * 20), count: 128 * 128 * 4)
            for k in 0..<128 * 128 { p[k * 4 + 3] = 255 }
            am_round_picture(round, p, Double(i) / 20)
            am_round_sound(round, (0..<2400).map { Int16(8000 * sin(Double($0 + i * 2400) * 2 * .pi * 440 / 48000)) }, 2400)
        }
        guard am_round_finish(round) == 0, DemoVideos.prepare(folder, clip: folder + "/clip.mp4", sound: nil, qualities: qualities, length: 12) else { return nil }
        return folder
    }()

    private var server = FakeTDServer(), account: Account!, videos: DemoVideos!
    private var files: [Int64: String] = [:]

    override func setUp() async throws {
        let folder = try XCTUnwrap(Self.folder)
        files = [DemoVideos.original: folder + "/stream-original.mp4", DemoVideos.original + 1: folder + "/stream-128.mp4", DemoVideos.original + 2: folder + "/stream-480.mp4",
                 DemoVideos.original + 11: folder + "/stream-128.m3u8", DemoVideos.original + 12: folder + "/stream-480.m3u8"]
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        videos = DemoVideos(files: files)
        videos.install(on: server)
        VideoStream.bandwidth = BandwidthEstimate()
    }

    private func message(alternatives: Bool = true) -> HistoryMessage {
        var content = DemoVideos.content(files, qualities: Self.qualities, length: 12)
        if !alternatives { content["alternative_videos"] = [] }
        return HistoryMessage(TDObject(["@type": "message", "id": 7, "chat_id": 3001, "date": 1, "is_outgoing": false, "sender_id": ["@type": "messageSenderUser", "user_id": 2002] as [String: Any], "content": content]))
    }

    private func wait(_ what: String, _ seconds: Double = 20, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), what)
    }

    /// The shown picture's grey, 10 + 20 a second.
    private func second(_ video: ViewerVideo) -> Int { Int(video.shownTime) }

    func testFitsOnlyWhatIsNotHereYet() {
        XCTAssertTrue(VideoStream.fits(message(), account: account))
        XCTAssertTrue(VideoStream.fits(message(alternatives: false), account: account))
        let photo = HistoryMessage(TDObject(["@type": "message", "id": 8, "chat_id": 3001, "date": 1, "is_outgoing": false, "content": ["@type": "messagePhoto"] as [String: Any]]))
        XCTAssertFalse(VideoStream.fits(photo, account: account))
    }

    func testPlaysAQualityBeforeItIsHereAndSeeks() async throws {
        videos.speed = 20_000
        let stream = VideoStream(message(), account: account, quality: .fixed(480)), video = ViewerVideo(stream: stream, layer: ViewerVideoLayer())
        video.volume = 0
        video.play()
        await wait("the first picture") { video.hasPicture && !video.isBuffering }
        let file = DemoVideos.original + 2, size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: files[file]!)[.size] as? Int)
        XCTAssertLessThan(videos.ready[file]?.reduce(0) { $0 + $1.count } ?? 0, size, "it plays before it is here")
        XCTAssertNil(videos.ready[DemoVideos.original], "the original is left alone")
        XCTAssertEqual(video.duration, 12, accuracy: 0.2)
        XCTAssertFalse(stream.ranges.isEmpty)
        // To a place that is not here: asked for from there on.
        video.seek(9)
        XCTAssertTrue(video.isBuffering)
        await wait("the picture at 9 s") { !video.isBuffering && video.shownTime >= 8.9 }
        XCTAssertLessThan(video.shownTime, 11)
        XCTAssertTrue(server.requests("downloadFile").contains { $0.int("file_id") == file && ($0.int("offset") ?? 0) > 10_000 }, "size \(size), \(server.requests("downloadFile").map { [$0.int("file_id") ?? 0, $0.int("offset") ?? 0, $0.int("limit") ?? 0] })")
        for request in server.requests("downloadFile") { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], []) }
        await wait("the end") { !video.playing }
        XCTAssertEqual(video.position, 12, accuracy: 0.3)
        video.stop()
    }

    func testTheListTellsWhenFragmentsBegin() throws {
        let path = try XCTUnwrap(files[DemoVideos.original + 2]), size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: path)[.size] as? Int)
        let text = try String(contentsOfFile: XCTUnwrap(files[DemoVideos.original + 12]), encoding: .utf8), list = try XCTUnwrap(FragmentList(text, size: Int64(size)))
        XCTAssertGreaterThan(list.fragments.count, 3)
        // The first picture of a piece is at the moment the list says.
        for index in [1, list.fragments.count / 2, list.fragments.count - 1] {
            var part = try XCTUnwrap(FileManager.default.contents(atPath: path))
            let whole = [UInt8](part), pieces = list.pieces(from: list.fragments[index].start + 0.01)
            part = Data(pieces.flatMap { whole[Int($0.lowerBound)..<Int($0.upperBound)] })
            let cut = NSTemporaryDirectory() + "piece-\(UUID().uuidString).mp4"
            try part.write(to: URL(fileURLWithPath: cut))
            defer { try? FileManager.default.removeItem(atPath: cut) }
            let time = try XCTUnwrap(FrameSource(path: cut)?.next(width: 16, height: 16)?.time)
            XCTAssertEqual(time, list.fragments[index].start, accuracy: 0.15)
        }
    }

    func testAutoGoesUpAndAChoiceHolds() async throws {
        videos.speed = 8_000_000
        let stream = VideoStream(message(), account: account, quality: .auto), video = ViewerVideo(stream: stream, layer: ViewerVideoLayer())
        video.volume = 0
        XCTAssertEqual(stream.levels[stream.level].key, 128, "no quality reaches 600: the smallest first")
        video.play()
        await wait("more on a quick connection") { stream.levels[stream.level].key == 480 }
        let at = video.position
        XCTAssertLessThan(at, 6, "soon")
        await wait("it goes on") { video.shownTime > at + 0.5 }
        stream.choose(.fixed(144))
        await wait("the nearest to the choice") { stream.levels[stream.level].key == 128 }
        XCTAssertGreaterThan(video.position, at)
        await wait("it goes on in the other") { video.shownTime > at + 1.5 }
        XCTAssertEqual(stream.quality, .fixed(144))
        video.stop()
    }

    func testAChoiceWhilePaused() async throws {
        videos.speed = 8_000_000
        let stream = VideoStream(message(), account: account, quality: .fixed(128)), video = ViewerVideo(stream: stream, layer: ViewerVideoLayer())
        video.volume = 0
        video.play()
        await wait("a second") { video.position > 1 }
        video.pause()
        let at = video.position
        stream.choose(.fixed(480))
        await wait("the other quality") { stream.level == 1 }
        XCTAssertEqual(video.position, at, accuracy: 0.05)
        XCTAssertFalse(video.playing)
        video.stop()
    }

    func testTheOriginalPlaysInPartsToo() async throws {
        videos.speed = 100_000
        let stream = VideoStream(message(alternatives: false), account: account, quality: .fixed(720)), video = ViewerVideo(stream: stream, layer: ViewerVideoLayer())
        XCTAssertTrue(stream.choices.isEmpty)
        video.volume = 0
        video.play()
        await wait("the first picture") { video.hasPicture && !video.isBuffering }
        video.seek(8)
        await wait("the picture at 8 s") { !video.isBuffering && video.shownTime >= 7.9 }
        video.stop()
        await wait("what is not watched is not fetched") { !self.server.requests("cancelDownloadFile").isEmpty }
    }

    func testSoundComesInPartsToo() async throws {
        videos.speed = 8_000_000
        let stream = VideoStream(message(), account: account, quality: .fixed(480))
        var opened: VideoStream.Opened?
        stream.open(at: 5) { opened = $0 }
        await wait("open") { opened != nil }
        let sound = try XCTUnwrap(opened?.sound)
        XCTAssertEqual(sound.duration, 12, accuracy: 0.2)
        XCTAssertEqual(sound.position, 5, accuracy: 0.1)
        opened?.close()
        stream.close()
    }

    func testClosingWhileReadersWait() async throws {
        videos.speed = 1000 // nothing much comes
        let stream = VideoStream(message(), account: account, quality: .fixed(480)), video = ViewerVideo(stream: stream, layer: ViewerVideoLayer())
        video.play()
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(video.isBuffering)
        XCTAssertFalse(video.hasPicture)
        video.stop()
    }

    func testTheViewerSavesAQualityAndTheOriginal() async throws {
        videos.speed = 8_000_000
        let downloads = NSTemporaryDirectory() + "stream-saved-\(UUID().uuidString)", before = LocalSettings.shared
        LocalSettings.shared = LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        LocalSettings.shared.set("data.folder", downloads)
        defer { LocalSettings.shared = before }
        let viewer = MediaViewer(account: account, avatars: Avatars(account: account, palette: Palette.builtIn("day")!, scale: 1), strings: Strings(language: "en"))
        viewer.size = CGSize(width: 1200, height: 800)
        viewer.openAlone([message()], message: 7)
        XCTAssertEqual(viewer.qualities.map(\.key), [480, 128])
        XCTAssertEqual(viewer.saveItems().count, 3)
        await wait("it plays") { viewer.video?.hasPicture == true }
        viewer.choose(.fixed(480))
        XCTAssertEqual(LocalSettings.shared.string("video.quality"), "480")
        for (choice, file) in [("save:128", DemoVideos.original + 1), ("save:", DemoVideos.original)] {
            viewer.savedPath = nil
            viewer.handle([.string("menu"), .string(choice)])
            await wait("saved \(choice)") { viewer.savedPath != nil }
            XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: XCTUnwrap(viewer.savedPath))), try Data(contentsOf: URL(fileURLWithPath: files[file]!)))
            if let saved = viewer.savedPath { try? FileManager.default.removeItem(atPath: saved) }
        }
        viewer.close()
    }
}

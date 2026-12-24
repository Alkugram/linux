@testable import AlkuCore
@testable import AlkuLoom
import CAlkuMedia
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient
import XCTest

/// The video editor: what the written file is (its length, sound, size and pictures), and the editor's own steps.
@MainActor
final class VideoEditorTests: SecurityTestCase {
    var editors: PhotoEditors!
    var clip = ""

    override func setUp() async throws {
        try await super.setUp()
        editors = PhotoEditors(modals: modals, strings: Strings.shared, scale: 1, settings: LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        clip = FileManager.default.temporaryDirectory.appendingPathComponent("clip-\(UUID().uuidString).mp4").path
        try Self.write(clip)
    }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(atPath: clip)
        try await super.tearDown()
    }

    /// 4 seconds, 128 × 128, 20 pictures a second: the left half red, the right half brighter each second; a tone.
    static func write(_ path: String) throws {
        let round = try XCTUnwrap(am_round_create(path, 128, 600_000, 64_000))
        for i in 0..<80 {
            var p = [UInt8](repeating: 255, count: 128 * 128 * 4)
            let gray = UInt8(40 + i / 20 * 60)
            for y in 0..<128 { for x in 0..<128 { let at = (y * 128 + x) * 4; if x < 64 { p[at] = 0; p[at + 1] = 0 } else { p[at] = gray; p[at + 1] = gray; p[at + 2] = gray } } }
            am_round_picture(round, p, Double(i) / 20)
            let sound = (0..<2400).map { Int16(8000 * sin(Double($0 + i * 2400) * 2 * .pi * 440 / 48000)) }
            am_round_sound(round, sound, 2400)
        }
        XCTAssertEqual(am_round_finish(round), 0)
    }

    private func render(_ edit: VideoEdit) throws -> (info: am_file_info, film: VideoFilm) {
        let film = try XCTUnwrap(VideoFilm(path: clip)), still = try XCTUnwrap(film.still(at: 0)), to = clip + ".out.mp4"
        addTeardownBlock { try? FileManager.default.removeItem(atPath: to) }
        XCTAssertTrue(VideoRender(edit, of: clip, film: film, still: still, levels: .init(still), to: to).wait())
        var info = am_file_info()
        XCTAssertEqual(am_probe(to, &info), 0)
        return (info, try XCTUnwrap(VideoFilm(path: to)))
    }
    private func rgb(_ p: PhotoPicture?, _ x: Double, _ y: Double) -> [Int] {
        guard let p else { return [] }
        let i = (Int(y * Double(p.height)) * p.width + Int(x * Double(p.width))) * 4
        return [Int(p.pixels[i + 2]), Int(p.pixels[i + 1]), Int(p.pixels[i])]
    }
    private func assertClose(_ a: [Int], _ b: [Int], _ slack: Int = 14, _ what: String = "", line: UInt = #line) {
        XCTAssertTrue(a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) <= slack }, "\(a) is not \(b) \(what)", line: line)
    }

    func testCut() throws {
        var edit = VideoEdit(duration: 4)
        edit.start = 1.5
        edit.end = 3
        let (info, film) = try render(edit)
        XCTAssertEqual(info.duration, 1.5, accuracy: 0.08)
        XCTAssertEqual(info.has_audio, 1)
        XCTAssertEqual([info.width, info.height], [128, 128])
        assertClose(rgb(film.still(at: 0), 0.8, 0.5), [100, 100, 100], 14, "from the second second")
        assertClose(rgb(film.still(at: 1), 0.8, 0.5), [160, 160, 160], 14, "from the third")
        assertClose(rgb(film.still(at: 0), 0.2, 0.5), [255, 0, 0], 30)
    }

    func testMutedKeepsThePictures() throws {
        var edit = VideoEdit(duration: 4)
        edit.muted = true
        let (info, film) = try render(edit)
        XCTAssertEqual(info.has_audio, 0)
        XCTAssertEqual(info.duration, 4, accuracy: 0.1)
        assertClose(rgb(film.still(at: 3.5), 0.8, 0.5), [220, 220, 220])
    }

    func testTurnCropDraw() throws {
        var edit = VideoEdit(duration: 4)
        edit.end = 1
        // A quarter counterclockwise puts the red half at the bottom; its upper right quarter stays.
        edit.photo = PhotoEdit(turns: 3, mirrored: false, crop: CGRect(x: 0.5, y: 0.25, width: 0.5, height: 0.5))
        // On the original's lower right quarter: at the upper right of what is kept.
        edit.photo.paint.strokes = [.init(tool: .pen, points: [CGPoint(x: 80, y: 120), CGPoint(x: 80, y: 128)], width: 16, ink: .init(0x00FF00), unit: 128)]
        XCTAssertEqual(edit.outputSize(CGSize(width: 128, height: 128)).width, 64)
        let (info, film) = try render(edit)
        XCTAssertEqual([info.width, info.height], [64, 64])
        let shown = film.still(at: 0.5)
        assertClose(rgb(shown, 0.3, 0.2), [40, 40, 40])
        assertClose(rgb(shown, 0.3, 0.8), [255, 0, 0], 30)
        assertClose(rgb(shown, 0.93, 0.25), [0, 255, 0], 60, "the drawing turns too")
    }

    func testColours() throws {
        var edit = VideoEdit(duration: 4)
        edit.end = 1
        edit.tools = [.saturation: -100]
        let gray = try render(edit).film.still(at: 0.5), c = rgb(gray, 0.2, 0.5)
        assertClose(c, [54, 54, 54], 16, "red without its colour")
        // Unchanged colours come through the table as they were.
        edit.tools = [.contrast: 1]
        let same = try XCTUnwrap(edit.colors(levels: nil))
        XCTAssertEqual(same.count, 33 * 33 * 33 * 3)
        XCTAssertEqual(Int(same.last!), 255 * 256)
        edit.tools = [.exposure: 60]
        XCTAssertGreaterThan(rgb(try render(edit).film.still(at: 0.5), 0.8, 0.5)[0], 50, "the dark half, 40 before, is lighter")
    }

    func testStoppedRenderLeavesNoFile() throws {
        let film = try XCTUnwrap(VideoFilm(path: clip)), to = clip + ".stopped.mp4"
        var edit = VideoEdit(duration: 4)
        edit.start = 0.5
        let render = VideoRender(edit, of: clip, film: film, still: nil, levels: nil, to: to)
        render.cancel()
        XCTAssertFalse(render.wait())
        XCTAssertFalse(FileManager.default.fileExists(atPath: to))
    }

    func testEditorTrimsAndSends() async throws {
        var made: OutgoingFile?
        editors.openVideo(clip) { made = $0 }
        let editor = try XCTUnwrap(editors.videoEditor), view = try XCTUnwrap(modals.top?.view)
        XCTAssertEqual(modals.top?.document, "media.video_editor")
        await settle("the strip") { editor.timeline.stripWidth > 100 }
        // The left handle a quarter of the way in.
        let width = Double(editor.timeline.stripWidth) - 24
        editor.timeline.press(6)
        editor.timeline.move(width / 4)
        editor.timeline.release(6 + width / 4)
        XCTAssertEqual(editor.edit.start, 1, accuracy: 0.05)
        view.handle("done")
        let file = try XCTUnwrap(made)
        XCTAssertEqual(file.kind, .video)
        XCTAssertEqual(file.film?.edit.start ?? 0, 1, accuracy: 0.05)
        let cover = try XCTUnwrap(OutgoingFile.cover(PhotoEditorTests.picture(), PhotoEdit()))
        file.cover = cover
        let batch = OutgoingMedia([file]).batches()
        let content = try XCTUnwrap(batch.first?.first), video = content["video"] as? [String: Any]
        XCTAssertEqual(TDSchema.shared?.problems(TDObject("sendMessage", ["chat_id": 1, "input_message_content": content])) ?? [], [])
        XCTAssertEqual((video?["cover"] as? [String: Any])?["path"] as? String, cover)
        XCTAssertEqual(video?["duration"] as? Int, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "sent only once it is written")
        XCTAssertNil(modals.top)
    }

    /// "Done" without a change makes the photo too.
    func testAVideoAsAPhoto() async throws {
        var made: PhotoFile?, answered = false
        editors.photo(clip) { made = $0; answered = true }
        try XCTUnwrap(modals.top?.view).handle("done")
        await settle("the photo") { answered }
        let photo = try XCTUnwrap(made)
        XCTAssertTrue(photo.isVideo)
        var info = am_file_info()
        XCTAssertEqual(am_probe(photo.path, &info), 0)
        XCTAssertEqual(info.width, info.height)
        XCTAssertEqual([info.has_video, info.has_audio], [1, 0])
        XCTAssertTrue(FileManager.default.fileExists(atPath: photo.still))
    }

    func testMutedGoesOutAsAnimation() throws {
        var made: OutgoingFile?
        editors.openVideo(clip) { made = $0 }
        let view = try XCTUnwrap(modals.top?.view), editor = try XCTUnwrap(editors.videoEditor)
        XCTAssertTrue(editor.hasAudio)
        editor.change { $0.muted = true }
        view.handle("done")
        XCTAssertEqual(made?.kind, .gif)
        XCTAssertEqual(OutgoingMedia([made!]).batches().first?.first?["@type"] as? String, "inputMessageAnimation")
    }

    func testVideoCoverInThePreview() throws {
        let sender = PreviewSender(files: [try XCTUnwrap(OutgoingFile(path: clip))], asMedia: true, chat: .init(), strings: Strings.shared, scale: 1, windowHeight: 800)
        func flag(_ name: String) -> Bool? { if case let .record(r) = sender.record() { return r[name]?.isTruthy }; return nil }
        XCTAssertEqual(flag("isSingleVideo"), true)
        XCTAssertEqual(flag("hasVideoCover"), false)
        let cover = try XCTUnwrap(OutgoingFile.cover(PhotoEditorTests.picture(), PhotoEdit()))
        sender.onCover = { _, done in done(cover) }
        let id = sender.files[0].id
        sender.editCover()
        XCTAssertEqual(flag("hasVideoCover"), true)
        XCTAssertNotEqual(sender.files[0].id, id, "the row draws the new picture")
        XCTAssertEqual(sender.files[0].picture(box: 400)?.width, 400)
        sender.setCover(nil)
        XCTAssertEqual(flag("hasVideoCover"), false)
    }
}

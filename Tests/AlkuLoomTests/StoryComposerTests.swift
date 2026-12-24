@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient
import XCTest

/// The window of a new story: its caption, a video's cover, drafts and what is put on the canvas.
@MainActor
final class StoryComposerTests: SecurityTestCase {
    private var editors: PhotoEditors!
    private var folder: URL!
    private var drafts: StoryDrafts!
    private var clip: String { folder.appendingPathComponent("clip.mp4").path }
    private var photo: String { folder.appendingPathComponent("photo.jpg").path }

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("composer-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        editors = PhotoEditors(modals: modals, strings: Strings.shared, scale: 1, settings: LocalSettings(url: folder.appendingPathComponent("settings.json")))
        drafts = StoryDrafts(directory: folder.appendingPathComponent("drafts"))
        try VideoEditorTests.write(clip)
        let written = try XCTUnwrap(OutgoingFile.write(.init(pixels: .init(repeating: 90, count: 90 * 160 * 4), width: 90, height: 160, turned: false), quality: 90))
        try FileManager.default.moveItem(atPath: written, toPath: photo)
    }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    private func until(_ line: UInt = #line, _ done: () -> Bool) async {
        for _ in 0..<400 where !done() { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(done(), "never happened", line: line)
    }

    private func open(_ path: String, _ draft: StoryDrafts.Draft? = nil) async -> StoryComposer {
        let composer = StoryComposer(path: path, editors: editors, strings: Strings.shared, captionView: nil, drafts: drafts, draft: draft)
        composer.open()
        await until { composer.isReady }
        return composer
    }

    func testCaptionGoesWithItsFormatting() async {
        let composer = await open(photo)
        var sent: StoryDraft?
        composer.onNext = { sent = $0 }
        composer.caption.set(FormattedText("  sea and sun", runs: [TextRun(.bold, 2..<5)]))
        composer.press("next")
        await until { sent != nil }
        XCTAssertEqual(sent?.caption, FormattedText("sea and sun", runs: [TextRun(.bold, 0..<3)]))
        composer.modal?.finish(nil)
    }

    func testCoverIsCountedFromTheKeptPart() async {
        let composer = await open(clip)
        composer.press("cover")
        composer.coverWindow?.show(2.5)
        composer.coverWindow?.modal?.press()
        await until { composer.cover != nil }
        XCTAssertEqual(composer.cover ?? 0, 2.5, accuracy: 0.001)
        composer.change { $0.start = 1; $0.end = 3.5 }
        func next() async -> StoryDraft? {
            var sent: StoryDraft?
            composer.onNext = { sent = $0 }
            composer.press("next")
            await until { sent != nil }
            _ = sent?.media.wait()
            return sent
        }
        let first = await next()
        XCTAssertEqual(first?.request.object("content")?.double("cover_frame_timestamp") ?? 0, 1.5, accuracy: 0.001)
        XCTAssertEqual(first.map { TDSchema.shared?.problems($0.request) ?? [] }, [])
        // Cut away: the first frame again.
        composer.change { $0.start = 3 }
        let second = await next()
        XCTAssertEqual(second?.cover, 0)
        composer.modal?.finish(nil)
    }

    func testDraftComesBackAsItWas() async throws {
        let composer = await open(clip)
        composer.onLeave = { $0(.save) }
        composer.caption.set(FormattedText("later", runs: [TextRun(.italic, 0..<5)]))
        composer.act("period", .int(48))
        composer.setCover(2)
        composer.change { $0.start = 1; $0.end = 3; $0.muted = true }
        composer.press("close")
        await until { composer.modal == nil || composer.modal?.closing == true }
        let saved = try XCTUnwrap(drafts.list().first)
        let mode = try FileManager.default.attributesOfItem(atPath: (drafts.path(saved) as NSString).deletingLastPathComponent)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o700)
        // The original may go.
        try FileManager.default.removeItem(atPath: clip)

        let again = await open(drafts.path(saved), saved)
        XCTAssertEqual(again.caption.content, FormattedText("later", runs: [TextRun(.italic, 0..<5)]))
        XCTAssertEqual([Double(again.period), again.cover, again.edit.start, again.edit.end], [48, 2, 1, 3])
        XCTAssertTrue(again.edit.muted)
        // Nothing new: it closes without a question; changed and kept, it is the same draft.
        again.onLeave = { $0(.save) }
        again.act("period", .int(6))
        again.press("close")
        await until { again.modal == nil || again.modal?.closing == true }
        XCTAssertEqual(drafts.list().map(\.id), [saved.id])
        XCTAssertEqual(drafts.list().first?.period, 6)

        let last = await open(drafts.path(saved), drafts.list().first)
        last.onLeave = { $0(.discard) }
        last.act("period", .int(24))
        last.press("close")
        await until { self.drafts.list().isEmpty }
        XCTAssertTrue(drafts.list().isEmpty)
    }

    func testLeavingCanBeCancelledAndAPostedDraftGoes() async throws {
        let composer = await open(photo)
        composer.onLeave = { $0(nil) }
        composer.act("period", .int(48))
        composer.press("close")
        XCTAssertEqual(composer.modal?.closing, false)
        composer.onLeave = { $0(.save) }
        composer.press("close")
        await until { !self.drafts.list().isEmpty }
        let saved = try XCTUnwrap(drafts.list().first), again = await open(drafts.path(saved), saved)
        var sent: StoryDraft?
        again.onNext = { sent = $0 }
        again.press("next")
        await until { sent != nil }
        again.posted(try XCTUnwrap(sent))
        await until { self.drafts.list().isEmpty }
        again.modal?.finish(nil)
    }
}

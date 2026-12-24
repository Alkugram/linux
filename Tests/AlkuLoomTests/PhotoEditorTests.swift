@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import TDClient
import XCTest

/// The photo editor and its canvas: geometry, what is drawn into the file, Undo, and the pointer on the real views.
@MainActor
final class PhotoEditorTests: SecurityTestCase {
    var editors: PhotoEditors!

    override func setUp() async throws {
        try await super.setUp()
        editors = PhotoEditors(modals: modals, strings: Strings.shared, scale: 1, settings: LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
    }

    /// Red at the left, blue at the right; the top line is green.
    static func picture(_ w: Int = 400, _ h: Int = 200) -> PhotoPicture {
        var p = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let c: [UInt8] = y < 20 ? [0, 255, 0] : x < w / 2 ? [0, 0, 255] : [255, 0, 0]
            for i in 0..<3 { p[(y * w + x) * 4 + i] = c[i] }
        } }
        return PhotoPicture(pixels: p, width: w, height: h)!
    }
    func rgb(_ p: PhotoPicture, _ x: Int, _ y: Int) -> UInt32 {
        let i = (y * p.width + x) * 4
        return UInt32(p.pixels[i + 2]) << 16 | UInt32(p.pixels[i + 1]) << 8 | UInt32(p.pixels[i])
    }

    func testTurnMirrorCrop() throws {
        let picture = Self.picture()
        var edit = PhotoEdit()
        edit.rotate()
        var out = try XCTUnwrap(edit.render(picture))
        XCTAssertEqual([out.width, out.height], [200, 400])
        // Clockwise: the top goes to the right, the left to the top.
        XCTAssertEqual(rgb(out, 195, 200), 0x00FF00)
        XCTAssertEqual(rgb(out, 50, 50), 0xFF0000)
        edit.mirror()
        out = try XCTUnwrap(edit.render(picture))
        XCTAssertEqual(rgb(out, 5, 200), 0x00FF00)
        // Clockwise as seen also when mirrored: the green side goes to the top.
        edit.rotate()
        out = try XCTUnwrap(edit.render(picture))
        XCTAssertEqual([out.width, out.height], [400, 200])
        XCTAssertEqual(rgb(out, 200, 5), 0x00FF00)
        XCTAssertEqual(rgb(out, 390, 100), 0xFF0000)

        edit = PhotoEdit()
        edit.crop = CGRect(x: 0, y: 0.5, width: 0.25, height: 0.5)
        XCTAssertEqual(edit.kept(picture.size), CGRect(x: 0, y: 100, width: 100, height: 100))
        edit.rotate()
        XCTAssertEqual(edit.kept(picture.size), CGRect(x: 0, y: 0, width: 100, height: 100), "the window turns with the picture")
        out = try XCTUnwrap(edit.render(picture))
        XCTAssertEqual([out.width, out.height], [100, 100])
        XCTAssertEqual(rgb(out, 50, 50), 0xFF0000)
    }

    func testDrawingsFollowThePicture() throws {
        let picture = Self.picture()
        var edit = PhotoEdit()
        edit.paint.strokes = [.init(tool: .pen, points: [CGPoint(x: 300, y: 100), CGPoint(x: 340, y: 100)], width: 20, ink: .init(0xFFFFFF), unit: 400)]
        XCTAssertEqual(rgb(try XCTUnwrap(edit.render(picture)), 320, 100), 0xFFFFFF)
        edit.mirror()
        XCTAssertEqual(rgb(try XCTUnwrap(edit.render(picture)), 80, 100), 0xFFFFFF)
        // The eraser takes drawings away, not the picture.
        edit.paint.strokes.append(.init(tool: .eraser, points: [CGPoint(x: 320, y: 90), CGPoint(x: 320, y: 110)], width: 30, ink: .init(0), unit: 400))
        XCTAssertEqual(rgb(try XCTUnwrap(edit.render(picture)), 80, 100), 0x0000FF)
    }

    func testCropKeepsProportionsFromTheOppositeCorner() {
        let area = CGSize(width: 400, height: 300), old = CGRect(x: 100, y: 100, width: 100, height: 100)
        let r = PhotoCropView.fitted(CGRect(x: 50, y: 80, width: 150, height: 120), corner: (true, true), previous: old, area: area, ratio: 1)
        XCTAssertEqual(r, CGRect(x: 50, y: 50, width: 150, height: 150))
        XCTAssertEqual(PhotoCropView.fitted(CGRect(x: 190, y: 190, width: 10, height: 10), corner: (true, true), previous: old, area: area, ratio: 0), CGRect(x: 160, y: 160, width: 40, height: 40))
        XCTAssertEqual(PhotoCropView.fitted(old.offsetBy(dx: 900, dy: -900), corner: nil, previous: old, area: area, ratio: 0), CGRect(x: 300, y: 0, width: 100, height: 100))
    }

    private func press(_ view: LoomPlatformView, _ points: [CGPoint], clicks: Int = 1) {
        func event(_ type: LoomInputEvent.EventType, _ p: CGPoint) -> LoomInputEvent {
            LoomInputEvent(type: type, locationInWindow: view.convert(p, to: nil), timestamp: 0, window: view.window, clickCount: clicks)
        }
        view.mouseDown(with: event(.leftMouseDown, points[0]))
        for p in points.dropFirst() { view.mouseDragged(with: event(.leftMouseDragged, p)) }
        view.mouseUp(with: event(.leftMouseUp, points.last!))
    }

    func testCropWithThePointer() async throws {
        var result: (picture: PhotoPicture, edit: PhotoEdit)?
        editors.open(Self.picture()) { result = $0 }
        let editor = try XCTUnwrap(editors.editor), crop = try XCTUnwrap(editor.media("editImage.canvas")?.view as? PhotoCropView)
        crop.setFrameSize(CGSize(width: 408, height: 308))
        XCTAssertEqual(crop.frameOfPicture, CGRect(x: 4, y: 54, width: 400, height: 200))
        press(crop, [CGPoint(x: 4, y: 54), CGPoint(x: 60, y: 80), CGPoint(x: 104, y: 104)])
        XCTAssertEqual(editor.edit.crop, CGRect(x: 0.25, y: 0.25, width: 0.75, height: 0.75))
        press(crop, [CGPoint(x: 200, y: 200), CGPoint(x: 100, y: 200)])
        XCTAssertEqual(editor.edit.crop?.minX ?? -1, 0, accuracy: 0.001)
        editor.undo()
        XCTAssertEqual(editor.edit.crop?.minX ?? -1, 0.25, accuracy: 0.001)
        editor.undo()
        XCTAssertNil(editor.edit.crop)
        editor.redo()
        let top = try XCTUnwrap(modals.top)
        XCTAssertEqual(top.document, "avatar.editimage")
        top.view.handle("rotate")
        top.view.handle("done")
        await settle("the end") { result != nil }
        XCTAssertEqual(result?.edit.kept(CGSize(width: 400, height: 200)).size, CGSize(width: 150, height: 300))
        XCTAssertNil(modals.top)
    }

    private func session() throws -> PaintSession {
        editors.draw(Self.picture(), edit: PhotoEdit()) { _ in }
        let session = try XCTUnwrap(editors.session)
        session.area.setFrameSize(CGSize(width: 400, height: 200))
        return session
    }

    func testStrokesAndUndo() throws {
        let session = try session(), view = try XCTUnwrap(modals.top?.view)
        press(session.area, [CGPoint(x: 50, y: 100), CGPoint(x: 80, y: 100), CGPoint(x: 150, y: 120)])
        XCTAssertEqual(session.paint.strokes.map(\.tool), [.pen])
        XCTAssertEqual(session.paint.strokes.first?.points.first, CGPoint(x: 50, y: 100))
        view.handle("selectTool", [.string("eraser")])
        XCTAssertEqual(session.tool, .eraser)
        press(session.area, [CGPoint(x: 80, y: 90), CGPoint(x: 80, y: 120)])
        XCTAssertEqual(session.paint.strokes.count, 2)
        session.undo()
        session.undo()
        XCTAssertTrue(session.paint.isEmpty)
        XCTAssertFalse(session.hasChanges)
        session.redo()
        XCTAssertEqual(session.paint.strokes.count, 1)
        // The tool is remembered for the next picture.
        XCTAssertEqual(PaintSession(picture: Self.picture(), edit: PhotoEdit(), strings: Strings.shared, scale: 1, settings: editors.settings).tool, .eraser)
    }

    func testShapesMoveTurnAndGrow() throws {
        let session = try session()
        session.add(.rectangle)
        XCTAssertEqual(session.selectedEntity?.center, CGPoint(x: 200, y: 100))
        press(session.area, [CGPoint(x: 200, y: 100), CGPoint(x: 230, y: 90), CGPoint(x: 240, y: 80)])
        XCTAssertEqual(session.selectedEntity?.center, CGPoint(x: 240, y: 80))
        session.undo()
        XCTAssertEqual(session.paint.entities.first?.center, CGPoint(x: 200, y: 100))
        // 200 × 150: its lower right corner pulled 40 out.
        session.select(session.paint.entities[0].id)
        press(session.area, [CGPoint(x: 300, y: 175), CGPoint(x: 340, y: 175)])
        guard case let .shape(shape)? = session.selectedEntity?.content else { return XCTFail() }
        XCTAssertEqual(shape.size, CGSize(width: 240, height: 150))
        XCTAssertEqual(session.selectedEntity?.center, CGPoint(x: 220, y: 100), "the other side stays")
        // A click on the chosen one offers its menu.
        var items: [MenuItem] = []
        session.onMenu = { menu, pick in items = menu; pick(menu.count - 1) }
        press(session.area, [CGPoint(x: 121, y: 60)])
        XCTAssertEqual(items.last?.destructive, true)
        XCTAssertTrue(session.paint.entities.isEmpty)
    }

    func testTextIsTyped() throws {
        let session = try session()
        session.addText()
        func key(_ code: Int, _ text: String = "") {
            session.area.keyDown(with: LoomInputEvent(type: .keyDown, locationInWindow: .zero, timestamp: 0, window: nil, keyCode: UInt16(code), characters: text, charactersIgnoringModifiers: text))
        }
        for c in "Hé👍🏽" { key(0, String(c)) }
        key(51)
        XCTAssertEqual(session.selectedEntity?.text?.string, "Hé", "one key takes a whole emoji")
        key(123)
        key(0, "-")
        XCTAssertEqual(session.selectedEntity?.text?.string, "H-é")
        XCTAssertEqual(modals.key(36), true, "Return breaks the line instead of closing")
        XCTAssertEqual(session.selectedEntity?.text?.string, "H-\né")
        session.finishText(commit: true)
        XCTAssertTrue(session.canUndo)
        session.undo()
        XCTAssertTrue(session.paint.isEmpty)
        // An empty text leaves nothing.
        session.addText()
        session.finishText(commit: true)
        XCTAssertTrue(session.paint.isEmpty)
        XCTAssertFalse(session.canUndo)
    }

    func testTextStandsUprightOnATurnedPicture() throws {
        for steps in 0..<8 {
            var edit = PhotoEdit()
            if steps > 3 { edit.mirror() }
            for _ in 0..<steps % 4 { edit.rotate() }
            let session = PaintSession(picture: Self.picture(), edit: edit, strings: Strings.shared, scale: 1, settings: editors.settings)
            session.addText()
            let entity = try XCTUnwrap(session.selectedEntity), m = entity.transform.matrix.then(session.place)
            XCTAssertEqual([m.a, m.b, m.c, m.d].map { ($0 * 1000).rounded() / 1000 + 0 }, [1, 0, 0, 1], "turn \(steps)")
        }
    }

    func testRowOffersTheEditor() throws {
        let row = try makeView("alkugram.preview.row", LoomLibraries())
        var sent: [String] = []
        row.onEmit = { event, args in sent.append(([event] + args.map(\.text)).joined(separator: " ")) }
        row.runtime.set("kind", .string("media"))
        row.runtime.set("tiles", .list([.record(["id": .string("7"), "x": .num(0), "y": .num(0), "w": .num(300), "h": .num(200), "image": .string(""), "blur": .string(""), "spoiler": .bool(false),
                                                 "video": .bool(false), "badge": .string(""), "title": .string("a"), "detail": .string(""), "removable": .bool(true), "editable": .bool(true), "drawable": .bool(true)])]))
        row.runtime.set("over", .string("7"))
        row.frame = CGRect(x: 0, y: 0, width: 320, height: 212)
        row.updateNow()
        for x in [227, 257, 287] { press(row, [CGPoint(x: x, y: 183)]) }
        XCTAssertEqual(sent, ["tool edit 7", "tool draw 7", "tool remove 7"])
    }

    func testPreviewTakesTheEditedPicture() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("p-\(UUID().uuidString).jpg").path
        let picture = Self.picture()
        var edit = PhotoEdit()
        edit.rotate()
        let source = try XCTUnwrap(SettingsLibrary.square((picture.pixels, picture.width, picture.height), x: 0, y: 0, size: 200))
        try FileManager.default.moveItem(atPath: source, toPath: path)
        defer { try? FileManager.default.removeItem(atPath: path) }
        edit.crop = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        let file = try XCTUnwrap(OutgoingFile(path: path)), sender = PreviewSender(files: [file], asMedia: true, chat: .init(), strings: Strings.shared, scale: 1, windowHeight: 800)
        file.spoiler = true
        sender.onEdit = { old, _, done in done(OutgoingFile.edited(OutgoingFile.editable(old.path)!, from: old.path, edit)!) }
        sender.edit(file.id, paint: false)
        let new = sender.files[0], content = new.content(asMedia: true, large: false)
        XCTAssertEqual(new.source?.path, path)
        XCTAssertEqual(new.source?.edit, edit)
        XCTAssertTrue(new.spoiler)
        XCTAssertEqual(TDSchema.shared?.problems(TDObject("sendMessage", ["chat_id": 1, "input_message_content": content])) ?? [], [])
        let photo = content["photo"] as? [String: Any]
        XCTAssertEqual((photo?["width"] as? Int).map { $0 * 2 }, photo?["height"] as? Int)
        // Undone: the untouched file again.
        XCTAssertEqual(OutgoingFile.edited(picture, from: path, PhotoEdit())?.path, path)
    }
}

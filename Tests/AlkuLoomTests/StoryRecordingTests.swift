import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomPlatform
import TDClient
import XCTest

final class StoryRecordingTests: XCTestCase {
    func testTheCircleLiesOnTheButtonAndTheLockAboveIt() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: FakeTDServer()))
        let controller = RecordingController(account: account, devices: ScriptedCapture(), files: RecordingFiles(folder: folder)), dark = Palette.builtIn("dark")!
        let ui = RecordingUI(controller: controller, strings: Strings.shared, palette: { dark }, scale: 2)
        let recording = StoryRecording(ui: ui, strings: Strings.shared, palette: dark)
        recording.place(over: CGRect(x: 300, y: 780, width: 480, height: 50), window: CGSize(width: 1100, height: 860))
        XCTAssertEqual(ui.centre, CGPoint(x: 755, y: 805))
        XCTAssertEqual(recording.circle, CGRect(x: 695, y: 745, width: 120, height: 120))
        XCTAssertTrue(controller.start(.voice, in: 5, locked: false))
        ui.moved(to: CGPoint(x: 755, y: 755), from: CGPoint(x: 755, y: 805))
        XCTAssertEqual(recording.circle.minY, 695)
        XCTAssertTrue(recording.showsLock)
        // No round buttons and no bar that takes clicks: outside of the circle means to throw away.
        XCTAssertFalse(ui.controls(at: CGPoint(x: 400, y: 805)))
        ui.moved(to: CGPoint(x: 755, y: 680), from: CGPoint(x: 755, y: 805))
        XCTAssertTrue(controller.locked)
        XCTAssertFalse(recording.showsLock)
        XCTAssertNotNil(recording.picture("storyRecording:head"))
        controller.cancel()
        try? FileManager.default.removeItem(at: folder)
    }
}

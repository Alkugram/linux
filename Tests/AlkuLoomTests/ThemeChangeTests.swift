@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// Another theme while the app runs. (A saved theme is also applied after the first views are made, so what kept its first
/// palette stood in the light theme's colours from the start.)
@MainActor
final class ThemeChangeTests: XCTestCase {
    func testTheEmojiPanelFollowsTheTheme() throws {
        let demo = DemoServer(), day = try XCTUnwrap(Palette.builtIn("day")), dark = try XCTUnwrap(Palette.builtIn("monochromeDark"))
        demo.log = { _ in }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("theme-\(UUID().uuidString)")
        let account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        let panel = Entertainment(account: account, strings: Strings(language: "en"), palette: day, directory: folder)
        func state() throws -> (dark: Bool?, red: Double?) {
            guard case let .record(all) = panel.panelState(), case let .record(back)? = all["backing"] else { return (nil, nil) }
            return (all["dark"]?.isTruthy, back["red"]?.asDouble)
        }
        XCTAssertEqual(try state().dark, false)
        panel.setPalette(dark)
        XCTAssertEqual(try state().dark, true)
        XCTAssertEqual(try state().red, dark["background"].r)
    }
}

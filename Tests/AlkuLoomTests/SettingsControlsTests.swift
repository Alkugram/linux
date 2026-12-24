import AlkuTheme
@testable import AlkuLoom
import LoomCore
import LoomUI
import XCTest

final class SettingsControlsTests: XCTestCase {
    func testDocumentsCompile() throws {
        for name in ["alkugram.control.steps", "alkugram.control.color"] {
            XCTAssertNoThrow(try Screens.compile(name, libraries: LoomLibraries([])), name)
        }
    }

    func testColours() throws {
        for hex in ["#ff0000", "#2481cc", "#808080", "#00ff40", "#1a0033"] {
            let (h, s, b) = SettingsControls.hsb(try XCTUnwrap(RGBA(hex)))
            XCTAssertEqual(SettingsControls.rgb(h, s, b), hex)
        }
    }
}

import AlkuTheme
import XCTest

final class PaletteTests: XCTestCase {
    func testDayPaletteMatchesMac() throws {
        let day = try XCTUnwrap(Palette.builtIn("day"))
        XCTAssertFalse(day.isDark)
        XCTAssertEqual(day.accent, RGBA(hex: 0x2481cc))
        // On the Mac a selected row in the day theme is accentSelect with white text.
        XCTAssertEqual(day.loomColors["listSelection"], RGBA(hex: 0x4c91c7))
        XCTAssertEqual(day.loomColors["listSelectionText"], .white)
    }

    func testMonochromeIsGreyAndSubtle() throws {
        let mono = try XCTUnwrap(Palette.builtIn("monochrome"))
        XCTAssertTrue(mono.isMonochrome)
        XCTAssertTrue(mono.hasSubtleListSelection)
        XCTAssertEqual(mono.loomColors["listSelection"], Palette.monochromeGray(0.91))
        XCTAssertEqual(mono.loomColors["listSelectionText"], mono.text)
        for (name, color) in mono.loomColors where !["red", "green", "orange", "purple", "pink", "indigo", "teal", "yellow", "premiumAccent", "premiumViolet", "premiumGradientStart", "premiumGradientEnd", "chartLightBlue", "chartBlue", "chartGreen", "darkenedGreen", "avatarOrange"].contains(name) {
            XCTAssertEqual(color.r, color.g, accuracy: 0.02, name)
            XCTAssertEqual(color.g, color.b, accuracy: 0.02, name)
        }
    }

    func testAllPalettesLoad() {
        for name in ["day", "dayClassic", "nightAccent", "dark", "monochrome", "monochromeDark"] {
            XCTAssertNotNil(Palette.builtIn(name), name)
        }
    }
}

import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import XCTest

final class CustomThemesTests: XCTestCase {
    private func store() -> LocalSettings {
        LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("settings.json"))
    }

    func testAPaletteFileKeepsEveryColour() throws {
        for name in ["dayClassic", "day", "nightAccent", "monochrome", "monochromeDark"] {
            let palette = try XCTUnwrap(Palette.builtIn(name)).named("Quiet = Amber")
            let read = try XCTUnwrap(Palette(exported: palette.exported))
            XCTAssertEqual(read.name, "Quiet = Amber")
            XCTAssertEqual(read.isDark, palette.isDark)
            XCTAssertEqual(read.exported, palette.exported)
        }
    }

    func testAFileOfTheMacIsRead() throws {
        let read = try XCTUnwrap(Palette(exported: "// mine\nname = Mine\nisDark = 1\nparent = nightAccent\ntext = #102030\nborder = 405060:0.5\nlink = nonsense\nbubbleBackground_outgoing = #010203,#040506\n"))
        XCTAssertTrue(read.isDark)
        XCTAssertEqual(read["text"].rgbHex, "#102030")
        XCTAssertEqual(read["border"].a, 0.5, accuracy: 0.01)
        XCTAssertEqual(read["link"], Palette.builtIn("nightAccent")?["link"])
        XCTAssertEqual(read.outgoingBubble.map(\.rgbHex), ["#010203", "#040506"])
        XCTAssertNil(Palette(exported: "text = #102030"))
    }

    func testThemesAreKeptAndRemoved() throws {
        let appearance = AppearanceSettings(store())
        let id = try appearance.custom.add(try XCTUnwrap(Palette.builtIn("nightAccent")).named("Night Coral"))
        XCTAssertEqual(appearance.custom.all.map(\.id), [id])
        XCTAssertEqual(appearance.colors(id)?.name, "Night Coral")
        appearance.settings.set("theme", id)
        appearance.settings.set("autonight.theme", id)
        appearance.replace(id, with: nil)
        XCTAssertEqual(appearance.settings.string("theme"), "nightAccent")
        XCTAssertEqual(appearance.nightTheme, "nightAccent")
        appearance.custom.remove(id)
        XCTAssertTrue(appearance.custom.all.isEmpty)
        // An id is never a path.
        XCTAssertNil(appearance.custom.palette("own:../../settings"))
    }
}

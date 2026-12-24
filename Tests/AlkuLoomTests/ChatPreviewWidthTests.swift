import AlkuTheme
import Foundation
import LoomUI
import LoomUICore
import XCTest
@testable import AlkuLoom

final class ChatPreviewWidthTests: XCTestCase {
    /// The Appearance page asks for the height at widths it only considers; the chat on screen must not take them.
    func testMeasuringANarrowWidthLeavesTheShownChatAlone() throws {
        let previews = ChatPreviews(strings: Strings(language: "en"), scale: 1)
        var scene = ChatPreviews.Scene(palette: try XCTUnwrap(Palette.builtIn("monochromeDark")))
        scene.messages = [("Good morning, is anybody already awake over there?", false, nil), ("Yes", true, nil)]
        previews.scene = { _ in scene }
        let name = "appearance.preview:x", slot = ChatPreviews.Slot(previews, name)
        slot.holder.frame = CGRect(x: 0, y: 0, width: 500, height: 200)
        slot.holder.layout()
        let shown = try XCTUnwrap(slot.shownPreview)
        XCTAssertEqual(shown.history.width, 500)

        let wide = try XCTUnwrap(previews.measure(name, 500)), narrow = try XCTUnwrap(previews.measure(name, 120))
        XCTAssertGreaterThan(narrow.height, wide.height)
        XCTAssertEqual(shown.history.width, 500)
        XCTAssertEqual(try XCTUnwrap(previews.measure(name, 500)).height, wide.height)
    }
}

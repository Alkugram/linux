@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import TDClient
import XCTest

@MainActor
final class CodeColorsTests: XCTestCase {
    private func entity(_ text: String, _ language: String) -> TDObject {
        TDObject("textEntity", ["offset": 0, "length": text.utf16.count, "type": ["@type": "textEntityTypePreCode", "language": language] as [String: Any]])
    }

    func testCodeIsColoredOnceItWasRead() async throws {
        let palette = try XCTUnwrap(Palette.builtIn("day")), code = "let 🙂 = \"a\(UUID().uuidString)\"\nreturn 5"
        var style = MessageText(palette: palette, incoming: true, font: .systemFont(ofSize: 13), copyLabel: "copy")
        XCTAssertEqual(style.pieces(code, entities: [entity(code, "swift")]).count, 1)
        let tones = CodeTones(palette: palette, incoming: true)
        style.codeTones = tones
        XCTAssertEqual(style.pieces(code, entities: [entity(code, "swift")]).count, 1)
        for _ in 0..<300 where style.pieces(code, entities: [entity(code, "swift")]).count == 1 { try await Task.sleep(nanoseconds: 10_000_000) }
        let pieces = style.pieces(code, entities: [entity(code, "swift")])
        XCTAssertEqual(pieces.map(\.text).joined(), code)
        XCTAssertEqual(pieces.first { $0.text == "let" }?.color, tones.blue)
        XCTAssertEqual(pieces.first { $0.text == "return" }?.color, tones.blue)
        XCTAssertEqual(pieces.first { $0.text == "5" }?.color, tones.green)
        XCTAssertEqual(pieces.first { $0.text.contains("🙂") }?.color, palette["monospacedPreBubble_incoming"])
        XCTAssertEqual(Set(pieces.map(\.block?.id)), [0])
    }

    /// generateSyntaxThemeParams: a twentieth lighter in dark themes, 15% darker in light ones; greys where the theme is grey.
    func testTones() throws {
        let day = try XCTUnwrap(Palette.builtIn("day")), mono = try XCTUnwrap(Palette.builtIn("monochromeDark"))
        XCTAssertEqual(CodeTones(palette: day, incoming: true).blue.hex, day["linkBubble_incoming"].darker(0.15).hex)
        let gray = CodeTones(palette: mono, incoming: true)
        XCTAssertEqual(gray.gray.hex, mono["grayTextBubble_incoming"].lighter(0.05).hex)
        for tone in [gray.blue, gray.purple, gray.text, gray.gray] { XCTAssertEqual(tone.r, tone.g, accuracy: 0.001); XCTAssertEqual(tone.g, tone.b, accuracy: 0.001) }
    }
}

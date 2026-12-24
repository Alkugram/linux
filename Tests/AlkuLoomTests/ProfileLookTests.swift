@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
@testable import TDClient
import XCTest

/// A profile's own colours, the gifts round the photo, and the texts of its rows.
@MainActor
final class ProfileLookTests: XCTestCase {
    func testPhoneNumbers() {
        XCTAssertEqual(PhoneNumbers.formatted("88800001234"), "+888 0000 1234")
        XCTAssertEqual(PhoneNumbers.formatted("+88800001234"), "+888 0000 1234")
        XCTAssertEqual(PhoneNumbers.formatted("79000000000"), "+7 900 000-00-00")
        XCTAssertEqual(PhoneNumbers.formatted("12025550123"), "+1 202-555-0123")
        XCTAssertEqual(PhoneNumbers.formatted(""), "")
    }

    func testPlainProfileHasNoLook() throws {
        let day = try XCTUnwrap(Palette.builtIn("day"))
        XCTAssertNil(ProfileLook(TDObject("user", ["profile_accent_color_id": -1]), colors: AccountColors(Store()), base: day))
        XCTAssertNil(ProfileLook(nil, colors: AccountColors(Store()), base: day))
    }

    /// The worn collectible paints the page; its cards stay readable.
    func testWornGiftColoursThePage() throws {
        let day = try XCTUnwrap(Palette.builtIn("day"))
        let user = TDObject("user", ["profile_accent_color_id": -1, "emoji_status": ["@type": "emojiStatus", "type": [
            "@type": "emojiStatusTypeUpgradedGift", "symbol_custom_emoji_id": "77",
            "backdrop_colors": ["@type": "upgradedGiftBackdropColors", "center_color": 0x7A7FE0, "edge_color": 0x3F3F9E, "symbol_color": 0x23236B, "text_color": 0xD6D8FF] as [String: Any],
        ] as [String: Any]] as [String: Any]])
        let look = try XCTUnwrap(ProfileLook(user, colors: AccountColors(Store()), base: day))
        XCTAssertTrue(look.isGift)
        XCTAssertEqual(look.pattern, 77)
        XCTAssertTrue(look.palette.isDark)
        for edge in [0x3F3F9E, 0x101010, 0x20A040] as [UInt32] {
            let card = ProfileLook.card(RGBA(hex: edge))
            XCTAssertGreaterThanOrEqual((ProfileLook.luminance(card.label) + 0.05) / (ProfileLook.luminance(card.fill) + 0.05), 3, "\(edge)")
        }
        // Without colour under the monochrome theme, when it greys the content too (Appearance, off at first).
        Palette.greysContent = true
        defer { Palette.greysContent = false }
        let grey = try XCTUnwrap(ProfileLook(user, colors: AccountColors(Store()), base: XCTUnwrap(Palette.builtIn("monochromeDark"))))
        XCTAssertEqual(grey.edge.r, grey.edge.b, accuracy: 0.001)
    }
}

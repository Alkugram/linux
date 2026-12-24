import AlkuCore
import AlkuTheme
import Foundation
import TDClient
import XCTest
@testable import AlkuLoom

/// The measures and texts taken from Telegram for macOS (branch mac5-design).
final class DesignTests: XCTestCase {
    func testDayFormat() {
        XCTAssertEqual(ChatHistoryLibrary.dayFormat(language: "en", withYear: false), "dd MMMM")
        XCTAssertEqual(ChatHistoryLibrary.dayFormat(language: "ru", withYear: true), "dd MMMM yyyy")
        // Languages that write the month first keep their order.
        XCTAssertTrue(ChatHistoryLibrary.dayFormat(language: "ja", withYear: false).hasPrefix("M"))
    }

    func testEditedIsTranslated() {
        XCTAssertEqual(Strings(language: "ru")("Chat.Message.edited"), "изменено")
        XCTAssertEqual(Strings(language: "ru")("Date.Today"), "Сегодня")
    }
}

final class WallpaperTests: XCTestCase {
    private func background(_ json: [String: Any]) -> ChatBackground? { ChatBackground(TDObject(json)) }

    func testParsesTDLibBackgrounds() {
        let file: [String: Any] = ["@type": "document", "mime_type": "application/x-tgwallpattern", "document": ["@type": "file", "id": 7]]
        let pattern = background(["@type": "background", "id": "5", "document": file, "type": [
            "@type": "backgroundTypePattern", "intensity": 40, "is_inverted": true,
            "fill": ["@type": "backgroundFillFreeformGradient", "colors": [0xff0000, 0x00ff00, 0x0000ff]]]])
        XCTAssertEqual(pattern?.kind, .pattern(intensity: 40, inverted: true))
        XCTAssertEqual(pattern?.colors, [0xff0000, 0x00ff00, 0x0000ff])
        let chat = ChatBackground(chat: TDObject(["@type": "chatBackground", "dark_theme_dimming": 30, "background": [
            "@type": "background", "id": "6", "type": ["@type": "backgroundTypeFill", "fill": ["@type": "backgroundFillGradient", "top_color": 1, "bottom_color": 2, "rotation_angle": 45]]]]))
        XCTAssertEqual(chat?.dimming, 30)
        XCTAssertEqual(chat?.rotation, 45)
        XCTAssertNil(background(["@type": "background", "type": ["@type": "backgroundTypeWallpaper", "is_blurred": false]]), "a picture needs its file")
    }

    func testChatBackgroundComesBeforeTheAccounts() {
        let store = Store()
        func fill(_ color: Int) -> [String: Any] { ["@type": "background", "id": "1", "type": ["@type": "backgroundTypeFill", "fill": ["@type": "backgroundFillSolid", "color": color]]] }
        store.apply(TDObject(["@type": "updateNewChat", "chat": ["@type": "chat", "id": 9, "title": "x"]]))
        store.apply(TDObject(["@type": "updateDefaultBackground", "for_dark_theme": true, "background": fill(3)]))
        XCTAssertEqual(store.background(9, dark: true)?.colors, [3])
        XCTAssertNil(store.background(9, dark: false))
        store.apply(TDObject(["@type": "updateChatBackground", "chat_id": 9, "background": ["@type": "chatBackground", "background": fill(4), "dark_theme_dimming": 0]]))
        XCTAssertEqual(store.background(9, dark: true)?.colors, [4])
    }

    /// The Mac's caption over its light grey wallpaper measures #cebcbd on #fcfcfc: a reddish grey at half strength.
    func testServiceColourOverALightPicture() {
        let color = Wallpaper.deepened(RGBA(0.98, 0.98, 0.98))
        XCTAssertEqual(color.a, 0.5)
        XCTAssertEqual(color.r, 0.637, accuracy: 0.01)
        XCTAssertEqual(color.g, 0.516, accuracy: 0.01)
        XCTAssertEqual(color.g, color.b, accuracy: 0.001)
    }

    func testFillsAndServiceInk() throws {
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let wallpaper = Wallpaper(palette: palette, scale: 1)
        let stock = try XCTUnwrap(wallpaper.pixels(20, 30))
        XCTAssertTrue(wallpaper.set(background(["@type": "background", "id": "1", "type": ["@type": "backgroundTypeFill", "fill": ["@type": "backgroundFillGradient", "top_color": 0xffffff, "bottom_color": 0x000000, "rotation_angle": 0]]]), path: nil))
        let drawn = try XCTUnwrap(wallpaper.pixels(20, 30))
        XCTAssertNotEqual(stock, drawn)
        XCTAssertGreaterThan(drawn[0], 240)
        XCTAssertLessThan(drawn[(29 * 20) * 4], 15)
        XCTAssertFalse(wallpaper.set(wallpaper.background, path: nil))
        // A file that has not come yet keeps the stock wallpaper.
        let picture = background(["@type": "background", "id": "2", "document": ["@type": "document", "mime_type": "image/jpeg", "document": ["@type": "file", "id": 1]], "type": ["@type": "backgroundTypeWallpaper"]])
        XCTAssertTrue(wallpaper.set(picture, path: nil))
        XCTAssertNil(wallpaper.background)
    }
}

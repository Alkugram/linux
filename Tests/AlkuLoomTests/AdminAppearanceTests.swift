@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
@testable import TDClient
import XCTest

/// Appearance of a channel and of a group: what each shows, what the boost level keeps closed and what Apply sends.
@MainActor
final class AdminAppearanceTests: AdminTestCase {
    var settings: SettingsLibrary!

    private func start(_ level: Int) async throws {
        demo = DemoAdmin(account: account, server: server, boostLevel: level)
        for update in DemoSettings.colors() { account.store.apply(update) }
        account.store.apply(TDObject("updateEmojiChatThemes", ["chat_themes": ["🏠", "🌷"].map { name -> [String: Any] in
            let side: [String: Any] = ["@type": "themeSettings", "background": ["@type": "background", "id": "5", "type": ["@type": "backgroundTypeFill", "fill": ["@type": "backgroundFillSolid", "color": 0x336699] as [String: Any]] as [String: Any]] as [String: Any]]
            return ["@type": "emojiChatTheme", "name": name, "light_settings": side, "dark_settings": side]
        }]))
        settings = SettingsLibrary(account: account, avatars: admin.avatars, strings: Strings.shared, settings: LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent("s-\(UUID().uuidString).json")))
        admin.settings = settings
    }

    func testRowsAndLevels() async throws {
        try await start(0)
        let edit = await open(AdminEditPage(admin, channel))
        let row = try XCTUnwrap(edit.sections().flatMap(\.rows).first { $0.id == "appearance" })
        XCTAssertEqual(row.level, Strings.shared.filled("Boost.Badge.LevelPLus", "1"))
        demo.set(channel, group: ["boost_level": 3])
        await wait("the badge goes") { edit.sections().flatMap(\.rows).first { $0.id == "appearance" }?.level == "" }
        demo.setRights(channel, ["postMessages"])
        await wait("no right, no row") { !rows(edit).contains("appearance") }
        XCTAssertGreaterThan(BoostBadge.width("Level 1+"), 40)
    }

    func testABelowLevelChannelGetsTheBoostWindow() async throws {
        try await start(2)
        let page = await open(AdminAppearancePage(admin, channel))
        await wait("levels") { page.levels.status == 8 }
        XCTAssertNotEqual(field(page, "data", "statusBadge"), .string(""))
        page.edit { $0.status = "5" }
        XCTAssertEqual(page.missing(try XCTUnwrap(page.draft))?.kind, "emojiStatus")
        page.view?.handle("done", [])
        await wait("the boost window") { modals.isOpen }
        XCTAssertEqual(server.requests("setChatEmojiStatus").count, 0)
        page.edit { $0 = page.saved; $0.wallpaper = .theme("🏠") }
        XCTAssertEqual(page.missing(try XCTUnwrap(page.draft))?.level, 9)
        page.edit { $0.wallpaper = .file("/tmp/a.jpg", blurred: false) }
        XCTAssertEqual(page.missing(try XCTUnwrap(page.draft))?.level, 10)
        page.edit { $0.wallpaper = .none }
        XCTAssertNil(page.missing(try XCTUnwrap(page.draft)), "taking away needs no level")
    }

    func testAChannelTakesAll() async throws {
        try await start(10)
        let page = await open(AdminAppearancePage(admin, channel))
        await wait("levels") { page.levels.custom == 10 }
        XCTAssertEqual(field(page, "data", "statusBadge"), .string(""))
        page.edit { $0.name = 3; $0.nameIcon = "11"; $0.profile = 5; $0.profileIcon = "12"; $0.status = "13"; $0.wallpaper = .theme("🌷") }
        page.view?.handle("done", [])
        await wait("all sent") { server.requests("setChatBackground").count == 1 }
        XCTAssertEqual(try last("setChatAccentColor").int("accent_color_id"), 3)
        XCTAssertEqual(try last("setChatProfileAccentColor").string("profile_background_custom_emoji_id"), "12")
        XCTAssertEqual(try last("setChatEmojiStatus").object("emoji_status")?.object("type")?.string("custom_emoji_id"), "13")
        XCTAssertEqual(try last("setChatBackground").object("type")?.string("theme_name"), "🌷")
        XCTAssertEqual(server.requests("setSupergroupCustomEmojiStickerSet").count, 0)
        await wait("saved") { page.saved.wallpaper == .theme("🌷") && page.draft == nil }
        XCTAssertNotNil(settings.ownWallpaper(channel), "a theme's wallpaper is drawn")
        page.edit { $0.wallpaper = .none; $0.status = nil; $0.profile = -1 }
        page.view?.handle("done", [])
        await wait("taken away") { server.requests("deleteChatBackground").count == 1 }
        XCTAssertNil(try last("setChatEmojiStatus").object("emoji_status"))
    }

    func testWallpaperTilesAndAGroupsPack() async throws {
        try await start(10)
        let page = await open(AdminAppearancePage(admin, group))
        await wait("levels") { page.levels.custom == 10 }
        XCTAssertEqual(field(page, "data", "source"), .string("group"))
        page.view?.handle("tap", [.string("wallpaper")])
        let tiles = AdminWallpapersPage(admin, group, settings, chosen: .theme("🏠"), level: 10, needed: 10)
        XCTAssertEqual(tiles.choice("theme-🌷"), .theme("🌷"))
        XCTAssertEqual(tiles.choice("none"), AdminAppearancePage.Backdrop.none)
        XCTAssertNil(tiles.choice("imported"))
        page.edit { $0.pack = "88" }
        page.view?.handle("done", [])
        await wait("the pack is set") { server.requests("setSupergroupCustomEmojiStickerSet").count == 1 }
        XCTAssertEqual(try last("setSupergroupCustomEmojiStickerSet").string("custom_emoji_sticker_set_id"), "88")
    }
}

@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

final class WallpaperGalleryTests: SecurityTestCase {
    var answers: DemoSettings!

    override func setUp() async throws {
        try await super.setUp()
        answers = DemoSettings(server, account: account)
        answers.begin()
        account.onRawUpdate = { [unowned self] in settings.take($0) }
    }

    private func gallery(chat: Int64? = nil) async throws -> [String: [String: Value]] {
        settings.openWallpapers(chat: chat)
        await settle("gallery") { settings.wallpapers.loaded }
        return tiles()
    }

    private func tiles() -> [String: [String: Value]] {
        guard case let .record(state) = settings.wallpaperItems(), let items = state["items"]?.asList else { return [:] }
        var found: [String: [String: Value]] = [:]
        for case let .record(item) in items {
            found[item["id"]?.asString ?? ""] = ["selected": item["selected"] ?? .null, "kind": item["kind"] ?? .null]
        }
        return found
    }

    private var draft: SettingsLibrary.WallpaperDraft? { settings.wallpapers.draft }

    func testACloudWallpaperIsSetForAllChats() async throws {
        let shown = try await gallery()
        XCTAssertEqual(shown["builtin"]?["selected"]?.isTruthy, true)
        XCTAssertEqual(shown["cloud-61"]?["kind"]?.asString, "photo")
        settings.perform("wallpaperPicker.preview", [.string("cloud-62")])
        XCTAssertEqual(modals.top?.document, "wallpaper.preview")
        settings.perform("wallpaperPreview.setIntensity", [.double(70)])
        settings.perform("wallpaperPreview.selectColor", [.int(0)])
        settings.perform("wallpaperPreview.setColor", [.string("#102030")])
        settings.perform("wallpaperPreview.apply")
        await settle("set") { account.store.defaultBackgrounds[false] != nil }
        let sent = try XCTUnwrap(server.requests("setDefaultBackground").last)
        XCTAssertEqual(sent.object("background")?.int("background_id"), 62)
        XCTAssertEqual(sent.object("type")?.int("intensity"), 70)
        XCTAssertEqual((sent.object("type")?.object("fill")?["colors"] as? [Any])?.first as? Int, 0x102030)
        XCTAssertEqual(settings.defaultWallpaper(dark: false).background?.id, 62)
        XCTAssertEqual(settings.defaultWallpaper(dark: true).background?.kind, .fill, "the dark theme keeps its own: the plain colour")
        XCTAssertEqual(settings.defaultWallpaper(theme: "day").background?.kind, .fill, "and so do the other light ones")
        XCTAssertEqual(tiles()["selection"]?["selected"]?.isTruthy, true)
        XCTAssertNil(tiles()["cloud-62"], "not shown twice")
    }

    /// The preview has the monitor's shape, as the wallpaper will have on it.
    func testThePreviewFollowsTheMonitor() async throws {
        let wide = CGSize(width: 2560, height: 1440), upright = CGSize(width: 1080, height: 1920)
        XCTAssertEqual(WallpaperDimensions.screen(wide), CGSize(width: 1920, height: 1080))
        XCTAssertEqual(WallpaperDimensions.screen(upright), CGSize(width: 1080, height: 1920))
        XCTAssertEqual(WallpaperDimensions.screen(CGSize(width: 5120, height: 1000)), CGSize(width: 1920, height: 800), "not flatter than 2.4")
        XCTAssertEqual(WallpaperDimensions.screen(nil), CGSize(width: 1920, height: 1200))
        let chat = CGSize(width: 800, height: 500), window = CGSize(width: 1100, height: 800)
        XCTAssertEqual(WallpaperDimensions.preview(chat: chat, window: window, screen: wide), CGSize(width: 800, height: 450))
        XCTAssertEqual(WallpaperDimensions.preview(chat: chat, window: window, screen: upright), CGSize(width: 281, height: 500))
        XCTAssertEqual(WallpaperDimensions.preview(chat: chat, window: window, screen: wide, picture: CGSize(width: 4000, height: 1000)), CGSize(width: 1000, height: 500))
        XCTAssertEqual(WallpaperDimensions.preview(chat: chat, window: window, screen: wide, picture: CGSize(width: 1000, height: 1000)), CGSize(width: 800, height: 450))
        settings.wallpaperArea = { (chat, wide) }
        _ = try await gallery()
        settings.perform("wallpaperPicker.preview", [.string("cloud-62")])
        let size = try XCTUnwrap(draft?.size)
        XCTAssertEqual(size.width / size.height, 16.0 / 9, accuracy: 0.02)
        XCTAssertEqual(modals.top?.width, size.width)
        XCTAssertEqual(settings.wallpaperImage("wpDraw:0", scale: 1).map { CGSize(width: $0.width, height: $0.height) }, size)
    }

    func testColoursAreAddedTurnedAndRemoved() async throws {
        _ = try await gallery()
        settings.perform("wallpaperPicker.preview", [.string("cloud-65")])
        settings.perform("wallpaperPreview.addColor")
        XCTAssertEqual(draft?.shown.colors, [0xf3e4c8, 0xf3e4c8])
        settings.perform("wallpaperPreview.rotate")
        XCTAssertEqual(draft?.shown.rotation, 45)
        for _ in 0..<4 { settings.perform("wallpaperPreview.addColor") }
        XCTAssertEqual(draft?.shown.colors.count, 4)
        settings.perform("wallpaperPreview.openPattern")
        XCTAssertEqual(draft?.isPattern, true)
        settings.perform("wallpaperPreview.selectPattern", [.string("none")])
        XCTAssertEqual(draft?.shown.kind, .fill)
        for _ in 0..<5 { settings.perform("wallpaperPreview.removeColor") }
        XCTAssertEqual(draft?.shown.colors.count, 1)
        settings.perform("wallpaperPreview.apply")
        await settle("set") { account.store.defaultBackgrounds[false] != nil }
        XCTAssertEqual(server.requests("setDefaultBackground").last?.object("type")?.object("fill")?.type, "backgroundFillSolid")
    }

    /// As on the Mac, a picture of one's own is kept on this device and never uploaded.
    func testOnesOwnPictureStaysHere() async throws {
        let own = FileManager.default.temporaryDirectory.appendingPathComponent("own-\(UUID().uuidString).png")
        try FileManager.default.copyItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-demo-wallpaper.png"), to: own)
        settings.pickPicture = { $0(own.path) }
        _ = try await gallery()
        _ = modals.top?.view.handle("primary")
        await settle("preview") { draft != nil }
        settings.perform("wallpaperPreview.toggleBlur")
        settings.perform("wallpaperPreview.apply")
        XCTAssertEqual(server.requests("setDefaultBackground").count, 0)
        let kept = settings.defaultWallpaper(dark: false)
        XCTAssertEqual(kept.background?.kind, .image(blurred: true))
        let path = try XCTUnwrap(kept.path)
        try FileManager.default.removeItem(at: own)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "a copy, not the file chosen")
        // Read again, as after a restart.
        settings.settings = LocalSettings(url: settings.settings.url)
        XCTAssertEqual(settings.defaultWallpaper(dark: false).path, path)
        // The stock wallpaper replaces it without a request: TDLib has none set.
        settings.perform("wallpaperPicker.apply", [.string("builtin")])
        XCTAssertNil(settings.defaultWallpaper(dark: false).background)
        settings.perform("wallpaperPicker.apply", [.string("default")])
        XCTAssertEqual(settings.defaultWallpaper(dark: false).background?.kind, .fill)
    }

    /// Every theme brings a wallpaper of its own, and keeps the one chosen for it.
    func testEachThemeKeepsItsOwn() async throws {
        XCTAssertNil(settings.defaultWallpaper(theme: "dayClassic").background, "Classic has the stock pattern")
        for theme in ["day", "nightAccent", "monochrome", "monochromeDark"] {
            let plain = try XCTUnwrap(settings.defaultWallpaper(theme: theme).background)
            XCTAssertEqual(plain.colors, [SettingsLibrary.rgb(Palette.builtIn(theme)!["listBackground"])], theme)
        }
        settings.show(theme: "monochromeDark")
        _ = try await gallery()
        settings.perform("wallpaperPicker.preview", [.string("cloud-63")])
        settings.perform("wallpaperPreview.apply")
        await settle("set") { settings.defaultWallpaper(theme: "monochromeDark").background?.kind == .pattern(intensity: 50, inverted: false) }
        settings.show(theme: "dayClassic")
        XCTAssertNil(settings.defaultWallpaper(dark: false).background)
        // After a restart the file is asked for by the wallpaper's name.
        settings.settings = LocalSettings(url: settings.settings.url)
        settings.wallpapers = .init()
        settings.show(theme: "monochromeDark")
        var told = 0
        settings.onWallpaper = { told += 1 }
        _ = settings.defaultWallpaper(dark: true)
        await settle("found") { settings.defaultWallpaper(theme: "monochromeDark").background?.file != nil }
        XCTAssertEqual(settings.defaultWallpaper(dark: true).background?.colors.count, 4)
    }

    /// What was chosen before themes had their own is still shown by all light themes.
    func testAnOlderChoiceStays() throws {
        settings.settings.set("wallpaper.light", "plain")
        XCTAssertEqual(settings.defaultWallpaper(theme: "dayClassic").background?.kind, .fill)
        settings.setWallpaper(["kind": "stock"], theme: "day")
        XCTAssertNil(settings.defaultWallpaper(theme: "day").background)
        XCTAssertEqual(settings.defaultWallpaper(theme: "dayClassic").background?.kind, .fill)
    }

    func testARefusalKeepsTheOldOne() async throws {
        _ = try await gallery()
        server.fail("setDefaultBackground", "BACKGROUND_INVALID")
        settings.perform("wallpaperPicker.preview", [.string("cloud-61")])
        settings.perform("wallpaperPreview.apply")
        await settle("asked") { !server.requests("setDefaultBackground").isEmpty }
        await settle()
        XCTAssertEqual(tiles()["builtin"]?["selected"]?.isTruthy, true)
        server.fail("removeInstalledBackground", "NOPE")
        settings.perform("wallpaperPicker.delete", [.string("cloud-61")])
        XCTAssertNil(tiles()["cloud-61"])
        await settle("back") { tiles()["cloud-61"] != nil }
    }

    func testOneChat() async throws {
        let chat = try XCTUnwrap(account.store.chats.values.first { $0.raw.object("type")?.type == "chatTypePrivate" }?.id)
        let shown = try await gallery(chat: chat)
        XCTAssertNil(shown["builtin"])
        settings.perform("wallpaperPicker.preview", [.string("cloud-61")])
        settings.perform("wallpaperPreview.toggleForBoth") // needs Premium: only for oneself
        settings.perform("wallpaperPreview.apply")
        await settle("set") { settings.ownWallpaper(chat) != nil }
        let sent = try XCTUnwrap(server.requests("setChatBackground").last)
        XCTAssertEqual(sent.int("chat_id"), chat)
        XCTAssertTrue(sent.bool("only_for_self"))
        XCTAssertNil(settings.defaultWallpaper(dark: false).background)
        XCTAssertEqual(settings.wallpaper(chat: chat, dark: false).background?.id, 61)
        settings.wallpapers.chat = chat
        settings.perform("wallpaperPicker.apply", [.string("default")])
        await settle("removed") { settings.ownWallpaper(chat) == nil }
    }

    func testEveryBuiltInPaletteIsFoundByItsOwnName() {
        for name in ["day", "dayClassic", "nightAccent", "dark", "monochrome", "monochromeDark"] { XCTAssertEqual(Palette.builtIn(name)?.name, name) }
    }
}

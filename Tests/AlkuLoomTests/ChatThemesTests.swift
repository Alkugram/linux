@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import LoomCore
import LoomPlatform
import LoomUI
import TDClient
import XCTest

final class ChatThemesTests: SecurityTestCase {
    var answers: DemoSettings!
    var themes: ChatThemes!
    var ui: SettingsUILibrary!
    let chat: Int64 = 2001

    override func setUp() async throws {
        try await super.setUp()
        answers = DemoSettings(server, account: account)
        answers.begin()
        account.onRawUpdate = { [unowned self] in settings.take($0) }
        themes = ChatThemes(account: account, settings: settings, modals: modals, strings: Strings.shared, scale: 1)
    }

    private func picker() async throws -> LoomView {
        themes.open(chat)
        let libraries = Screens.declarations(["ui", "motion", "chatThemeSelector"])
        ui = SettingsUILibrary()
        modals.connect(ui)
        ui.onDone = { [unowned self] _ in themes.close() }
        ui.install(into: libraries)
        themes.install(into: libraries)
        let view = try makeView("chat.themeSelector", libraries)
        view.handle("appear")
        await settle("themes") { view.runtime.value(of: "ready")?.isTruthy == true && themes.catalog().text.contains("emoji:💜") }
        return view
    }

    func testATriedThemeIsDrawnAndThenKept() async throws {
        let view = try await picker()
        XCTAssertNil(themes.look(chat))
        _ = view.handle("select", [.string("emoji:💜")])
        await settle("tried") { themes.look(chat) != nil }
        XCTAssertEqual(themes.look(chat)?.palette.accent.rgbHex, "#8b5cf6")
        XCTAssertEqual(themes.look(chat)?.palette.outgoingBubble.count, 2)
        XCTAssertNil(themes.look(2002), "other chats keep the app's look")
        XCTAssertEqual(server.requests("setChatTheme").count, 0)
        _ = view.handle("apply")
        await settle("sent") { server.requests("setChatTheme").count == 1 && !themes.isOpen }
        XCTAssertEqual(server.requests("setChatTheme")[0].object("theme")?.string("name"), "💜")
        XCTAssertNotNil(themes.look(chat)?.background)
    }

    func testClosingDropsWhatWasTried() async throws {
        let view = try await picker()
        _ = view.handle("select", [.string("emoji:🏠")])
        await settle("tried") { themes.look(chat) != nil }
        _ = view.handle("cancel")
        await settle("closed") { !themes.isOpen }
        XCTAssertNil(themes.look(chat))
    }

    func testARefusalBringsTheOldThemeBack() async throws {
        let view = try await picker()
        server.fail("setChatTheme", "CHAT_ADMIN_REQUIRED")
        _ = view.handle("select", [.string("emoji:🏠")])
        await settle("tried") { themes.look(chat) != nil }
        _ = view.handle("apply")
        await settle("back") { !themes.isOpen && themes.look(chat) == nil }
    }

    /// A gift's theme lives in one chat: moving it is asked first.
    func testAGiftUsedElsewhereIsAskedAbout() async throws {
        let view = try await picker()
        _ = view.handle("select", [.string("gift:SnowGlobe-12")])
        await settle("tried") { themes.look(chat) != nil }
        _ = view.handle("apply")
        await settle("asked") { modals.isOpen }
        XCTAssertEqual(server.requests("setChatTheme").count, 0)
        await answer("ok")
        await settle("sent") { server.requests("setChatTheme").count == 1 }
        XCTAssertEqual(server.requests("setChatTheme")[0].object("theme")?.type, "inputChatThemeGift")
    }
}

@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// The bot connected to the account, and its bar over a chat.
@MainActor
final class BusinessBotTests: BusinessTestCase {
    private func page(connected: Bool = false) async throws -> LoomView {
        if connected { demo.installBusiness(chat: true, bot: true) }
        let page = try open("business.chatbot")
        await ready(page, "cfg")
        return page
    }

    private func find(_ query: String, _ page: LoomView) async -> [Value] {
        page.runtime.set("username", .string(query))
        page.updateNow()
        await wait("found") { value(page, "search.loading") == .bool(false) }
        return value(page, "search.bots").asList ?? []
    }

    func testChoosingABotSavesItsChatsAndRights() async throws {
        let page = try await page()
        XCTAssertEqual(value(page, "cfg.bot"), .null)
        let found = await find("https://t.me/loom_assistant_bot", page)
        XCTAssertEqual(server.requests("searchPublicChats").last?.string("query"), "loom_assistant_bot")
        page.handle("addBot", [try XCTUnwrap(found.first)])
        page.handle("access", [.string("selected")])
        page.handle("includePicked", [BusinessLibrary.packed([Int64.min + 2, 2001])])
        page.handle("excludePicked", [BusinessLibrary.packed([2003])])
        page.handle("right", [.string("mark")])
        page.handle("right", [.string("stories")])
        XCTAssertTrue(server.requests("setBusinessConnectedBot").isEmpty, "only Done sends")
        page.handle("done", [])
        await wait("saved") { !self.server.requests("setBusinessConnectedBot").isEmpty }
        let bot = try XCTUnwrap(server.requests("setBusinessConnectedBot").first?.object("bot")), rights = bot.object("rights"), chats = bot.object("recipients")
        XCTAssertEqual(bot.int("bot_user_id"), DemoBusiness.assistant)
        XCTAssertEqual(rights?.bool("can_reply"), true)
        XCTAssertEqual(rights?.bool("can_read_messages"), false, "the box is kept")
        XCTAssertEqual(rights?.bool("can_manage_stories"), true)
        XCTAssertEqual(rights?.bool("can_transfer_stars"), false)
        XCTAssertEqual(chats?.bool("exclude_selected"), false)
        XCTAssertEqual(chats?.bool("select_new_chats"), true)
        XCTAssertEqual(chats?.ints("chat_ids"), [2001])
        XCTAssertEqual(chats?.ints("excluded_chat_ids"), [2003])
    }

    func testABotWithoutBusinessIsNotTaken() async throws {
        let page = try await page()
        let found = await find("@weather", page)
        page.handle("addBot", [try XCTUnwrap(found.first)])
        XCTAssertEqual(value(page, "cfg.bot"), .null)
        XCTAssertEqual(value(page, "changed"), .bool(false))
    }

    func testDangerousRightsAskFirst() async throws {
        let page = try await page(connected: true)
        page.handle("right", [.string("transferStars")])
        XCTAssertFalse((value(page, "cfg.rights").asList ?? []).contains(.string("transferStars")))
        page.handle("rightConfirmed", [])
        XCTAssertTrue((value(page, "cfg.rights").asList ?? []).contains(.string("transferStars")))
    }

    func testAConnectedBotIsShownAsSavedAndRemoved() async throws {
        let page = try await page(connected: true)
        XCTAssertEqual(value(page, "cfg.access"), .string("selected"))
        XCTAssertEqual(value(page, "cfg.exclude"), BusinessLibrary.packed([2003]))
        XCTAssertEqual(value(page, "cfg.rights"), .list([.string("reply"), .string("mark"), .string("bio")]))
        page.handle("edited", [])
        XCTAssertEqual(value(page, "changed"), .bool(false), "nothing to save yet")
        page.handle("removeBot", [])
        page.handle("done", [])
        await wait("removed") { !self.server.requests("deleteBusinessConnectedBot").isEmpty }
        XCTAssertEqual(server.requests("deleteBusinessConnectedBot").first?.int("bot_user_id"), DemoBusiness.assistant)
        XCTAssertTrue(server.requests("setBusinessConnectedBot").isEmpty)
    }

    /// An error is not "no bot": Done would replace the one the page does not know of.
    func testAFailureKeepsThePageClosed() async throws {
        server.fail("getBusinessConnectedBot", "Internal")
        let page = try open("business.chatbot")
        await wait("asked") { !self.server.requests("getBusinessConnectedBot").isEmpty }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(value(page, "cfg.ready").isTruthy)
    }

    func testTheBarOverAManagedChat() throws {
        account.setRunMode(shot: false, demo: false)
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let pane = ChatPaneLibrary(account: account, avatars: Avatars(account: account, palette: palette, scale: 1), strings: Strings(language: "en"))
        pane.show(2005)
        XCTAssertNil(pane.botBar)
        func bar(_ paused: Bool, _ reply: Bool) {
            account.store.apply(TDObject("updateChatBusinessBotManageBar", ["chat_id": 2005, "business_bot_manage_bar": ["@type": "businessBotManageBar", "bot_user_id": DemoBusiness.assistant, "manage_url": "https://t.me/x", "is_bot_paused": paused, "can_bot_reply": reply] as [String: Any]]))
        }
        func shown(_ field: String) -> Value? { if case let .record(fields)? = pane.panelFields()["bot"] { return fields[field] } else { return nil } }
        bar(false, true)
        XCTAssertEqual(shown("status"), .string("bot manages this chat"))
        XCTAssertEqual(shown("stop"), .string("STOP"))
        XCTAssertEqual(pane.panelLayout()?.slots.contains("bot"), true)
        bar(true, true)
        XCTAssertEqual(shown("status"), .string("bot paused"))
        XCTAssertEqual(shown("stop"), .string("START"))
        bar(false, false)
        XCTAssertEqual(shown("showStop"), .bool(false))
        account.store.apply(TDObject("updateChatBusinessBotManageBar", ["chat_id": 2005]))
        XCTAssertNil(pane.botBar)
    }
}

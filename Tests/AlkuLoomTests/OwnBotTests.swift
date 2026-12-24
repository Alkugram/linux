@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
@testable import TDClient
import XCTest

/// The Edit page of a bot the account owns, its usernames and previews.
@MainActor
final class OwnBotTests: AdminTestCase {
    private let bot = DemoAdmin.ownBot

    func testOnlyAnOwnBot() {
        XCTAssertTrue(account.ownsBot(bot))
        XCTAssertFalse(account.ownsBot(DemoBots.bot))
        XCTAssertFalse(account.ownsBot(2001))
        admin.editBot(DemoBots.bot)
        XCTAssertTrue(admin.pages.isEmpty)
    }

    func testOnlyWhatChangedIsSent() async throws {
        let page = await open(AdminBotPage(admin, bot))
        XCTAssertEqual(field(page, "data", "name"), .string("Kitchen Timer"))
        XCTAssertEqual(page.view?.runtime.value(of: "name"), .string("Kitchen Timer"))
        page.view?.runtime.set("about", .string("Never burns the rice"))
        page.view?.handle("done")
        await wait("saved") { !server.requests("setBotInfoShortDescription").isEmpty && field(page, "data", "about") == .string("Never burns the rice") }
        XCTAssertEqual(try last("setBotInfoShortDescription").string("language_code"), "")
        XCTAssertTrue(server.requests("setBotName").isEmpty)
        XCTAssertTrue(server.requests("setBotInfoDescription").isEmpty)

        server.fail("setBotName", "BOT_TITLE_INVALID")
        page.view?.runtime.set("name", .string("Other"))
        page.view?.handle("done")
        await wait("says why") { modals.isOpen }
        XCTAssertEqual(field(page, "data", "name"), .string("Kitchen Timer"))
        XCTAssertEqual(page.view?.runtime.value(of: "name"), .string("Other"), "what was typed stays")
        XCTAssertTrue(server.requests("getManagedBotToken").isEmpty)
    }

    func testPhotoAndBotFather() async throws {
        let page = await open(AdminBotPage(admin, bot))
        var items: [MenuItem] = [], pick: ((String) -> Void)?, opened = ""
        admin.onMenu = { items = $0; pick = $1 }
        admin.onPickPhoto = { $1(PhotoFile(path: "/tmp/photo.png")) }
        admin.onOpenLink = { opened = $0 }
        page.open(row: "photo")
        XCTAssertFalse(items.contains { $0.id == "remove" })
        pick?("choose")
        await wait("the photo") { account.store.users[bot]?.raw.object("profile_photo") != nil }
        XCTAssertEqual(try last("setBotProfilePhoto").object("photo")?.type, "inputChatPhotoStatic")
        page.open(row: "photo")
        pick?("remove")
        await answer(true, nothingSent: ["none"])
        await wait("no photo") { account.store.users[bot]?.raw.object("profile_photo") == nil }
        await wait("BotFather's rows") { field(page, "data", "father")?.asList?.count == 3 }
        page.open(row: "commands")
        await wait("the link") { opened == "https://t.me/botfather?start=kitchentimerbot-commands" }
        XCTAssertTrue(server.requests("sendBotStartMessage").isEmpty)
    }

    func testUsernames() async throws {
        let page = AdminBotUsernamesPage(admin, bot)
        admin.push(page)
        func names() -> [String] { (page.view?.runtime.value(of: "items")?.asList ?? []).map { if case let .record(item) = $0 { return item["username"]?.text ?? "" } else { return "" } } }
        XCTAssertEqual(names(), ["kitchentimerbot", "pasta_bot", "egg_timer_bot"])
        page.view?.handle("reordered", [.int(0), .int(1)])
        await wait("the order") { !server.requests("reorderBotActiveUsernames").isEmpty }
        XCTAssertEqual(try last("reorderBotActiveUsernames").strings("usernames"), ["pasta_bot", "kitchentimerbot"])
        server.fail("toggleBotUsernameIsActive", "USERNAMES_ACTIVE_TOO_MUCH")
        let before = page.view?.runtime.value(of: "items")
        page.view?.handle("toggle", [.string("egg_timer_bot"), .bool(false)])
        page.view?.handle("toggleConfirmed")
        await wait("it was tried") { !server.requests("toggleBotUsernameIsActive").isEmpty }
        await wait("and taken back") { page.view?.runtime.value(of: "items") == before }
        XCTAssertEqual(try last("toggleBotUsernameIsActive").bool("is_active"), true)
    }

    func testPreviews() async throws {
        let page = await open(AdminBotPreviewsPage(admin, bot, over: nil))
        func ids() -> [String] { (field(page, "data", "items")?.asList ?? []).map { if case let .record(item) = $0 { return item["id"]?.text ?? "" } else { return "" } } }
        let first = ids()
        XCTAssertEqual(first.count, 3)
        page.view?.handle("reordered", [.int(0), .int(2)])
        await wait("the order") { ids() == [first[1], first[2], first[0]] && field(page, "data", "busy") == .bool(false) }
        XCTAssertEqual(try last("reorderBotMediaPreviews").ids("file_ids").map(String.init), ids())

        admin.onPickPreview = { $0(StoryDraft(media: .init(photo: "/tmp/preview.jpg"), caption: "", period: 24)) }
        page.open(row: "add")
        await wait("added") { ids().count == 4 }
        XCTAssertEqual(try last("addBotMediaPreview").object("content")?.type, "inputStoryContentPhoto")

        var pick: ((String) -> Void)?
        admin.onMenu = { pick = $1 }
        let kept = ids()
        page.open(row: kept[1])
        pick?("replace")
        await wait("replaced") { !server.requests("editBotMediaPreview").isEmpty && ids() != kept }
        XCTAssertEqual(try last("editBotMediaPreview").int("file_id").map(String.init), kept[1])
        page.open(row: kept[0])
        pick?("delete")
        await answer(false, nothingSent: ["deleteBotMediaPreviews"])
        page.open(row: kept[0])
        pick?("delete")
        await answer(true, nothingSent: ["deleteBotMediaPreviews"])
        await wait("deleted") { ids().count == 3 && !ids().contains(kept[0]) }
        XCTAssertEqual(try last("deleteBotMediaPreviews").ids("file_ids").map(String.init), [kept[0]])
    }
}

@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// Links to chat, and that their text goes nowhere else.
@MainActor
final class BusinessLinkTests: BusinessTestCase {
    private static let first = "https://t.me/m/AbCdEf12345"
    private var pane: ChatPaneLibrary!
    private var opened: [Int64] = [], saved: [(link: String, failed: FormattedText?)] = []

    override func setUp() async throws {
        try await super.setUp()
        account.setRunMode(shot: false, demo: false)
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        pane = ChatPaneLibrary(account: account, avatars: Avatars(account: account, palette: palette, scale: 1), strings: Strings(language: "en"))
        opened = []
        saved = []
        business.openRoom = { [weak self] in self?.opened.append($0) }
        business.onLinkSaved = { [weak self] in self?.saved.append(($0, $1)) }
    }

    private func list() async throws -> LoomView {
        let page = try open("business.links")
        await ready(page, "links")
        return page
    }

    /// Opens a link's room as RoomHost does.
    private func enter(_ link: String) async -> Int64 {
        business.open(link: link)
        await wait("open") { !self.opened.isEmpty }
        let room = opened.removeLast()
        account.replies.enter(room)
        pane.show(room)
        pane.field.set(business.link(link)?.text ?? FormattedText())
        server.reset()
        return room
    }

    func testTheListShowsClicksAndText() async throws {
        let page = try await list()
        guard case let .list(items) = value(page, "links.items"), case let .record(link)? = items.first else { return XCTFail("no links") }
        XCTAssertEqual(link["clicks"], .int(128))
        XCTAssertEqual(link["name"], .string("Website"))
        XCTAssertEqual(value(page, "links.limit"), .int(5))
    }

    func testCreatingOpensTheNewLinkUntilTheLimit() async throws {
        let page = try await list()
        page.handle("open", [.string("add")])
        await wait("opened") { self.opened.count == 1 }
        guard case .link? = account.replies.target(opened.first) else { return XCTFail("no link's room") }
        for _ in 0..<2 { page.handle("open", [.string("add")]); await wait("made") { !value(page, "creating").isTruthy } }
        XCTAssertEqual(business.links.count, 5)
        var answer: [String] = []
        let sent = try await account.client.requestAnyway("createBusinessChatLink", ["link_info": ["@type": "inputBusinessChatLink", "title": ""] as [String: Any]])
        answer.append(sent.string("message") ?? "")
        XCTAssertEqual(answer, ["CHATLINKS_TOO_MUCH"])
    }

    func testSendingSavesTheFormattedText() async throws {
        _ = try await list()
        _ = await enter(Self.first)
        pane.field.set(FormattedText("Good day", entities: [TDObject("textEntity", ["offset": 0, "length": 4, "type": ["@type": "textEntityTypeItalic"]])]))
        XCTAssertTrue(pane.submit())
        await wait("saved") { self.saved.count == 1 }
        XCTAssertNil(saved.first?.failed)
        XCTAssertEqual(server.requests.map(\.type), ["editBusinessChatLink"])
        let info = server.requests("editBusinessChatLink").first?.object("link_info")
        XCTAssertEqual(info?.string("title"), "Website", "the name stays")
        XCTAssertEqual(info?.object("text")?.objects("entities").first?.object("type")?.type, "textEntityTypeItalic")
        XCTAssertEqual(business.link(Self.first)?.text.text, "Good day")
    }

    func testALongTextIsNotCutInParts() async throws {
        account.store.apply(TDObject("updateOption", ["name": "message_text_length_max", "value": ["@type": "optionValueInteger", "value": "10"]]))
        _ = try await list()
        _ = await enter(Self.first)
        pane.field.set("one two three four five six")
        XCTAssertTrue(pane.submit())
        await wait("saved") { self.saved.count == 1 }
        XCTAssertEqual(server.requests("editBusinessChatLink").count, 1)
    }

    func testARefusedTextComesBack() async throws {
        _ = try await list()
        _ = await enter(Self.first)
        server.fail("editBusinessChatLink", "MESSAGE_TOO_LONG")
        pane.field.set("lost?")
        XCTAssertTrue(pane.submit())
        await wait("answered") { self.saved.count == 1 }
        XCTAssertEqual(saved.first?.failed?.text, "lost?")
        XCTAssertEqual(business.link(Self.first)?.text.text, "Hello! I'd like to know the price of a repair.")
    }

    func testOnlyTextIsTaken() async throws {
        _ = try await list()
        let room = await enter(Self.first)
        var told = 0
        pane.onNotice = { _ in told += 1 }
        for type in ["inputMessagePhoto", "inputMessageVoiceNote", "inputMessageSticker", "inputMessageDocument", "inputMessageLocation"] { XCTAssertFalse(pane.send([[["@type": type]]]), type) }
        XCTAssertEqual(told, 5)
        // Past the composer too.
        var failed = 0
        account.send(content: ["@type": "inputMessageVoiceNote"], to: room) { if case .failure = $0 { failed += 1 } }
        account.sendAlbum([["@type": "inputMessagePhoto"], ["@type": "inputMessagePhoto"]], to: room) { if case .failure = $0 { failed += 1 } }
        await wait("refused") { failed == 2 }
        XCTAssertEqual(server.requests.map(\.type), [])
    }

    func testNamesAndDeleting() async throws {
        let page = try await list()
        let room = await enter(Self.first)
        business.rename(link: Self.first)
        modals.top?.finish(.string("Shop"))
        await wait("renamed") { self.account.replies.target(room) == .link(Self.first, title: "Shop") }
        XCTAssertEqual(pane.roomTitle?.title, "Shop")
        XCTAssertEqual(server.requests("editBusinessChatLink").first?.object("link_info")?.object("text")?.string("text"), "Hello! I'd like to know the price of a repair.", "the text stays")
        page.handle("linkAction", [.record(["action": .string("delete"), "link": .string(Self.first)])])
        XCTAssertTrue(server.requests("deleteBusinessChatLink").isEmpty, "asks first")
        page.handle("removeConfirmed")
        await wait("deleted") { !self.server.requests("deleteBusinessChatLink").isEmpty }
        XCTAssertEqual(business.links.count, 1)
    }
}

private extension TDClient {
    /// The answer as it is, errors too.
    @MainActor func requestAnyway(_ type: String, _ fields: [String: Any]) async throws -> TDObject {
        await withCheckedContinuation { done in send(TDObject(type, fields)) { done.resume(returning: $0) } }
    }
}

@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// Sharing, reposting, reporting, hiding and the stealth mode over the demo's server; `tearDown` checks every request
/// against TDLib's schema.
@MainActor
final class StoryViewerActionsTests: SecurityTestCase {
    private var stories: DemoStoryServer!
    private var poster: StoryPoster!
    private var chats: ChatActions!
    private var actions: StoryActions!
    private var said: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        for update in DemoStories.updates() { account.stories.apply(update) }
        stories = DemoStoryServer(account: account, server: server)
        poster = StoryPoster(account: account)
        let avatars = Avatars(account: account, palette: try XCTUnwrap(Palette.builtIn("day")), scale: 1), strings = Strings.shared
        let pane = ChatPaneLibrary(account: account, avatars: avatars, strings: strings)
        chats = ChatActions(account: account, strings: strings, pane: pane, history: ChatHistoryLibrary(account: account, palette: try XCTUnwrap(Palette.builtIn("day")), avatars: avatars, strings: strings), menu: MenuOverlay())
        actions = StoryActions(account: account, strings: strings, modals: modals, poster: poster, share: chats.share, report: chats.modal)
        actions.notice = { [unowned self] in said.append($0) }
        said = []
    }

    private func story(_ chat: Int64 = 2001, _ id: Int = 12) throws -> StoryItem { try XCTUnwrap(account.stories.story(chat, id).flatMap(StoryItem.init)) }
    private func premium(_ on: Bool) {
        var user = account.store.users[1000]!.raw.fields
        user["is_premium"] = on
        account.store.apply(TDObject("updateUser", ["user": user]))
    }

    func testShareSendsTheStoryThenTheComment() throws {
        actions.share(try story())
        XCTAssertTrue(chats.share.isOpen)
        chats.share.toggle(2002)
        chats.share.toggle(3001)
        chats.share.send("Look")
        let sent = server.requests("sendMessage")
        XCTAssertEqual(sent.map { $0.int("chat_id") }, [2002, 2002, 3001, 3001])
        XCTAssertEqual(sent[0].object("input_message_content")?.type, "inputMessageStory")
        XCTAssertEqual(sent[0].object("input_message_content")?.int("story_id"), 12)
        XCTAssertEqual(sent[1].object("input_message_content")?.object("text")?.string("text"), "Look")
        XCTAssertEqual(said.count, 1)
    }

    func testRepostRowIsFirstAndNotPicked() throws {
        var asked = 0
        actions.share(try story()) { asked += 1 }
        guard case let .record(record) = chats.share.record(), case let .record(first)? = record["rows"]?.asList?.first else { return XCTFail() }
        XCTAssertEqual(first["id"], .string("repost"))
        chats.share.handle([.string("toggle"), .string("repost")])
        XCTAssertEqual(asked, 1)
        XCTAssertFalse(chats.share.isOpen)
        // The usual picker has no such row.
        chats.share.open([], from: 0)
        guard case let .record(plain) = chats.share.record(), case let .record(row)? = plain["rows"]?.asList?.first else { return XCTFail() }
        XCTAssertNotEqual(row["id"], .string("repost"))
    }

    func testProtectedStoryIsNotShared() throws {
        var item = try story()
        item.canForward = false
        actions.share(item)
        XCTAssertFalse(chats.share.isOpen)
        XCTAssertEqual(said.count, 1)
    }

    func testNothingLeavesAShot() async throws {
        poster.mayPost = false
        actions.share(try story())
        chats.share.toggle(2002)
        chats.share.send("")
        actions.report(try story())
        await actions.setHidden(2001, true)
        XCTAssertEqual(server.requests.map(\.type).filter { ["sendMessage", "reportStory", "setChatActiveStoriesList"].contains($0) }, [])
    }

    func testRepostRequest() async throws {
        let page = StoryPrivacyPage(account: account, avatars: Avatars(account: account, palette: try XCTUnwrap(Palette.builtIn("day")), scale: 1), strings: .shared, modals: modals,
                                    pickers: pickers, poster: poster, settings: LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        let item = try story()
        var closed = false
        let caption = ComposerField(), view = try makeView("alkugram.preview.caption", libraries)
        page.makeCaption = { (view, caption) }
        page.open(repost: item.repost(path: "/tmp/a.jpg"), of: item, picture: "") { closed = true }
        await settle("the page") { page.modal?.view.runtime.value(of: "ready")?.isTruthy == true }
        caption.set(FormattedText("Mine now", runs: [TextRun(.bold, 0..<4)]))
        page.modal?.press()
        await settle("posted") { !self.server.requests("postStory").isEmpty && closed }
        let request = try XCTUnwrap(server.requests("postStory").first)
        XCTAssertEqual(request.object("from_story_full_id")?.int("poster_chat_id"), 2001)
        XCTAssertEqual(request.object("from_story_full_id")?.int("story_id"), 12)
        XCTAssertEqual(request.object("caption")?.string("text"), "Mine now")
        XCTAssertEqual(request.object("caption")?.objects("entities").count, 1)
        XCTAssertEqual(request.int("chat_id"), 1000)
    }

    func testRepostKeepsTheVideo() throws {
        var item = try story()
        item.media = .video(file: nil, width: 720, height: 1280, duration: 6, silent: false)
        let draft = item.repost(path: "/tmp/v.mp4")
        XCTAssertTrue(draft.media.isVideo)
        XCTAssertEqual(draft.media.duration, 6)
    }

    func testReportStepByStep() async throws {
        actions.report(try story())
        await settle("the reasons") { self.chats.modal.isOpen }
        chats.modal.pick("b3RoZXI=")
        await settle("the comment's request") { self.server.requests("reportStory").count == 2 }
        await settle()
        chats.modal.handle([.string("send"), .string("Because")])
        await settle("the report") { !self.chats.modal.isOpen }
        let sent = server.requests("reportStory")
        XCTAssertEqual(sent.map { $0.string("text") }, ["", "", "Because"])
        XCTAssertEqual(sent.map { $0.string("option_id") }, ["", "b3RoZXI=", "b3RoZXI="])
        XCTAssertEqual(said.count, 1)
    }

    func testHidingMovesTheStories() async throws {
        XCTAssertTrue(actions.canHide(2001))
        XCTAssertFalse(actions.canHide(1000))
        await actions.setHidden(2001, true)
        await settle("the archive") { self.actions.isHidden(2001) }
        await actions.setHidden(2001, false)
        await settle("back") { !self.actions.isHidden(2001) }
        XCTAssertEqual(server.requests("setChatActiveStoriesList").count, 2)
        XCTAssertTrue(said.allSatisfy { $0.contains("Marina") && !$0.contains("*") && !$0.contains("%") }, "\(said)")
    }

    func testStealthNeedsPremium() async throws {
        premium(false)
        var asked = 0
        actions.onPremium = { asked += 1 }
        actions.stealth()
        modals.top?.view.handle("primary")
        await settle("premium") { asked == 1 }
        XCTAssertFalse(modals.isOpen)
        XCTAssertEqual(server.requests("activateStoryStealthMode").count, 0)
    }

    func testStealthActivatesThenCountsDown() async throws {
        premium(true)
        actions.stealth()
        modals.top?.view.handle("primary")
        await settle("stealth") { self.account.stories.stealth.left() > 0 }
        XCTAssertEqual(server.requests("activateStoryStealthMode").count, 1)
        await settle("the notice") { self.said.count == 1 }
        XCTAssertFalse(said[0].contains("$"), said[0])
        // On: only a notice.
        actions.stealth()
        XCTAssertFalse(modals.isOpen)
        XCTAssertEqual(said.count, 2)
        XCTAssertEqual(StoryStealth.text(3725), "01:02:05")
    }

    func testViewersKeepACustomEmojiReaction() async throws {
        let page = StoryViewersPage(account: account, avatars: Avatars(account: account, palette: try XCTUnwrap(Palette.builtIn("day")), scale: 1), strings: .shared, modals: modals, poster: poster,
                                    tiles: StoryTiles(account: account), story: try story(1000, 5))
        var drawn: [Int64] = []
        page.customEmoji = { drawn.append($0); return nil }
        page.open()
        await settle("the viewers") { page.pageRecord() != .null }
        modals.top?.view.updateNow()
        XCTAssertEqual(Set(drawn), [DemoStickers.heart])
    }
}

@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import TDClient
import XCTest

/// Emoji that answer a click (EmojiClicks.swift).
@MainActor
final class EmojiClickTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var history: ChatHistoryLibrary!
    var effects: MessageEffects!
    var before: LocalSettings!
    var time = Date()

    private func file(_ id: Int) -> [String: Any] {
        ["@type": "file", "id": id, "size": 10, "local": ["@type": "localFile", "path": "/tmp/none-\(id).tgs", "is_downloading_completed": true] as [String: Any]]
    }
    private func sticker(_ id: Int) -> [String: Any] {
        ["@type": "sticker", "id": id, "set_id": 9, "width": 512, "height": 512, "emoji": "🎉", "format": ["@type": "stickerFormatTgs"], "full_type": ["@type": "stickerFullTypeRegular"], "sticker": file(id)]
    }

    override func setUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clicks-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        before = LocalSettings.shared
        LocalSettings.shared = LocalSettings(url: folder.appendingPathComponent("settings.json"))
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        account.client.deliver = { $0() }
        account.setRunMode(shot: false, demo: false)
        for update in Demo.updates() { account.store.apply(update) }
        account.client.holdsBack = { [unowned self] in PrivacyGate.holdsBack($0, rules: ChatRules(LocalSettings.shared), myId: self.account.store.myId) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: Strings(language: "en"))
        history.width = 700
        effects = MessageEffects(account: account, history: history)
        effects.now = { [unowned self] in self.time }
        history.effects = effects
        for chat in [2001, 3001] {
            account.history.insert([TDObject("message", ["id": 7, "chat_id": chat, "date": 1_700_000_000, "is_outgoing": false, "sender_id": ["@type": "messageSenderUser", "user_id": 2001] as [String: Any],
                "content": ["@type": "messageAnimatedEmoji", "emoji": "🎉", "animated_emoji": ["@type": "animatedEmoji", "sticker": sticker(3), "sticker_width": 512, "sticker_height": 512] as [String: Any]] as [String: Any]])])
        }
        // Shown as in demo mode: its rows are there at once.
        history.loadsFromServer = false
        history.show(2001)
        history.loadsFromServer = true
        server.on("clickAnimatedEmojiMessage") { [unowned self] _ in TDObject("sticker", self.sticker(5)) }
    }

    override func tearDown() async throws { LocalSettings.shared = before }

    private func settle() async throws { try await Task.sleep(nanoseconds: 30_000_000) }

    func testAClickTellsTheOtherSideAndPlays() async throws {
        let row = try XCTUnwrap(history.rows(forMessage: 7).first)
        XCTAssertEqual(history.hits[row]?.first { $0.target.hasPrefix("animoji:") }?.target, "animoji:2001:7")
        XCTAssertTrue(server.requests("clickAnimatedEmojiMessage").isEmpty, "nothing is asked before a click")
        XCTAssertFalse(effects.tapEmoji("stickerset:2001:7"))
        XCTAssertTrue(effects.tapEmoji("animoji:2001:7"))
        try await settle()
        let request = try XCTUnwrap(server.requests("clickAnimatedEmojiMessage").first)
        XCTAssertEqual(try XCTUnwrap(TDSchema.shared).problems(request), [])
        XCTAssertEqual(effects.playing.map(\.message), [7])
        XCTAssertTrue(effects.playing[0].isEmoji && effects.playing[0].slot.contains("none-5"))
        // Too soon, and then no more than five at once.
        XCTAssertTrue(effects.tapEmoji("animoji:2001:7"))
        XCTAssertEqual(server.requests("clickAnimatedEmojiMessage").count, 1)
        for _ in 0..<8 { time += 1; _ = effects.tapEmoji("animoji:2001:7"); try await settle() }
        XCTAssertEqual(effects.playing.count, 5)
        XCTAssertEqual(server.requests("clickAnimatedEmojiMessage").count, 5)
    }

    func testGroupsAndShotsStayQuiet() async throws {
        XCTAssertTrue(effects.tapEmoji("animoji:3001:7"))
        account.setRunMode(shot: true, demo: false)
        XCTAssertTrue(effects.tapEmoji("animoji:2001:7"))
        try await settle()
        XCTAssertTrue(server.requests("clickAnimatedEmojiMessage").isEmpty)
        XCTAssertTrue(effects.playing.isEmpty)
    }

    func testGhostModeTellsNobody() async throws {
        _ = effects.tapEmoji("animoji:2001:7")
        try await settle()
        LocalSettings.shared.set("alkugram.ghostMode", true)
        time += 1
        _ = effects.tapEmoji("animoji:2001:7")
        try await settle()
        XCTAssertEqual(server.requests("clickAnimatedEmojiMessage").count, 1)
        XCTAssertEqual(effects.playing.count, 2, "the effect it had before is still shown here")
        time += 1
        effects.clicked(TDObject("updateAnimatedEmojiMessageClicked", ["chat_id": 2001, "message_id": 7, "sticker": sticker(6)]))
        try await settle()
        XCTAssertEqual(effects.playing.count, 3)
        XCTAssertTrue(server.requests("sendChatAction").isEmpty)
    }

    func testTheOtherSidesClick() async throws {
        effects.clicked(TDObject("updateAnimatedEmojiMessageClicked", ["chat_id": 3001, "message_id": 7, "sticker": sticker(6)]))
        effects.clicked(TDObject("updateAnimatedEmojiMessageClicked", ["chat_id": 2001, "message_id": 7, "sticker": sticker(6)]))
        try await settle()
        XCTAssertEqual(effects.playing.count, 1)
        let action = try XCTUnwrap(server.requests("sendChatAction").first)
        XCTAssertEqual(try XCTUnwrap(TDSchema.shared).problems(action), [])
        XCTAssertEqual(action.object("action")?.string("emoji"), "🎉")
        XCTAssertTrue(server.requests("clickAnimatedEmojiMessage").isEmpty, "seeing is not clicking")
    }

    func testFrame() {
        let own = MessageEffects.frame(CGRect(x: 500, y: 100, width: 112, height: 112), mirrored: false, isEmoji: true)
        XCTAssertEqual(own, CGRect(x: 252, y: -24, width: 350, height: 350))
        XCTAssertEqual(MessageEffects.frame(CGRect(x: 13, y: 100, width: 112, height: 112), mirrored: true, isEmoji: true).minX, 3)
    }
}

@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// The pinned messages of the invented group, on a fake TDLib.
@MainActor
final class PinnedMessagesTests: XCTestCase {
    var demo: DemoServer!
    var account: Account!
    var history: ChatHistoryLibrary!
    var pane: ChatPaneLibrary!
    var pinned: PinnedMessages!
    var asked: [(String, () -> Void)] = []
    var revealed: [Int64] = []
    var visible: [Int64] = [60_000]
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pinned-\(UUID().uuidString)")

    override func setUp() async throws {
        demo = DemoServer()
        demo.log = { _ in }
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let avatars = Avatars(account: account, palette: palette, scale: 1)
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: .shared)
        history.loadsFromServer = false
        account.history.insert(Demo.messages(now: Date(timeIntervalSince1970: 1_700_000_000)))
        DemoSearch.install(demo, account: account)
        demo.installPinned()
        let strings = Strings(language: "ru")
        pane = ChatPaneLibrary(account: account, avatars: avatars, strings: strings)
        pane.loadsFromServer = false
        pinned = PinnedMessages(account: account, history: history, pane: pane, strings: strings, settings: LocalSettings(url: folder.appendingPathComponent("settings.json")))
        pinned.visible = { [unowned self] in self.visible }
        pinned.reveal = { [unowned self] in self.revealed.append($0) }
        pinned.ask = { [unowned self] _, text, _, then in self.asked.append((text, then)) }
        pane.panels.loadPinned = { [unowned self] in self.pinned.load(self.pane.chatId) }
    }

    func settle(_ done: () -> Bool) async throws {
        for _ in 0..<200 { if done() { return }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTFail("not settled")
    }
    func open(_ chat: Int64) async throws {
        history.show(chat)
        pane.show(chat)
        try await settle { pane.panels.pinned != nil }
    }

    func testWhichMessageIsShown() {
        let ids: [Int64] = [10, 20, 30]
        XCTAssertEqual(PinnedMessages.shown(ids, top: 25, clicked: nil, dismissed: []), 1)
        XCTAssertEqual(PinnedMessages.shown(ids, top: 5, clicked: nil, dismissed: []), 2)
        XCTAssertEqual(PinnedMessages.shown(ids, top: 25, clicked: 20, dismissed: []), 0)
        XCTAssertEqual(PinnedMessages.shown(ids, top: 25, clicked: 10, dismissed: []), 2)
        XCTAssertEqual(PinnedMessages.shown(ids, top: 25, clicked: nil, dismissed: [20]), 0)
        XCTAssertNil(PinnedMessages.shown([], top: 25, clicked: nil, dismissed: []))
    }

    func testClicksStepThroughThem() async throws {
        try await open(3001)
        XCTAssertEqual(TDSchema.shared?.problems(try XCTUnwrap(demo.server.requests("searchChatMessages").last)) ?? [], [])
        XCTAssertEqual([pane.panels.pinnedCount, pane.panels.pinnedIndex], [3, 0])
        pinned.open()
        XCTAssertEqual(pane.panels.pinnedIndex, 1)
        XCTAssertEqual(pane.pinnedHeader(3, 1), "Закреплённое сообщение #2")
        pinned.open()
        pinned.open()
        XCTAssertEqual(revealed, [10_016, 10_014, 10_013])
        XCTAssertEqual(pane.panels.pinnedIndex, 0)
    }

    /// Members may not pin here: the list's button hides the messages on this computer only.
    func testTheListAndHidingThem() async throws {
        try await open(3001)
        XCTAssertFalse(pinned.canPin)
        pinned.icon()
        XCTAssertEqual(history.thread?.ids, [10_013, 10_014, 10_016])
        XCTAssertEqual(pane.panels.thread?.title, "3 закреплённых сообщения")
        XCTAssertEqual(pane.composerMode(), .pinned)
        pinned.unpinAll()
        XCTAssertFalse(pinned.isListOpen)
        XCTAssertNil(history.thread)
        XCTAssertNil(pane.panels.pinned)
        XCTAssertTrue(demo.server.requests.allSatisfy { !$0.type.hasPrefix("unpin") })
        XCTAssertTrue(asked.isEmpty)
    }

    func testAnAdminUnpinsAllAfterAQuestion() async throws {
        let id = try XCTUnwrap(account.store.chats[3001]?.raw.object("type")?.int("supergroup_id"))
        account.store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": id, "status": ["@type": "chatMemberStatusCreator"]] as [String: Any]]))
        try await open(3001)
        pinned.icon()
        XCTAssertEqual(pane.panels.pinnedList, "Открепить 3 сообщения")
        pinned.unpinAll()
        XCTAssertTrue(demo.server.requests("unpinAllChatMessages").isEmpty)
        try XCTUnwrap(asked.first).1()
        try await settle { !self.pinned.isListOpen }
        XCTAssertEqual(demo.server.requests("unpinAllChatMessages").first?.int("chat_id"), 3001)
        XCTAssertNil(pane.panels.pinned)
    }

    func testOneMessageIsUnpinnedFromThePanel() async throws {
        try await open(2001)
        pinned.icon()
        XCTAssertTrue(demo.server.requests("unpinChatMessage").isEmpty)
        try XCTUnwrap(asked.first).1()
        XCTAssertEqual(demo.server.requests("unpinChatMessage").first?.int("message_id"), 10_003)
    }
}

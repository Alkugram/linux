@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
@testable import TDClient
import XCTest

/// The marks beside names in lists: emoji statuses, verified, scam, fake, Premium, a bot's verifier.
@MainActor
final class PeerMarksTests: XCTestCase {
    func testMarks() throws {
        let store = Store()
        for update in Demo.updates() { store.apply(update) }
        store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 1, "is_channel": false] as [String: Any]]))
        for update in DemoMarks.updates(store) { store.apply(update) }
        let marina = PeerMarks(2001, store), pavel = PeerMarks(2002, store), igor = PeerMarks(2005, store), bot = PeerMarks(2004, store)
        XCTAssertEqual(marina.mark, "peerStatus:\(DemoStickers.heart)")
        XCTAssertEqual([marina.badge, "\(marina.width)"], ["", "16"])
        XCTAssertEqual([pavel.badge, pavel.mark, "\(pavel.width)"], ["icon.peerScam", "", "36"])
        XCTAssertEqual(PeerMarks(2006, store).icon, "icon.peerFake")
        XCTAssertEqual(PeerMarks(2003, store).any, "icon.peerPremium")
        // Verified with a status: the check, then the status.
        XCTAssertEqual([igor.mark, "\(igor.width)", igor.badge], ["peerStatus:2005", "34", ""])
        XCTAssertEqual([bot.leftMark, bot.any], ["peerStatus:2004:left", ""])
        XCTAssertEqual(bot.trustFlags, 1)
        XCTAssertEqual(PeerMarks(3001, store).icon, "icon.peerVerified")
        XCTAssertEqual(PeerMarks(1000, store).any, "")
        // A scammer's status is not shown.
        store.apply(TDObject("updateChatEmojiStatus", ["chat_id": 2002, "emoji_status": DemoMarks.status(5)]))
        XCTAssertEqual(PeerMarks(2002, store).mark, "")
        XCTAssertEqual(PeerMarks.peer(in: "peerStatus:2004:left:selected", store)?.left, true)
        XCTAssertNil(PeerMarks.peer(in: "peerStatus:\(DemoStickers.heart)", store))
    }

    func testTheChatsTitleHasTheMarkAndRoomForIt() throws {
        let account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("marks-\(UUID().uuidString)"),
                                                    testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: FakeTDServer()))
        for update in Demo.updates() { account.store.apply(update) }
        let pane = ChatPaneLibrary(account: account, avatars: Avatars(account: account, palette: try XCTUnwrap(Palette.builtIn("day")), scale: 1), strings: Strings(language: "en"))
        account.store.apply(TDObject("updateChatTitle", ["chat_id": 2002, "title": "A name that is longer than the least width of the pill"]))
        let chat = try XCTUnwrap(account.store.chats[2002]), before = pane.titleContentWidth(chat)
        XCTAssertEqual(pane.titleMark(chat).width, 0)
        for update in DemoMarks.updates(account.store) { account.store.apply(update) }
        XCTAssertEqual(pane.titleMark(chat).name, "icon.peerScam")
        XCTAssertEqual(pane.titleContentWidth(chat), before + 40, accuracy: 1)
        XCTAssertEqual(pane.titleMark(try XCTUnwrap(account.store.chats[2006])).name, "icon.peerFake")
        XCTAssertEqual(pane.titleMark(try XCTUnwrap(account.store.chats[1000])).name, "", "Saved Messages has none")
    }

    func testAnotherAccountsMarksAreRemembered() throws {
        let scam = PeerMarks.remembered(TDObject("user", ["verification_status": ["@type": "verificationStatus", "is_scam": true] as [String: Any]]))
        XCTAssertEqual(scam, .init(mark: "icon.peerScam", width: 36, isScam: true, isFake: false, isVerified: false))
        let status = PeerMarks.remembered(TDObject("user", ["is_premium": true, "emoji_status": DemoMarks.status(7)]))
        XCTAssertEqual([status.mark, "\(status.width)"], ["peerStatus:7", "16"])
        XCTAssertEqual(PeerMarks.remembered(TDObject("user", [:])).width, 0)
        // An account.json of an earlier version has none.
        let old = #"{"userId":1,"firstName":"A","lastName":"","phone":"1","testDC":false}"#
        XCTAssertNil(try JSONDecoder().decode(AccountInfo.self, from: Data(old.utf8)).marks)
        let info = AccountInfo(userId: 1, firstName: "A", lastName: "", phone: "1", testDC: false, marks: scam)
        XCTAssertEqual(try JSONDecoder().decode(AccountInfo.self, from: JSONEncoder().encode(info)), info)
    }

    func testWordIcons() throws {
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let scam = try XCTUnwrap(IconStore.wordIcon("icon.peerScam", scale: 2, palette: palette))
        XCTAssertEqual(scam.height, 32)
        XCTAssertGreaterThan(scam.width, 48)
        XCTAssertNotNil(IconStore.wordIcon("icon.peerFakeActive", scale: 1, palette: palette))
        XCTAssertNil(IconStore.wordIcon("icon.peerOther", scale: 1, palette: palette))
    }
}

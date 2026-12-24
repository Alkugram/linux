@testable import AlkuLoom
@testable import AlkuCore
import Foundation
import TDClient
import XCTest

/// Paging in a chat of 400 messages answered as by TDLib (DemoLongChat).
final class HistoryPagerTests: XCTestCase {
    let chat = DemoLongChat.chat

    func make(lastRead: Int = 150) -> (PresenceTests.Fake, HistoryPager, DemoLongChat) {
        let fake = PresenceTests.Fake(), server = DemoLongChat(read: lastRead)
        fake.account.store.apply(server.chatUpdate)
        fake.account.client.recorder = { fake.sent.append($0); return server.answer($0) ?? TDObject("ok") }
        return (fake, HistoryPager(account: fake.account), server)
    }

    func shown(_ fake: PresenceTests.Fake, _ pager: HistoryPager) -> [Int] {
        fake.account.history.messages(chat).filter { pager.shows(chat, $0.id) }.map { Int($0.id >> 20) }
    }

    @MainActor func testJumpIntoThePastAndBack() async {
        let (fake, pager, _) = make()
        let lowest = await fake.account.loadHistory(chat)
        pager.loadedNewest(chat, lowest: lowest ?? 0)
        XCTAssertEqual(shown(fake, pager), Array(342...400))
        XCTAssertFalse(pager.hasNewer(chat))

        let came = await pager.jump(chat, to: DemoLongChat.id(100))
        XCTAssertTrue(came)
        XCTAssertEqual(shown(fake, pager), Array(81...120), "one side of the hole, without the newest messages")
        XCTAssertTrue(pager.hasNewer(chat))
        await pager.loadNewer(chat)
        XCTAssertEqual(shown(fake, pager), Array(81...159))
        await pager.loadOlder(chat)
        XCTAssertEqual(shown(fake, pager), Array(42...159), "no hole")
        for _ in 0..<20 where pager.hasNewer(chat) { await pager.loadNewer(chat) }
        XCTAssertFalse(pager.hasNewer(chat))
        XCTAssertEqual(shown(fake, pager).last, 400)
        XCTAssertEqual(shown(fake, pager).count, 400 - shown(fake, pager)[0] + 1, "the two parts met without a hole")
    }

    @MainActor func testTheNewestButtonLeavesNoHole() async {
        let (fake, pager, _) = make()
        let lowest = await fake.account.loadHistory(chat)
        pager.loadedNewest(chat, lowest: lowest ?? 0)
        await pager.jump(chat, to: DemoLongChat.id(100))
        await pager.showNewest(chat)
        XCTAssertEqual(shown(fake, pager), Array(342...400))
        await pager.loadOlder(chat)
        XCTAssertEqual(shown(fake, pager).count, 400 - shown(fake, pager)[0] + 1)
        await pager.jump(chat, to: DemoLongChat.id(100))
        pager.opened(chat)
        XCTAssertEqual(shown(fake, pager).last, 400, "opened again: the newest messages")
        XCTAssertEqual(shown(fake, pager).count, 400 - shown(fake, pager)[0] + 1)
    }

    @MainActor func testOpeningBeforeTheNewestCame() async {
        let (fake, pager, _) = make()
        await pager.jump(chat, to: DemoLongChat.id(150), before: 20, after: 60)
        XCTAssertTrue(shown(fake, pager).contains(150) && shown(fake, pager).contains(151))
        XCTAssertTrue(pager.hasNewer(chat))
        let upper = shown(fake, pager).last
        let lowest = await fake.account.loadHistory(chat)
        pager.loadedNewest(chat, lowest: lowest ?? 0)
        XCTAssertEqual(shown(fake, pager).last, upper, "the newest ones wait below")
        // Few unread messages: both parts are one.
        let (near, other, _) = make(lastRead: 380)
        await other.jump(chat, to: DemoLongChat.id(380), before: 20, after: 60)
        XCTAssertFalse(other.hasNewer(chat))
        XCTAssertEqual(shown(near, other).last, 400)
    }

    @MainActor func testUnreadMentionsAndReactions() async {
        let (fake, pager, _) = make()
        let first = await pager.firstUnread(chat, reactions: false)
        let second = await pager.firstUnread(chat, reactions: false, after: first ?? 0)
        let again = await pager.firstUnread(chat, reactions: false, after: second ?? 0)
        let reaction = await pager.firstUnread(chat, reactions: true)
        XCTAssertEqual([first, second, again, reaction].map { ($0 ?? 0) >> 20 }, [200, 330, 200, 260])
        fake.sent.removeAll()
        pager.readAll(chat, reactions: false)
        pager.readAll(chat, reactions: true)
        XCTAssertEqual(fake.types, ["readAllChatMentions", "readAllChatReactions"])
    }

    func testButtonPlaces() {
        func ys(_ mentions: Int, _ reactions: Int, _ unread: Int, _ scroller: Bool) -> [CGFloat] {
            ChatNavigation.buttons(mentions: mentions, reactions: reactions, unread: unread, scrollerShown: scroller, x: 0, scrollerY: 700, strings: Strings(language: "en")).map(\.y)
        }
        XCTAssertEqual(ys(0, 0, 5, true), [])
        XCTAssertEqual(ys(1, 1, 5, true), [644, 588])
        XCTAssertEqual(ys(1, 1, 0, true), [650, 594])
        XCTAssertEqual(ys(1, 1, 5, false), [700, 644], "in the hidden button's place")
        XCTAssertEqual(ys(0, 2, 5, true), [644])
    }

    func testStandingAtTheUnreadRow() {
        let rows = (0..<10).map { HistoryViewport.Row(key: $0, message: nil, height: 100) }
        func stands(_ key: Int, _ offset: CGFloat) -> Bool { HistoryViewport(rows: rows, offset: offset, height: 400, top: 60, bottom: 50).stands(at: key) }
        XCTAssertTrue(stands(4, 340))
        XCTAssertFalse(stands(4, 600), "above the screen")
        XCTAssertFalse(stands(4, 100))
        XCTAssertTrue(stands(8, 600), "as high as the end lets it")
    }
}

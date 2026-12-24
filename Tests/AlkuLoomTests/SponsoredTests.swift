@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

@MainActor
final class SponsoredTests: XCTestCase {
    private func make() throws -> (SponsoredMessages, Account, DemoServer) {
        let demo = DemoServer()
        demo.log = { _ in }
        let account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("ads-\(UUID().uuidString)"), testDC: true,
                                                    credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        demo.installAds()
        return (SponsoredMessages(account: account, strings: Strings(language: "en")), account, demo)
    }
    private func load(_ ads: SponsoredMessages, _ chat: Int64) async {
        let loaded = expectation(description: "loaded")
        ads.onChange = { _ in loaded.fulfill() }
        ads.open(chat)
        await fulfillment(of: [loaded], timeout: 5)
        ads.onChange = nil
    }
    private func posts(_ ids: ClosedRange<Int64>) -> [HistoryMessage] {
        ids.map { HistoryMessage(TDObject("message", ["id": $0, "chat_id": 4001, "date": 1_700_000_000 + Int($0), "is_channel_post": true,
                                                      "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "Post", "entities": [Any]()] as [String: Any]] as [String: Any]])) }
    }

    func testAskedForInChannelsAndBotsAndKeptFiveMinutes() async throws {
        let (ads, _, demo) = try make()
        var time = Date(timeIntervalSince1970: 1000)
        ads.now = { time }
        ads.open(3001); ads.open(2001)
        XCTAssertTrue(demo.server.requests("getChatSponsoredMessages").isEmpty, "not in groups or with people")
        await load(ads, 4001)
        ads.open(4001)
        XCTAssertEqual(demo.server.requests("getChatSponsoredMessages").count, 1)
        time = time.addingTimeInterval(301)
        await load(ads, 4001)
        XCTAssertEqual(demo.server.requests("getChatSponsoredMessages").count, 2)
        XCTAssertNil(ads.bar(4001))
        await load(ads, 2004)
        XCTAssertEqual(ads.bar(2004)?.title, "Loom Books")
        ads.isOn = false
        XCTAssertNil(ads.bar(2004))
    }

    func testStandAfterTheNewestPostAndApart() async throws {
        let (ads, _, _) = try make()
        await load(ads, 4001)
        let rows = ads.rows(4001, posts: posts(1...20), atEnd: true)
        XCTAssertEqual(rows.mapValues(\.id), [20: 900_000_001, 18: 900_000_002, 16: 900_000_003], "the demo's messages_between is 2")
        // New posts: the first stays under the newest, the others where they were.
        XCTAssertEqual(ads.rows(4001, posts: posts(1...22), atEnd: true).mapValues(\.id), [22: 900_000_001, 18: 900_000_002, 16: 900_000_003])
        XCTAssertNil(ads.rows(4001, posts: posts(1...19), atEnd: false)[19], "not at a place in the middle of the history")
    }

    func testSeenAndClickedOnlyInANormalRun() async throws {
        let (ads, account, demo) = try make()
        await load(ads, 4001)
        let ad = try XCTUnwrap(ads.ad(4001, 900_000_001))
        account.client.tellsOthers = false
        ads.viewed(4001, ad.id); ads.clicked(ad, media: false)
        XCTAssertTrue(demo.server.requests("viewMessages").isEmpty)
        XCTAssertTrue(demo.server.requests("clickChatSponsoredMessage").isEmpty)
        account.client.tellsOthers = true
        ads.viewed(4001, 900_000_002); ads.viewed(4001, 900_000_002); ads.clicked(ad, media: true)
        XCTAssertEqual(demo.server.requests("viewMessages").count, 1, "once")
        XCTAssertEqual(demo.server.requests("clickChatSponsoredMessage").first?.bool("is_media_click"), true)
        for request in demo.server.requests("viewMessages") + demo.server.requests("clickChatSponsoredMessage") + demo.server.requests("getChatSponsoredMessages") {
            XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [])
        }
    }

    func testReportAndHide() async throws {
        let (ads, _, demo) = try make()
        await load(ads, 4001)
        let ad = try XCTUnwrap(ads.ad(4001, 900_000_001))
        guard case let .options(_, options) = await ads.report(ad, option: "") else { return XCTFail() }
        XCTAssertEqual(options.count, 3)
        let done = await ads.report(ad, option: options[0].id)
        XCTAssertEqual(done, .done)
        XCTAssertEqual(ads.menuItems(ad).map(\.id), ["advertiser", "about", "report", "hide"])
        XCTAssertEqual(try ads.menuItems(XCTUnwrap(ads.ad(4001, 900_000_003))).map(\.id), ["advertiser", "what", "hide"], "one that cannot be reported")
        XCTAssertFalse(ads.hide(), "needs Premium")
        ads.isPremium = { true }
        XCTAssertTrue(ads.hide())
        XCTAssertNil(ads.ad(4001, ad.id))
        XCTAssertEqual(TDSchema.shared?.problems(try XCTUnwrap(demo.server.requests("toggleHasSponsoredMessagesEnabled").first)) ?? [], [])
        XCTAssertEqual(TDSchema.shared?.problems(try XCTUnwrap(demo.server.requests("reportChatSponsoredMessage").last)) ?? [], [])
    }

    func testRowHasItsButtons() async throws {
        let (ads, account, _) = try make()
        await load(ads, 4001)
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: Strings(language: "en"))
        history.loadsFromServer = false
        account.history.insert(Demo.messages())
        history.sponsored = { ads.rows($0, posts: $1, atEnd: $2) }
        history.show(4001)
        history.publish()
        let row = try XCTUnwrap(history.adRows.first { $0.value == 900_000_001 }?.key)
        XCTAssertEqual(history.hits(row: row).map { $0.target.split(separator: ":")[1] }, ["about", "hide", "more", "open"])
        XCTAssertNil(history.messageId(forRow: row), "not a message: no reactions, no reading")
        let large = try XCTUnwrap(history.adRows.first { $0.value == 900_000_002 }?.key)
        XCTAssertTrue(history.hits(row: large).contains { $0.target == "ad:media:4001:900000002" })
    }
}

/// Paid places in the search and over a video, on demo mode's invented ones.
@MainActor
final class SponsoredPlacesTests: XCTestCase {
    private var demo: DemoServer!, account: Account!, ads: SponsoredMessages!

    override func setUp() async throws {
        demo = DemoServer()
        demo.log = { _ in }
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("ads-\(UUID().uuidString)"), testDC: true,
                                                credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        DemoSearch.install(demo, account: account)
        demo.installAds()
        demo.installPaidPlaces(account)
        ads = SponsoredMessages(account: account, strings: Strings(language: "en"))
    }
    override func tearDown() async throws {
        for request in demo.server.requests { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [], request.type) }
    }
    private func until(_ done: () -> Bool) async { for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) } }

    func testAPaidChatStandsOverTheGlobalResults() async {
        let search = ChatSearch(account: account, avatars: Avatars(account: account, palette: Palette.builtIn("day")!, scale: 1), strings: Strings(language: "en"))
        search.sponsored = { [ads] in await ads!.chats($0) }
        func peers() -> [LoomRecord] { (search.rows().asList ?? []).compactMap { if case let .record(row) = $0, row["kind"]?.text == "peer" { return row } else { return nil } } }
        search.search("lin")
        await until { !peers().isEmpty }
        XCTAssertTrue(demo.server.requests("getSearchSponsoredChats").isEmpty, "from four letters on")
        search.search("linux")
        await until { !search.ads.isEmpty && peers().contains { $0["id"]?.text == "c4001" } }
        let marked = peers().firstIndex { $0["ad"]?.text == "Ad" }
        XCTAssertEqual(marked.map { peers()[$0]["title"]?.text }, "Harbour Maps")
        XCTAssertEqual(marked.map { $0 + 1 }, peers().firstIndex { $0["id"]?.text == "c4001" })
        search.removeAd(nil)
        XCTAssertFalse(peers().contains { $0["ad"] != nil })
        // AlkuGram's Disable Ads: not even asked for.
        let asked = demo.server.requests("getSearchSponsoredChats").count
        ads.isHidden = { true }
        let none = await ads.chats("linux")
        XCTAssertTrue(none.isEmpty)
        XCTAssertEqual(demo.server.requests("getSearchSponsoredChats").count, asked)
    }

    func testAVideosAdvertisementsFollowEachOther() async throws {
        account.client.tellsOthers = true
        let over = VideoAds(ads)
        var time = 100.0, waiting: [(at: Double, work: () -> Void)] = []
        over.now = { time }
        over.later = { waiting.append((time + $0, $1)) }
        func pass(_ seconds: Double) {
            let end = time + seconds
            while let next = waiting.enumerated().filter({ $0.element.at <= end }).min(by: { $0.element.at < $1.element.at }) {
                waiting.remove(at: next.offset)
                time = max(time, next.element.at)
                next.element.work()
            }
            time = end
        }
        over.opened(DemoServer.paidVideoId, in: 4001)
        await until { !demo.server.requests("getVideoMessageAdvertisements").isEmpty }
        try await Task.sleep(nanoseconds: 100_000_000)
        over.played(0.5)
        XCTAssertNil(over.shown, "after a second of playing")
        over.played(1)
        XCTAssertEqual(over.shown?.title, "Loom Books")
        XCTAssertEqual(over.fields(width: 800)["adDeadline"]?.asDouble, 105)
        // The menu holds the time.
        var open = true
        over.isMenuOpen = { open }
        over.pause(true)
        pass(20)
        XCTAssertEqual(over.shown?.id, 81)
        open = false
        pass(1)
        XCTAssertGreaterThan(over.fields(width: 800)["adDeadline"]?.asDouble ?? 0, 124)
        pass(12)
        XCTAssertNil(over.shown, "gone after its longest time")
        pass(2)
        XCTAssertEqual(over.shown?.id, 82)
        over.press("invokeAd", [])
        over.press("nextAd", [])
        pass(30)
        XCTAssertNil(over.shown)
        await until { !demo.server.requests("clickVideoMessageAdvertisement").isEmpty }
        XCTAssertEqual(demo.server.requests("viewVideoMessageAdvertisement").map { $0.int("advertisement_unique_id") }, [81, 82])
        XCTAssertEqual(demo.server.requests("clickVideoMessageAdvertisement").map { $0.int("advertisement_unique_id") }, [82])
    }

    func testOnlyWhereAVideoCanHaveThem() async {
        let elsewhere = await ads.video(20_002, in: 3001), other = await ads.video(1, in: 4001)
        XCTAssertNil(elsewhere)
        XCTAssertNil(other)
        XCTAssertTrue(demo.server.requests("getVideoMessageAdvertisements").isEmpty)
    }
}

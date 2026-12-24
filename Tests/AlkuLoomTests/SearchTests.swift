@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// Search in the list and in a chat, the quick switcher and the calendar, on demo mode's stand-in for TDLib.
@MainActor
final class SearchTests: XCTestCase {
    var demo: DemoServer!
    var account: Account!
    var avatars: Avatars!
    var search: ChatSearch!
    var pane: ChatPaneLibrary!
    var revealed: [Int64] = []

    override func setUp() async throws {
        demo = DemoServer()
        demo.log = { _ in }
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("search-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        DemoSearch.install(demo, account: account)
        avatars = Avatars(account: account, palette: try XCTUnwrap(Palette.builtIn("day")), scale: 1)
        search = ChatSearch(account: account, avatars: avatars, strings: Strings.shared)
        pane = ChatPaneLibrary(account: account, avatars: avatars, strings: Strings.shared)
        pane.setHeaderWidth(800)
        revealed = []
        pane.onReveal = { [weak self] in self?.revealed.append($0) }
    }

    func settle(_ done: () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    func rows(_ kind: String) -> [LoomRecord] {
        guard case let .list(rows) = search.rows() else { return [] }
        return rows.compactMap { row in if case let .record(fields) = row, fields["kind"]?.text == kind { return fields } else { return nil } }
    }

    /// Every request fits the real schema (skipped by TDSchema where td_api.tl is not there).
    override func tearDown() async throws {
        for request in demo.server.requests { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [], request.type) }
    }

    // MARK: The list's search

    func testEmptySearchShowsFrequentAndRecent() async {
        search.activate()
        await settle { rows("popular").count == 1 && rows("peer").count == 3 }
        XCTAssertEqual(rows("peer").compactMap { $0["id"]?.text }, ["c4001", "c3001", "c2006"])
        XCTAssertEqual(rows("peer").first?["control"]?.text, "remove")
        XCTAssertEqual(rows("popular").first?["tiles"]?.asList?.count, 5, "Saved Messages and four people")
    }

    /// AlkuGram: an id finds its person, before everybody else.
    func testAnIdFindsItsPerson() async {
        let id: Int64 = 777_123_456
        demo.server.on("getUser", when: { $0.int("user_id") == id }) { _ in TDObject("user", ["id": id, "first_name": "Found", "type": ["@type": "userTypeRegular"] as [String: Any]]) }
        demo.server.on("createPrivateChat", when: { $0.int("user_id") == id }) { _ in TDObject("chat", ["id": id, "title": "Found", "type": ["@type": "chatTypePrivate", "user_id": id] as [String: Any]]) }
        search.search("777123456")
        await settle { !rows("peer").isEmpty }
        XCTAssertEqual(rows("peer").first?["id"]?.text, "c777123456")
        XCTAssertEqual(rows("peer").count, 1)
    }

    func testSearchPagesMessagesBySource() async {
        search.search("a")
        await settle { search.messages.count > 6 }
        XCTAssertGreaterThan(demo.server.requests("searchMessages").count, 2, "short pages ask for the next one")
        XCTAssertEqual(demo.server.requests("searchMessages")[1].string("offset"), "3")
        XCTAssertFalse(rows("message").isEmpty)
        search.setSource(.channels)
        await settle { demo.server.requests("searchMessages").last?.object("chat_type_filter") != nil && !search.messages.isEmpty }
        XCTAssertEqual(demo.server.requests("searchMessages").last?.object("chat_type_filter")?.type, "searchMessagesChatTypeFilterChannel")
        XCTAssertTrue(search.messages.allSatisfy { $0.int("chat_id") == 4001 })
    }

    func testMediaTabsFilterAndPostsWaitForTheButton() async {
        search.search("a")
        search.select(.photos)
        await settle { !demo.server.requests("searchMessages").isEmpty }
        XCTAssertEqual(demo.server.requests("searchMessages").last?.object("filter")?.type, "searchMessagesFilterPhoto")
        search.select(.posts)
        await settle { rows("approve").first?["searchPrefix"] != nil }
        XCTAssertTrue(demo.server.requests("searchPublicPosts").isEmpty, "posts are searched after a click only")
        search.approvePosts()
        await settle { !demo.server.requests("searchPublicPosts").isEmpty }
        XCTAssertEqual(demo.server.requests("searchPublicPosts").first?.int("star_count"), 0)
    }

    func testPostSearchForStarsIsNeverSent() async {
        demo.server.on("getPublicPostSearchLimits") { _ in
            TDObject("publicPostSearchLimits", ["daily_free_query_count": 10, "remaining_free_query_count": 0, "next_free_query_in": 60, "star_count": 10, "is_current_query_free": false])
        }
        search.search("a")
        search.select(.posts)
        await settle { rows("approve").first?["title"]?.text == Strings.shared("GlobalSearch.Empty.Title.LimitReached", fallback: "Limit Reached") }
        XCTAssertEqual(rows("approve").first?["query"]?.text, "", "the button is off")
        search.approvePosts()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(demo.server.requests("searchPublicPosts").isEmpty)
    }

    private var tabs: [String] {
        guard case let .list(tabs) = search.tabRecords() else { return [] }
        return tabs.compactMap { if case let .record(tab) = $0 { return tab["id"]?.text }; return nil }
    }

    func testAClickedHashtagIsLookedForInItsChatFirst() async {
        search.searchTag("#the", chat: 2001)
        XCTAssertEqual(tabs, ["thisChat", "myMessages", "publicPosts"])
        await settle { !demo.server.requests("searchChatMessages").isEmpty }
        XCTAssertEqual(demo.server.requests("searchChatMessages").first?.int("chat_id"), 2001)
        XCTAssertEqual(demo.server.requests("searchChatMessages").first?.string("query"), "#the")
        XCTAssertTrue(demo.server.requests("searchPublicMessagesByTag").isEmpty)
        search.select(.myMessages)
        await settle { !demo.server.requests("searchMessages").isEmpty }
        XCTAssertEqual(demo.server.requests("searchMessages").last?.string("query"), "#the")
        search.select(.publicPosts)
        await settle { rows("message").count >= 20 }
        XCTAssertGreaterThanOrEqual(rows("message").count, 10)
        search.loadMore()
        await settle { rows("message").count == 25 }
        XCTAssertEqual(rows("message").count, 25, "to the last page")
        XCTAssertTrue(demo.server.requests("searchPublicPosts").isEmpty, "the paid search is another one")
        // Other words end the hashtag's tabs.
        search.search("tea")
        XCTAssertEqual(search.tab, .chats)
        XCTAssertNil(search.tagChat)
        XCTAssertFalse(tabs.contains("publicPosts"))
    }

    func testATypedHashtagShowsAFewPublicPosts() async {
        search.search("#linux")
        XCTAssertEqual(Array(tabs.prefix(3)), ["chats", "publicPosts", "channels"])
        await settle { rows("message").count >= 3 && rows("loading").isEmpty }
        XCTAssertEqual(rows("message").filter { $0["id"]?.text.hasPrefix("m4001.") == true }.count, 3)
        XCTAssertEqual(rows("separator").first?["id"]?.text, "sep.publicPosts")
        XCTAssertTrue(demo.server.requests("searchPublicChats").isEmpty)
        search.toggleMore("sep.publicPosts")
        XCTAssertEqual(search.tab, .publicPosts)
        await settle { rows("message").count >= 10 }
        XCTAssertGreaterThanOrEqual(rows("message").count, 10)
        // Two words are no hashtag.
        let asked = demo.server.requests("searchPublicMessagesByTag").count
        search.search("#linux news")
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(demo.server.requests("searchPublicMessagesByTag").count, asked)
        XCTAssertEqual(rows("loading").count, 0)
    }

    func testRecentsAreKeptOnlyWhenAsked() {
        search.opened(2001)
        search.removeRecent(2001)
        search.clearRecents()
        XCTAssertTrue(demo.server.requests.isEmpty)
        search.recordsRecents = true
        search.opened(2001)
        XCTAssertEqual(demo.server.requests("addRecentlyFoundChat").first?.int("chat_id"), 2001)
    }

    func testMatchesEitherKeyboardLayout() {
        XCTAssertEqual(ChatSearch.matches("дштгч", account: account, strings: Strings.shared).sorted(), ChatSearch.matches("linux", account: account, strings: Strings.shared).sorted())
        XCTAssertTrue(ChatSearch.matches("linux", account: account, strings: Strings.shared).contains(3001))
        XCTAssertEqual(ChatSearch.target("m3001.100")?.message, 100)
        XCTAssertEqual(ChatSearch.target("c-100123")?.chat, -100123)
        XCTAssertNil(ChatSearch.target("sep.recent"))
    }

    // MARK: A chat's search

    func testChatSearchStepsThroughPages() async {
        pane.show(2001)
        pane.openSearch()
        pane.setSearchQuery("the")
        await settle { pane.search?.results.isEmpty == false && pane.search?.loading == false }
        let total = pane.search?.total ?? 0
        XCTAssertGreaterThan(total, 4)
        XCTAssertEqual(pane.search?.results.count, 4, "one page")
        XCTAssertEqual(revealed.count, 1, "the newest result is shown at once")
        XCTAssertFalse(pane.search!.canGoNewer)
        for step in 1..<total {
            pane.stepFound(1)
            await settle { pane.search?.selected == step && pane.search?.loading == false }
        }
        XCTAssertEqual(pane.search?.results.count, total)
        XCTAssertEqual(revealed, pane.search?.results.map(\.id))
        XCTAssertEqual(revealed, revealed.sorted(by: >), "older each time")
        XCTAssertFalse(pane.search!.canGoOlder)
        pane.stepFound(-1)
        XCTAssertEqual(pane.search?.selected, total - 2)
    }

    func testStepPastThePageWaitsForTheNextOne() async {
        pane.show(2001)
        pane.openSearch()
        pane.setSearchQuery("the")
        await settle { pane.search?.results.count == 4 && pane.search?.loading == false }
        for _ in 0..<4 { pane.stepFound(1) }
        await settle { pane.search?.selected == 4 }
        XCTAssertEqual(pane.search?.selected, 4)
    }

    func testSearchBySender() async {
        pane.show(3001)
        pane.openSearch()
        pane.setSearchQuery(Strings.shared("Chat.SearchFrom", fallback: "from:"))
        XCTAssertEqual(pane.search?.choosesSender, true, "typing the token starts it")
        await settle { pane.search?.members.isEmpty == false }
        pane.find("member", "2002")
        await settle { pane.search?.results.isEmpty == false }
        XCTAssertEqual(demo.server.requests("searchChatMessages").last?.object("sender_id")?.int("user_id"), 2002)
        XCTAssertEqual(demo.server.requests("searchChatMessages").last?.string("query"), "")
        XCTAssertFalse(pane.search!.results.isEmpty, "everything the member wrote")
        XCTAssertTrue(pane.search!.results.allSatisfy { $0.senderUserId == 2002 })
        XCTAssertTrue(pane.unwindSearch(closing: false))
        XCTAssertNil(pane.search?.sender)
        XCTAssertEqual(pane.search?.choosesSender, true)
        XCTAssertTrue(pane.unwindSearch(closing: false))
        XCTAssertEqual(pane.search?.choosesSender, false)
        XCTAssertFalse(pane.unwindSearch(closing: false))
        XCTAssertTrue(pane.unwindSearch(closing: true))
        XCTAssertNil(pane.search)
    }

    func testATagOfSavedMessagesNarrowsTheSearch() async throws {
        DemoTopics.install(demo, account: account)
        let me = try XCTUnwrap(account.store.myId)
        pane.show(me)
        pane.openSearch()
        var turned: [String?] = []
        pane.onSearchTag = { turned.append($0?.key) }
        pane.setSearchTag(ChatFind.Tag(key: "📌", label: "Later"))
        await settle { self.pane.search?.results.isEmpty == false }
        let all = pane.search?.results ?? []
        guard !all.isEmpty else { return XCTFail("nothing found") }
        XCTAssertEqual(demo.server.requests("searchSavedMessages").last?.object("tag")?.string("emoji"), "📌")
        XCTAssertEqual(demo.server.requests("searchChatMessages").count, 0)
        guard case let .record(record) = pane.searchRecord(), case let .record(token)? = record["tokens"]?.asList?.first else { return XCTFail("no token") }
        XCTAssertEqual(token["kind"]?.asString, "tag")
        XCTAssertGreaterThan(record["lead"]?.asDouble ?? 0, 28)
        // What is typed looks among them.
        let word = String((all[0].text.split(separator: " ").first ?? "").prefix(4))
        pane.setSearchQuery(word)
        await settle { self.demo.server.requests("searchSavedMessages").last?.string("query") == word && self.pane.search?.loading == false }
        // Backspace takes the tag away and keeps the search; closing lets go of it too.
        pane.setSearchQuery("")
        XCTAssertTrue(pane.unwindSearch(closing: false))
        XCTAssertNil(pane.search?.tag)
        XCTAssertNotNil(pane.search)
        pane.setSearchTag(ChatFind.Tag(key: "⭐", label: ""))
        pane.closeSearch()
        XCTAssertEqual(turned, ["📌", nil, "⭐", nil])
    }

    func testPrivateChatsHaveNoSenderSearch() {
        pane.show(2001)
        pane.openSearch()
        pane.chooseSender()
        XCTAssertEqual(pane.search?.choosesSender, false)
        guard case let .record(row) = pane.searchRecord(), let buttons = row["buttons"]?.asList else { return XCTFail("no row") }
        let ids = buttons.compactMap { button -> String? in if case let .record(fields) = button { return fields["id"]?.text } else { return nil } }
        XCTAssertEqual(ids, ["previous", "next", "calendar", "cancel"])
    }

    // MARK: Dates

    func testCalendarMonthsAndState() throws {
        let calendar = CalendarSearch(strings: Strings.shared)
        let day = Date(timeIntervalSince1970: 1_772_366_400) // 2026-03-01 12:00 UTC
        calendar.now = { day.addingTimeInterval(40 * 86_400) }
        guard case let .record(month) = calendar.month(day), case let .record(menu) = calendar.monthMenu(day) else { return XCTFail("no month") }
        XCTAssertEqual(month["days"]?.asList?.count, 31)
        XCTAssertEqual(month["monthNumber"]?.asDouble, 3)
        XCTAssertEqual(menu["starts"]?.asList?.count, (2026 - 2013 + 1) * 12)
        XCTAssertEqual(menu["selectedMonth"], month["start"])
    }

    func testJumpFindsTheFirstMessageOfADay() async {
        let messages = DemoSearch.messages(account).filter { $0.int("chat_id") == 2001 }.reversed().map { ($0.int("id") ?? 0, $0.int("date") ?? 0) }
        let middle = messages[messages.count / 2]
        let expected = messages.first { $0.1 >= middle.1 }
        let found = await account.message(from: Date(timeIntervalSince1970: Double(middle.1)), in: 2001)
        XCTAssertEqual(found, expected?.0)
        let early = await account.message(from: Date(timeIntervalSince1970: 1_400_000_000), in: 2001)
        XCTAssertNil(early, "no message until the end of that day")
    }

    // MARK: The quick switcher

    func testQuickSwitcherLists() {
        let switcher = QuickSwitcher(account: account, avatars: avatars, strings: Strings.shared)
        for id in [2005, 2003, 2002, 2001] as [Int64] { switcher.note(id) }
        func ids(_ items: [Value]) -> [String] { items.compactMap { if case let .record(fields) = $0 { return fields["id"]?.text } else { return nil } } }
        XCTAssertEqual(ids(switcher.items(query: "", found: [], top: [2002, 2004])), ["recently", "2002", "2003", "2005", "popular", "1000", "2004"])
        XCTAssertEqual(ids(switcher.items(query: "marina", found: [2001], top: [])), ["2001"])
        XCTAssertEqual(ids(switcher.items(query: "zzz", found: [], top: [])), ["empty"])
    }
}

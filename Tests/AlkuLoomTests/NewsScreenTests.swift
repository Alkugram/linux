@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient
import XCTest

/// News's screen over a stand-in TDLib, drawn by the Mac's own documents: rows, votes, hidden channels, what is read, the pill.
final class NewsScreenTests: XCTestCase {
    var server: FakeTDServer!, account: Account!, screen: NewsScreen!, home: LoomView!, reader: LoomView!, folder: URL!
    var waiting: [(Double, () -> Void)] = [], actions: [NewsScreen.Action] = [], isWatching = true, count = 40, now = 1000.0

    override func setUpWithError() throws {
        server = FakeTDServer()
        folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("news-\(UUID().uuidString)")
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        account.client.deliver = { $0() }
        account.client.tellsOthers = true
        for chat in [1, 2] as [Int64] {
            account.store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": chat, "is_channel": true, "status": ["@type": "chatMemberStatusLeft"],
                "usernames": ["@type": "usernames", "active_usernames": ["channel\(chat)"], "editable_username": "channel\(chat)"] as [String: Any]] as [String: Any]]))
            account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": chat, "title": "Channel \(chat)", "positions": [Any](),
                "type": ["@type": "chatTypeSupergroup", "supergroup_id": chat, "is_channel": true] as [String: Any]] as [String: Any]]))
        }
        account.store.apply(TDObject("updateOption", ["name": "is_newsfeed_available", "value": ["@type": "optionValueBoolean", "value": true] as [String: Any]]))
        server.on("getNewsfeed") { [unowned self] request in
            if request.int("limit") == 1 { return self.page([self.count]) }
            guard request.bool("from_read_position") else { return self.page([]) }
            return self.page(Array((1...self.count).reversed()))
        }
        server.on("getRecommendedNewsfeed") { [unowned self] request in
            request.bool("refresh") ? self.recommended(101...103) : self.server.requests("getRecommendedNewsfeed").count == 1 ? self.recommended(1...12) : self.recommended([])
        }
        server.on("searchRecommendedNewsfeed") { [unowned self] _ in self.recommended(201...202) }
        server.on("getNewsfeedInterestCategories", TDObject("newsfeedInterestCategories", ["categories": [
            ["@type": "newsfeedInterestCategory", "id": 7, "title": "Space", "emoji": "🪐", "custom_emoji_id": "0"] as [String: Any],
            ["@type": "newsfeedInterestCategory", "id": 8, "title": "Music", "emoji": "", "custom_emoji_id": "0"] as [String: Any]], "selected_category_ids": [8]]))

        let palette = try XCTUnwrap(Palette.builtIn("day")), strings = Strings(language: "en"), avatars = Avatars(account: account, palette: palette, scale: 1)
        let local = NewsLocal(url: folder.appendingPathComponent("news.json"))
        local.later = { [unowned self] in self.waiting.append(($0, $1)) }
        screen = NewsScreen(account: account, palette: palette, avatars: avatars, strings: strings, local: local)
        screen.after = { [unowned self] in self.waiting.append(($0, $1)) }
        screen.clock = { [unowned self] in self.now }
        screen.perform = { [unowned self] in self.actions.append($0) }
        screen.isWatching = { [unowned self] in self.isWatching }
        account.news.later = { [unowned self] in self.waiting.append(($0, $1)) }
        let theme = AppTheme(palette: palette, scale: 1).loomTheme
        func view(_ name: String, _ pane: NewsPane, _ names: [String], _ size: CGSize) throws -> LoomView {
            let libraries = Screens.declarations(names)
            SettingsUILibrary().install(into: libraries)
            pane.install(into: libraries)
            var context = LoomUIContext(theme: theme, localize: { strings($0) })
            context.libraries = libraries
            let view = LoomView(document: try Screens.compile(name, libraries: libraries), theme: theme, environment: AppEnvironment(strings: strings), frame: CGRect(origin: .zero, size: size), native: context, trust: .app,
                                hostTextRegistry: screen.pictures.texts.registry)
            view.install(libraries: libraries)
            pane.view = view
            pane.size = size
            view.onScroll = { [unowned pane] in pane.scrolled($0) }
            return view
        }
        home = try view("news.home", screen.home, ["newsHome", "newsList", "newsSearch", "ui"], CGSize(width: 360, height: 800))
        home.runtime.set("width", .double(360)); home.runtime.set("height", .double(800))
        screen.home.topInset = 136
        reader = try view("news.reader", screen.reader, ["newsHome", "newsList", "ui"], CGSize(width: 720, height: 800))
    }
    override func tearDownWithError() throws {
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl")
        for request in server.requests { XCTAssertEqual(schema.problems(request), [], request.type) }
        try? FileManager.default.removeItem(at: folder)
        LocalSettings.shared.set("alkugram.spyMode", nil)
    }

    private func message(_ id: Int) -> [String: Any] {
        ["@type": "message", "id": id << 20, "chat_id": id % 2 + 1, "date": 1_700_000_000 + id * 60, "is_channel_post": true,
         "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "post \(id)", "entities": [Any]()] as [String: Any]] as [String: Any]]
    }
    private func page(_ ids: [Int]) -> TDObject { TDObject("messages", ["total_count": ids.count, "messages": ids.map(message)]) }
    private func recommended(_ ids: some Collection<Int>) -> TDObject {
        TDObject("newsfeedRecommendations", ["recommendation_id": "5", "items": ids.enumerated().map { ["@type": "newsfeedItemMessage", "message": message($1), "recommendation_rank": $0] as [String: Any] }])
    }
    /// Runs what waits for up to `seconds`, and what that starts for the same time.
    private func pass(_ seconds: Double = 10) {
        for _ in 0..<12 {
            let due = waiting.filter { $0.0 <= seconds }
            guard !due.isEmpty else { return }
            waiting.removeAll { $0.0 <= seconds }
            for (_, run) in due.sorted(by: { $0.0 < $1.0 }) { run() }
        }
    }
    private func settle() { screen.update(); home.updateNow(); reader.updateNow(); LoomTransaction.flush(); home.layout(); reader.layout() }
    private func openTab(_ tab: Int) {
        if screen.tab == tab { screen.appear() } else { screen.select(tab) }
        account.client.onUpdate?(TDObject("updateNewsfeedReadPosition", ["chat_folder_id": 0, "read_position": ["@type": "newsfeedPosition", "date": 1_700_000_000 + 30 * 60, "chat_id": 1, "message_id": 30 << 20] as [String: Any]]))
        settle(); settle()
    }
    private func field(_ value: Value, _ name: String) -> Value { if case let .record(record) = value { return record[name] ?? .null }; return .null }
    private func kinds(_ pane: NewsPane, _ page: Int) -> [String] { pane.pages[page].rows.map(\.kind) }
    private func key(_ pane: NewsPane, _ page: Int, _ id: Int) throws -> Int { try XCTUnwrap(pane.pages[page].rows.first { $0.post?.messages.first?.id == Int64(id << 20) }?.key) }

    func testTheHomeShowsPostsAsTheMacMeasuresThem() throws {
        openTab(0)
        XCTAssertEqual(kinds(screen.home, 0), Array(repeating: "post", count: 12))
        let row = screen.home.pages[0].rows[0]
        XCTAssertEqual(field(row.value, "mode"), .string("compact"))
        XCTAssertEqual(field(row.value, "name"), .string("Channel 2"))
        // 12 + the header (18 at least) + 4 + one line of text + 12.
        XCTAssertGreaterThanOrEqual(row.height, 12 + 18 + 4 + 14 + 12)
        let element = try XCTUnwrap(home.element(id: "news_row_\(row.key)"))
        XCTAssertEqual(home.rect(of: element).height, row.height, accuracy: 0.6, "the document's row is as high as the record says")
        XCTAssertEqual(home.rect(of: element).minY, 136, accuracy: 0.6, "under the header")

        screen.setMode(1)
        settle()
        let open = screen.home.pages[0].rows[0]
        XCTAssertEqual(field(open.value, "mode"), .string("expanded"))
        XCTAssertEqual(home.rect(of: try XCTUnwrap(home.element(id: "news_row_\(open.key)"))).height, open.height, accuracy: 0.6)
    }

    func testTheReaderAndTheChannelListStandSideBySide() throws {
        screen.showsReader = true
        openTab(1)
        XCTAssertEqual(Set(kinds(screen.home, 1)), ["stub"], "the home lists channels")
        XCTAssertEqual(kinds(screen.reader, 1).count, 40)
        let row = screen.reader.pages[1].rows[3]
        XCTAssertFalse(field(field(row.value, "x"), "bar").isNull)
        let element = try XCTUnwrap(reader.element(id: "news_row_\(screen.reader.visible(1)[0].index < 40 ? screen.reader.pages[1].rows[screen.reader.visible(1)[0].index].key : row.key)"))
        XCTAssertEqual(reader.rect(of: element).height, screen.reader.pages[1].rows[screen.reader.visible(1)[0].index].height, accuracy: 0.6)
        // Its channel is the one the home list marks.
        XCTAssertFalse(field(screen.reader.reading, "identity").isNull)
        screen.reader.jump(to: "post_2_\(21 << 20)")
        settle()
        XCTAssertEqual(screen.reader.pages[1].rows[screen.reader.visible(1)[0].index].post?.message.id, 21 << 20)
        // It stays the marked one, short as it is, until the user scrolls on.
        screen.reader.track()
        XCTAssertEqual(field(screen.reader.reading, "identity"), .string("post_2_\(21 << 20)"))
        now += 2
        reader.scroll(try XCTUnwrap(reader.scrollElement(id: "feed1")), by: 300)
        settle()
        screen.reader.track()
        XCTAssertNotEqual(field(screen.reader.reading, "identity"), .string("post_2_\(21 << 20)"))
    }

    /// Added opens at the first unread post, and only what was on screen while the user looked is read.
    func testReadingAddedMovesTheMark() throws {
        openTab(1)
        XCTAssertEqual(screen.home.pages[1].rows[screen.home.visible(1)[0].index].post?.message.id, 31 << 20, "the oldest unread post is at the top")
        XCTAssertEqual(screen.home.unreadAbove(1), 9)
        isWatching = false
        pass()
        XCTAssertTrue(server.requests("readNewsfeed").isEmpty, "nobody looks")
        XCTAssertTrue(server.requests("viewMessages").isEmpty)
        isWatching = true
        screen.home.track()
        pass()
        let read = try XCTUnwrap(server.requests("readNewsfeed").last)
        XCTAssertEqual(read.object("position")?.int("message_id"), 31 << 20)
        XCTAssertEqual(read.int("chat_folder_id"), 0)
        XCTAssertFalse(server.requests("viewMessages").isEmpty)
        XCTAssertTrue(server.requests("viewMessages").allSatisfy { !$0.bool("force_read") && $0.object("source")?.type == "messageSourceNewsfeed" })
        XCTAssertTrue(screen.local.viewed.contains { $0.hasPrefix("post_") })

        screen.home.scrollToTop(1, animated: false)
        settle()
        screen.home.track()
        pass()
        XCTAssertEqual(server.requests("readNewsfeed").last?.object("position")?.int("message_id"), 40 << 20)
        settle()
        XCTAssertNil(screen.home.unreadAbove(1))
    }

    func testSpyModeReadsNothing() {
        account.client.holdsBack = { PrivacyGate.holdsBack($0, rules: ChatRules(.shared), myId: 1) }
        LocalSettings.shared.set("alkugram.spyMode", true)
        openTab(1)
        screen.home.track()
        pass()
        screen.feed.markAllRead()
        screen.act("openChannel", screen.addedPosts[0], scope: 1, isReader: false)
        pass()
        XCTAssertTrue(server.requests.allSatisfy { !["readNewsfeed", "viewMessages", "sendNewsfeedEvent"].contains($0.type) }, "\(server.requests.map(\.type))")
        XCTAssertEqual(screen.feed.added.readMark?.message, 30 << 20, "the mark on screen stays the server's")
        guard case .channel? = actions.last else { return XCTFail("the channel still opens") }
    }

    func testNotInterestedAsksAndHidesTheChannel() throws {
        openTab(0)
        let post = screen.posts(0)[0]
        screen.act("swipeNotInterested", post, scope: 0, isReader: false)
        settle()
        XCTAssertEqual(server.requests("setNewsfeedMessageInterest").map { $0.bool("is_interesting") }, [false])
        XCTAssertEqual(kinds(screen.home, 0)[0], "feedback")
        // Undo votes the other way and brings the post back.
        screen.undo(post.identity, morphs: true)
        settle()
        XCTAssertEqual(server.requests("setNewsfeedMessageInterest").map { $0.bool("is_interesting") }, [false, true])
        XCTAssertEqual(kinds(screen.home, 0)[0], "post")

        screen.act("swipeNotInterested", post, scope: 0, isReader: false)
        screen.choose(post.identity, hidesChannel: true)
        settle()
        XCTAssertEqual(field(screen.home.pages[0].rows[0].value, "phase"), .string("done"))
        XCTAssertEqual(screen.posts(0).count, 12, "the channel's others are still leaving")
        XCTAssertEqual(server.requests("sendNewsfeedEvent").last?.object("action")?.type, "newsfeedActionHideChat")
        pass()
        settle()
        XCTAssertTrue(screen.posts(0).allSatisfy { $0.chatId != post.chatId })
        XCTAssertEqual(screen.posts(0).count, 6)
        // It is kept: new posts of the channel do not come, and Feed Settings lists it.
        screen.refreshForYou(keepsPlace: false)
        settle()
        XCTAssertTrue(screen.posts(0).allSatisfy { $0.chatId != post.chatId })
        XCTAssertEqual(screen.hiddenPage("", 0).items.map(\.id), [post.chatId])
        XCTAssertEqual(NewsLocal(url: folder.appendingPathComponent("news.json")).state.hidden.map(\.id), [post.chatId])
        XCTAssertEqual(screen.feed.added.posts.count, 0)
        screen.setChannelHidden(post.chatId, false)
        XCTAssertEqual(screen.hiddenPage("", 0).count, 0)
    }

    func testAnInterestingPostIsLikedOnce() {
        openTab(0)
        let post = screen.posts(0)[1]
        screen.act("interesting", post, scope: 0, isReader: true)
        XCTAssertTrue(screen.local.likes(post.identity))
        screen.act("interesting", post, scope: 0, isReader: true)
        XCTAssertFalse(screen.local.likes(post.identity))
        XCTAssertEqual(server.requests("setNewsfeedMessageInterest").count, 1, "taking the heart back is nothing the server knows")
        screen.act("interesting", post, scope: 1, isReader: true)
        XCTAssertEqual(server.requests("setNewsfeedMessageInterest").count, 1, "Added has no votes")
    }

    func testNewPostsWaitAboveForTheUser() throws {
        openTab(0)
        let scroll = try XCTUnwrap(home.scrollElement(id: "feed0"))
        home.scroll(scroll, by: 120)
        settle()
        let before = try XCTUnwrap(screen.home.place(0))
        screen.refreshForYou(keepsPlace: true)
        settle()
        XCTAssertEqual(server.requests("getRecommendedNewsfeed").filter { $0.bool("refresh") }.count, 1)
        XCTAssertEqual(screen.posts(0).count, 15)
        let after = try XCTUnwrap(screen.home.place(0))
        XCTAssertEqual(after.key, before.key, "the post being read stays")
        XCTAssertEqual(after.offset, before.offset, accuracy: 1)
        XCTAssertEqual(screen.home.unreadAbove(0), 0)
        screen.openNewPosts(0)
        XCTAssertNil(screen.home.unreadAbove(0))
    }

    func testTopicsAreSavedOnceAfterASecond() {
        openTab(0)
        screen.toggleInterest(7)
        screen.toggleInterest(8)
        XCTAssertEqual(screen.feed.selectedInterests, [7])
        XCTAssertTrue(server.requests("setNewsfeedInterestCategories").isEmpty)
        pass()
        XCTAssertEqual(server.requests("setNewsfeedInterestCategories").map { $0.ints("category_ids") }, [[7]])
    }

    func testSearchingInTheReader() {
        screen.showsReader = true
        openTab(0)
        screen.reader.showSearch(true, animated: false)
        screen.find("loom")
        pass(0.4)
        settle()
        XCTAssertEqual(server.requests("searchRecommendedNewsfeed").map { $0.string("query") }, ["loom"])
        XCTAssertEqual(kinds(screen.reader, 0), ["post", "post"])
        screen.reader.showSearch(false, animated: false)
        settle()
        XCTAssertEqual(kinds(screen.reader, 0).count, 12)
    }

    func testPullingDownRefreshes() {
        openTab(0)
        XCTAssertFalse(screen.home.pull(-10, ended: false), "scrolling on is not a pull")
        XCTAssertTrue(screen.home.pull(40, ended: false))
        XCTAssertTrue(screen.home.pull(0, ended: true))
        XCTAssertEqual(server.requests("getRecommendedNewsfeed").count, 1, "too short")
        XCTAssertTrue(screen.home.pull(100, ended: false))
        XCTAssertEqual(screen.home.pages[0].refresh.phase, "pull")
        XCTAssertTrue(screen.home.pull(0, ended: true))
        XCTAssertEqual(screen.home.pages[0].refresh.phase, "loading")
        XCTAssertEqual(server.requests("getRecommendedNewsfeed").last?.bool("refresh"), true)
        pass()
        XCTAssertEqual(screen.home.pages[0].refresh.phase, "idle")
    }

    func testTheMenuFollowsTheChannel() throws {
        openTab(0)
        func ids(_ post: NewsPost) -> [String] { screen.menu(post, key: 1, scope: 0, isReader: false).compactMap { field($0, "id").asList?.first?.asString } }
        let post = screen.posts(0)[0]
        XCTAssertEqual(ids(post), ["displayMode", "open", "forward", "interesting", "notInterested", "openChannel", "hideFromForYou", "copyLink", "addToChats", "addToNews"])
        XCTAssertEqual(screen.link(post), "https://t.me/channel2/1")
        account.store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 2, "is_channel": true, "is_hidden_from_chat_lists": true, "status": ["@type": "chatMemberStatusMember"]] as [String: Any]]))
        XCTAssertEqual(ids(post).suffix(2), ["addToChats", "removeFromNews"])
        XCTAssertNil(screen.link(post))
    }

    func testTheSettingsReachTheFeed() {
        openTab(1)
        server.reset()
        screen.setFolders([3, 5])
        XCTAssertEqual(screen.local.state.folder, 5, "TDLib's feed is of one folder")
        XCTAssertEqual(server.requests("getNewsfeed").first?.int("chat_folder_id"), 5)
        screen.setFolders([])
        XCTAssertEqual(screen.feed.folder, 0)
        XCTAssertEqual(screen.languages.first?.code, "en")
    }
}

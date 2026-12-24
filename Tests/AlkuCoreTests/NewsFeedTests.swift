@testable import AlkuCore
import Foundation
import TDClient
import XCTest

/// News over a stand-in TDLib: the exact requests, paging both ways, albums and repeated posts, the read mark.
final class NewsFeedTests: XCTestCase {
    var server: FakeTDServer!, account: Account!, news: NewsFeed!, folder: URL!
    var waiting: [() -> Void] = []

    override func setUp() {
        server = FakeTDServer()
        folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("news-\(UUID().uuidString)")
        make()
    }
    private func make() {
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        account.client.deliver = { $0() }
        account.client.tellsOthers = true
        news = account.news
        news.later = { [unowned self] _, run in self.waiting.append(run) }
        option("is_newsfeed_available", true)
    }
    override func tearDownWithError() throws {
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl")
        for request in server.requests { XCTAssertEqual(schema.problems(request), [], request.type) }
        try? FileManager.default.removeItem(at: folder)
    }

    private func option(_ name: String, _ on: Bool) {
        account.store.apply(TDObject("updateOption", ["name": name, "value": ["@type": "optionValueBoolean", "value": on] as [String: Any]]))
    }
    private func message(_ id: Int, chat: Int = -1001, album: Int = 0) -> [String: Any] {
        ["@type": "message", "id": id, "chat_id": chat, "date": 1000 + id, "is_channel_post": true, "media_album_id": String(album),
         "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "post \(id)", "entities": [Any]()] as [String: Any]] as [String: Any]]
    }
    private func messages(_ list: [[String: Any]]) -> TDObject { TDObject("messages", ["total_count": list.count, "messages": list]) }
    private func recommendations(_ id: Int, _ items: [[String: Any]]) -> TDObject { TDObject("newsfeedRecommendations", ["recommendation_id": String(id), "items": items]) }
    private func item(_ id: Int, rank: Int, chat: Int = -1001, album: Int = 0) -> [String: Any] { ["@type": "newsfeedItemMessage", "message": message(id, chat: chat, album: album), "recommendation_rank": rank] }
    private func position(_ id: Int, chat: Int = -1001) -> [String: Any] { ["@type": "newsfeedPosition", "date": 1000 + id, "chat_id": chat, "message_id": id] }
    private var ids: [Int64] { news.added.posts.map { $0.messages[0].id } }

    func testTheOptionsDecideWhoHasNews() {
        XCTAssertTrue(news.isAvailable)
        option("need_premium_for_newsfeed", true)
        XCTAssertFalse(news.isAvailable)
        option("is_premium", true)
        XCTAssertTrue(news.isAvailable)
        option("is_newsfeed_available", false)
        XCTAssertFalse(news.isAvailable)
        news.loadAdded(); news.loadForYou(); news.loadInterests(); news.search("x") { _ in }
        XCTAssertTrue(server.requests.isEmpty, "without News nothing is asked for")
    }

    func testAddedPagesBothWays() {
        // 100 posts, the 50th read; the server gives at most 10 at a time.
        server.on("getNewsfeed") { [unowned self] request in
            let from = request.bool("from_read_position") ? 50 : Int(request.object("from_position")?.int("message_id") ?? 100)
            let up = min(5, -Int(request.int("offset") ?? 0)), limit = Int(request.int("limit") ?? 0)
            let top = min(100, from + up)
            return self.messages((max(1, top - min(limit, 10) + 1)...top).reversed().map { self.message($0) })
        }
        news.loadAdded()
        account.client.onUpdate?(TDObject("updateNewsfeedReadPosition", ["chat_folder_id": 0, "read_position": position(50)]))
        let first = server.requests("getNewsfeed")
        XCTAssertEqual(first.count, 2)
        XCTAssertTrue(first[0].bool("from_read_position"))
        XCTAssertEqual(first[0].int("offset"), -50); XCTAssertEqual(first[0].int("limit"), 100); XCTAssertNil(first[0].object("from_position"))
        XCTAssertFalse(first[1].bool("from_read_position")); XCTAssertEqual(first[1].int("limit"), 1)
        XCTAssertEqual(ids, Array((46...55).reversed()))
        XCTAssertTrue(news.added.hasNewer, "the newest post is not loaded")
        XCTAssertEqual(news.added.firstUnread?.messages[0].id, 51)

        server.reset()
        news.loadNewer()
        XCTAssertEqual(server.requests[0].object("from_position")?.int("message_id"), 55)
        XCTAssertEqual(server.requests[0].int("offset"), -40); XCTAssertEqual(server.requests[0].int("limit"), 40)
        XCTAssertEqual(ids, Array((46...60).reversed()), "what the page repeats is there once")
        news.loadOlder()
        XCTAssertEqual(server.requests[1].object("from_position")?.int("message_id"), 46); XCTAssertEqual(server.requests[1].int("offset"), 0)
        XCTAssertEqual(ids, Array((37...60).reversed()))
        for _ in 0..<20 { news.loadNewer(); news.loadOlder() }
        XCTAssertEqual(ids, Array((1...100).reversed()))
        XCTAssertFalse(news.added.hasNewer); XCTAssertFalse(news.added.hasOlder)
        let count = server.requests.count
        news.loadNewer(); news.loadOlder()
        XCTAssertEqual(server.requests.count, count, "both ends are reached")
    }

    func testJumpToNewestReplacesTheWindow() {
        server.on("getNewsfeed") { [unowned self] in self.messages($0.bool("from_read_position") ? [self.message(5)] : [self.message(90), self.message(89)]) }
        news.loadAdded()
        account.client.onUpdate?(TDObject("updateNewsfeedReadPosition", ["chat_folder_id": 0, "read_position": position(4)]))
        let generation = news.added.generation
        news.jumpToNewest()
        XCTAssertEqual(ids, [90, 89]); XCTAssertGreaterThan(news.added.generation, generation)
        XCTAssertFalse(news.added.opensAtUnread); XCTAssertEqual(news.added.readMark?.message, 4)
    }

    func testAnAlbumAcrossTwoPagesIsOnePost() {
        server.on("getNewsfeed") { [unowned self] request in
            request.object("from_position") == nil ? self.messages([self.message(9), self.message(8, album: 7)]) : self.messages([self.message(8, album: 7), self.message(7, album: 7), self.message(6, chat: -1002, album: 7)])
        }
        news.loadAdded(); news.loadOlder()
        XCTAssertEqual(news.added.posts.map(\.identity), ["post_-1001_9", "album_-1001_7", "album_-1002_7"])
        XCTAssertEqual(news.added.posts[1].messages.map(\.id), [7, 8])
    }

    func testAFolderAndALateAnswer() {
        server.hold("getNewsfeed")
        news.loadAdded()
        news.setFolder(3)
        server.release("getNewsfeed", messages([message(1)]))
        XCTAssertTrue(news.added.posts.isEmpty, "the other folder's posts come too late")
        server.on("getNewsfeed", messages([message(2)]))
        news.loadAdded()
        XCTAssertEqual(server.requests.last?.int("chat_folder_id"), 3)
        XCTAssertEqual(ids, [2])
        account.client.onUpdate?(TDObject("updateNewsfeedReadPosition", ["chat_folder_id": 0, "read_position": position(1)]))
        XCTAssertNil(news.added.readMark, "another feed's mark")
    }

    func testAnErrorIsShownAndRetried() {
        server.fail("getNewsfeed", "Timeout")
        news.loadAdded()
        XCTAssertTrue(news.added.hasError); XCTAssertFalse(news.added.isLoading)
        server.on("getNewsfeed", messages([message(2)]))
        news.loadAdded()
        XCTAssertFalse(news.added.hasError); XCTAssertEqual(ids, [2])
    }

    func testTheReadMarkGoesOutOnceAndOnlyForward() {
        server.on("getNewsfeed", messages([message(9), message(8), message(7)]))
        news.loadAdded()
        account.client.onUpdate?(TDObject("updateNewsfeedReadPosition", ["chat_folder_id": 0, "read_position": position(6)]))
        for id in [7, 8, 7] { news.markRead(news.added.posts.first { $0.messages[0].id == id }!.position) }
        XCTAssertTrue(server.requests("readNewsfeed").isEmpty, "waits a little")
        waiting.forEach { $0() }; waiting = []
        XCTAssertEqual(server.requests("readNewsfeed").map { $0.object("position")?.int("message_id") }, [8])
        news.markAllRead(); waiting.forEach { $0() }
        XCTAssertEqual(server.requests("readNewsfeed").last?.object("position")?.int("message_id"), 9)
        XCTAssertNil(news.added.firstUnread)
    }

    func testNothingIsToldWhenHeldBack() {
        server.on("getNewsfeed", messages([message(9), message(8)]))
        news.loadAdded()
        account.client.onUpdate?(TDObject("updateNewsfeedReadPosition", ["chat_folder_id": 0, "read_position": position(8)]))
        for quiet in [{ self.account.client.tellsOthers = false }, { self.account.client.tellsOthers = true; self.account.client.holdsBack = { _ in true } }] {
            quiet()
            news.markAllRead(); news.view(news.added.posts); news.report(.openChat, news.added.posts[0])
            waiting.forEach { $0() }
        }
        XCTAssertEqual(Set(server.requests.map(\.type)), ["getNewsfeed"])
        XCTAssertEqual(news.added.readMark?.message, 8, "the mark stays where the server's is")
    }

    func testViewsAreCountedOnce() {
        news.view([NewsPost([HistoryMessage(TDObject(message(1))), HistoryMessage(TDObject(message(2)))])])
        news.view([NewsPost([HistoryMessage(TDObject(message(2)))]), NewsPost([HistoryMessage(TDObject(message(3)))])])
        let requests = server.requests("viewMessages")
        XCTAssertEqual(requests.map { $0.ints("message_ids") }, [[1, 2], [3]])
        XCTAssertEqual(requests[0].object("source")?.type, "messageSourceNewsfeed"); XCTAssertFalse(requests[0].bool("force_read"))
    }

    func testForYou() {
        server.on("getRecommendedNewsfeed", recommendations(11, [item(5, rank: 1), ["@type": "newsfeedItemInterestCategories"],
            ["@type": "newsfeedItemMessageAlbum", "messages": [message(6, album: 2), message(7, album: 2)], "first_recommendation_rank": 2]]))
        news.openForYou()
        XCTAssertEqual(server.requests[0].int("limit"), 100); XCTAssertFalse(server.requests[0].bool("refresh"))
        XCTAssertEqual(news.forYou.items.map { $0.post?.identity }, ["post_-1001_5", nil, "album_-1001_2"])
        XCTAssertEqual(news.forYou.posts[1].ranks, [6: 2, 7: 3])

        server.on("getRecommendedNewsfeed", recommendations(12, [item(5, rank: 1), item(8, rank: 2)]))
        news.loadForYou()
        XCTAssertEqual(server.requests.last?.int("limit"), 40)
        XCTAssertEqual(news.forYou.posts.count, 3, "a known post is not shown twice")
        news.loadForYou()
        XCTAssertTrue(news.forYou.isExhausted)
        let count = server.requests.count
        news.loadForYou()
        XCTAssertEqual(server.requests.count, count, "nothing new came: it does not ask again by itself")

        server.on("getRecommendedNewsfeed", recommendations(13, [item(20, rank: 1), item(5, rank: 2), ["@type": "newsfeedItemInterestCategories"]]))
        var fresh: [NewsPost] = []
        news.refreshForYou { fresh = $0 }
        XCTAssertTrue(server.requests.last?.bool("refresh") == true)
        XCTAssertEqual(fresh.map(\.identity), ["post_-1001_20"])
        XCTAssertEqual(news.forYou.items.map { $0.post?.identity }, ["post_-1001_20", "post_-1001_5", nil, "album_-1001_2", "post_-1001_8"])
        XCTAssertEqual(news.forYou.posts[1].recommendation, 13); XCTAssertFalse(news.forYou.isExhausted)
    }

    func testForYouOpensWithWhatItShowed() {
        server.on("getRecommendedNewsfeed", recommendations(11, [item(5, rank: 1), item(6, rank: 2, chat: -1002)]))
        news.openForYou()
        server.reset()
        server.on("getMessages") { [unowned self] request in self.messages(request.ints("message_ids").map { self.message(Int($0), chat: Int(request.int("chat_id")!)) }) }
        make()
        news.openForYou()
        XCTAssertEqual(news.forYou.posts.map(\.identity), ["post_-1001_5", "post_-1002_6"])
        XCTAssertEqual(news.forYou.posts[1].ranks, [6: 2]); XCTAssertEqual(news.forYou.posts[1].recommendation, 11)
        XCTAssertTrue(server.requests("getRecommendedNewsfeed").isEmpty)
    }

    func testSearch() {
        server.on("searchRecommendedNewsfeed", recommendations(1, [item(5, rank: 1), item(6, rank: 2)]))
        var found: [NewsPost]?
        news.search("space") { found = $0 }
        XCTAssertEqual(found?.count, 2); XCTAssertEqual(server.requests[0].string("query"), "space")
        server.fail("searchRecommendedNewsfeed", "x")
        news.search("space") { found = $0 }
        XCTAssertNil(found)
    }

    func testInterestsVotesAndEvents() {
        server.on("getNewsfeedInterestCategories", TDObject("newsfeedInterestCategories", ["categories": [["@type": "newsfeedInterestCategory", "id": 3, "title": "Science", "emoji": "🔬", "custom_emoji_id": "0"]], "selected_category_ids": [3]]))
        news.loadInterests()
        XCTAssertEqual(news.interests.map(\.title), ["Science"]); XCTAssertEqual(news.selectedInterests, [3])
        news.setInterests([])
        XCTAssertEqual(server.requests.last?.ints("category_ids"), [])
        server.fail("setNewsfeedInterestCategories", "x")
        news.setInterests([3])
        XCTAssertEqual(news.selectedInterests, [], "refused: the old choice is back")

        let post = NewsPost([HistoryMessage(TDObject(message(5)))], recommendation: 11, ranks: [5: 4])
        server.hold("setNewsfeedMessageInterest")
        news.vote(post, interesting: true); news.vote(post, interesting: false)
        XCTAssertEqual(server.requests("setNewsfeedMessageInterest").count, 1, "one at a time")
        server.release("setNewsfeedMessageInterest", TDObject("ok"))
        XCTAssertEqual(server.requests("setNewsfeedMessageInterest").map { $0.bool("is_interesting") }, [true, false])
        news.report(.copyLink, post); news.report(.hideChat, post)
        let events = server.requests("sendNewsfeedEvent")
        XCTAssertEqual(events.map { $0.int("message_id") }, [5, 0])
        XCTAssertEqual(events[0].object("recommendation")?.int("rank"), 4)
        news.setOnlyInNews(-1001, true)
        XCTAssertTrue(server.requests("toggleChatIsHiddenFromChatLists")[0].bool("is_hidden_from_chat_lists"))
    }

    func testChangesOfAPostAndItsDeletion() {
        server.on("getNewsfeed", messages([message(9), message(8)]))
        server.on("getMessage") { [unowned self] _ in var new = self.message(9); new["content"] = ["@type": "messageText", "text": ["@type": "formattedText", "text": "edited", "entities": [Any]()] as [String: Any]] as [String: Any]; return TDObject(new) }
        news.loadAdded()
        account.client.onUpdate?(TDObject("updateMessageEdited", ["chat_id": -1001, "message_id": 9]))
        account.client.onUpdate?(TDObject("updateMessageEdited", ["chat_id": -1001, "message_id": 1]))
        XCTAssertEqual(server.requests("getMessage").count, 1)
        XCTAssertEqual(news.added.posts[0].message.text, "edited")
        account.client.onUpdate?(TDObject("updateDeleteMessages", ["chat_id": -1001, "message_ids": [9], "is_permanent": true]))
        XCTAssertEqual(ids, [8])
    }
}

@testable import AlkuCore
import TDClient
import XCTest

final class StoryStoreTests: XCTestCase {
    private func active(_ chat: Int64, order: Int64, read: Int, ids: [Int], list: String = "storyListMain", close: Set<Int> = []) -> TDObject {
        TDObject("updateChatActiveStories", ["active_stories": [
            "@type": "chatActiveStories", "chat_id": chat, "list": ["@type": list], "order": String(order), "max_read_story_id": read,
            "stories": ids.map { ["@type": "storyInfo", "story_id": $0, "date": 100 + $0, "is_for_close_friends": close.contains($0), "is_live": false] },
        ]])
    }

    func testListsAreOrderedByOrderThenChat() {
        let store = StoryStore()
        store.apply(active(1, order: 5, read: 0, ids: [1]))
        store.apply(active(2, order: 9, read: 0, ids: [1]))
        store.apply(active(3, order: 9, read: 0, ids: [1]))
        store.apply(active(4, order: 0, read: 0, ids: [1]))
        store.apply(active(5, order: 7, read: 0, ids: [1], list: "storyListArchive"))
        XCTAssertEqual(store.list(.main).map(\.chatId), [3, 2, 1])
        XCTAssertEqual(store.list(.archive).map(\.chatId), [5])
    }

    func testRingAndStart() {
        let store = StoryStore()
        store.apply(active(1, order: 5, read: 11, ids: [10, 11, 12, 14], close: [14]))
        let entry = store.active[1]!
        XCTAssertEqual(entry.ring, StoryRingState(total: 4, unseen: 2, closeFriends: true))
        XCTAssertEqual(entry.ring.rowName(), "chatlist-ring:4:2:1")
        XCTAssertEqual(entry.ring.rowName(forum: true), "chatlist-ring:4:2:1f")
        XCTAssertEqual(entry.startIndex, 2)
        store.markSeen(1, 14)
        XCTAssertEqual(store.active[1]!.ring, StoryRingState(total: 4, unseen: 0))
        XCTAssertEqual(store.active[1]!.startIndex, 0)
    }

    func testDeletingTheLastStoryRemovesTheRing() {
        let store = StoryStore()
        store.apply(active(1, order: 5, read: 0, ids: [1]))
        store.apply(TDObject("updateStory", ["story": ["@type": "story", "id": 1, "poster_chat_id": 1]]))
        XCTAssertNotNil(store.story(1, 1))
        store.apply(TDObject("updateStoryDeleted", ["story_poster_chat_id": 1, "story_id": 1]))
        XCTAssertNil(store.story(1, 1))
        XCTAssertNil(store.active[1])
    }

    func testRingFallsBackToTheUsersState() {
        let account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory, testDC: true, credentials: .tdlibSampleForTestDC))
        account.store.apply(TDObject("updateUser", ["user": ["@type": "user", "id": 7, "active_story_state": ["@type": "activeStoryStateUnread"]]]))
        account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": 7, "type": ["@type": "chatTypePrivate", "user_id": 7]]]))
        XCTAssertEqual(account.storyRing(7), StoryRingState(total: 1, unseen: 1))
        XCTAssertNil(account.storyRing(8))
        account.store.apply(TDObject("updateOption", ["name": "my_id", "value": ["@type": "optionValueInteger", "value": "7"]]))
        XCTAssertNil(account.storyRing(7))
    }
}

final class StoryItemTests: XCTestCase {
    private func story(_ content: [String: Any], _ more: [String: Any] = [:]) -> TDObject {
        var fields: [String: Any] = ["poster_chat_id": 7, "id": 3, "date": 100, "content": content]
        for (key, value) in more { fields[key] = value }
        return TDObject("story", fields)
    }

    func testPhotoTakesTheLargestFittingSize() {
        func size(_ w: Int) -> [String: Any] { ["@type": "photoSize", "width": w, "height": w * 16 / 9, "photo": ["@type": "file", "id": w]] }
        let item = StoryItem(story(["@type": "storyContentPhoto", "photo": ["@type": "photo", "sizes": [size(320), size(2560), size(1080)]]]))
        XCTAssertEqual(item?.file?.int("id"), 1080)
        XCTAssertEqual(item?.duration, 7)
        XCTAssertEqual(item?.privacy, .everyone)
    }

    func testVideoPrivacyAndCounts() {
        let item = StoryItem(story(["@type": "storyContentVideo", "video": ["@type": "storyVideo", "duration": 12.5, "width": 720, "height": 1280]], [
            "privacy_settings": ["@type": "storyPrivacySettingsCloseFriends"], "can_be_replied": true,
            "interaction_info": ["@type": "storyInteractionInfo", "view_count": 9, "reaction_count": 2],
        ]))
        XCTAssertEqual(item?.duration, 12.5)
        XCTAssertEqual(item?.privacy, .closeFriends)
        XCTAssertEqual(item?.canReply, true)
        XCTAssertEqual(item?.views, 9)
        XCTAssertEqual(item?.reactions, 2)
    }

    func testAreaIsPlacedByItsCentre() {
        let area = StoryArea(TDObject("storyArea", [
            "position": ["@type": "areaPosition", "x_percentage": 50.0, "y_percentage": 25.0, "width_percentage": 20.0, "height_percentage": 10.0],
            "type": ["@type": "storyAreaTypeLink", "url": "https://example.org"],
        ]))
        let rect = area?.rect(width: 360, height: 640)
        XCTAssertEqual(rect?.x, 144)
        XCTAssertEqual(rect?.y, 128)
        XCTAssertEqual(rect?.width, 72)
        XCTAssertEqual(area?.kind, .link("https://example.org"))
    }
}

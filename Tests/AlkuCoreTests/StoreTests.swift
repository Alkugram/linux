import AlkuCore
import TDClient
import XCTest

final class StoreTests: XCTestCase {
    private func update(_ json: String) -> TDObject { TDObject.parse(json)! }

    private func newChat(_ id: Int64, _ title: String, order: String, pinned: Bool = false) -> TDObject {
        update("""
        {"@type":"updateNewChat","chat":{"@type":"chat","id":\(id),"title":"\(title)","type":{"@type":"chatTypePrivate","user_id":\(id)},
         "unread_count":2,"positions":[{"@type":"chatPosition","list":{"@type":"chatListMain"},"order":"\(order)","is_pinned":\(pinned)}],
         "notification_settings":{"@type":"chatNotificationSettings","mute_for":0}}}
        """)
    }

    func testMainListFollowsOrderAndDropsZero() {
        let store = Store()
        store.apply(newChat(1, "A", order: "100"))
        store.apply(newChat(2, "B", order: "300"))
        store.apply(newChat(3, "C", order: "9223372036854775000", pinned: true))
        XCTAssertEqual(store.mainList, [3, 2, 1])
        XCTAssertTrue(store.isPinned(3))

        store.apply(update(#"{"@type":"updateChatPosition","chat_id":1,"position":{"@type":"chatPosition","list":{"@type":"chatListMain"},"order":"500","is_pinned":false}}"#))
        XCTAssertEqual(store.mainList, [3, 1, 2])

        store.apply(update(#"{"@type":"updateChatPosition","chat_id":2,"position":{"@type":"chatPosition","list":{"@type":"chatListMain"},"order":"0","is_pinned":false}}"#))
        XCTAssertEqual(store.mainList, [3, 1])
    }

    func testAskedAgainTheListFollowsHiddenChats() {
        let store = Store()
        store.apply(newChat(1, "A", order: "100"))
        store.apply(newChat(2, "B", order: "300"))
        XCTAssertEqual(store.mainList, [2, 1])
        store.veil.set(hidden: [2], open: nil)
        XCTAssertEqual(store.mainList, [1])
        store.veil.set(hidden: [2], open: [2])
        XCTAssertEqual(store.everydayList(.main), [1])
        store.veil.set(hidden: [], open: nil)
        XCTAssertEqual(store.mainList, [2, 1])
        store.veil = TDVeil()
        store.veil.set(hidden: [1], open: nil)
        XCTAssertEqual(store.mainList, [2])
    }

    func testArchivePositionsDoNotTouchMainList() {
        let store = Store()
        store.apply(newChat(1, "A", order: "100"))
        store.apply(update(#"{"@type":"updateChatPosition","chat_id":1,"position":{"@type":"chatPosition","list":{"@type":"chatListArchive"},"order":"0","is_pinned":false}}"#))
        XCTAssertEqual(store.mainList, [1])
    }

    func testReadInboxAndTitle() {
        let store = Store()
        store.apply(newChat(7, "Old", order: "1"))
        XCTAssertEqual(store.chats[7]?.unreadCount, 2)
        store.apply(update(#"{"@type":"updateChatReadInbox","chat_id":7,"last_read_inbox_message_id":5,"unread_count":0}"#))
        store.apply(update(#"{"@type":"updateChatTitle","chat_id":7,"title":"New"}"#))
        XCTAssertEqual(store.chats[7]?.unreadCount, 0)
        XCTAssertEqual(store.chats[7]?.title, "New")
    }

    func testInt64AsStringAndPreview() {
        let message = update(#"{"@type":"message","id":"1048576","content":{"@type":"messageText","text":{"@type":"formattedText","text":"hi"}}}"#)
        XCTAssertEqual(message.int("id"), 1_048_576)
        XCTAssertEqual(MessagePreview.text(message), "hi")
    }
}

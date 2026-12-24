@testable import AlkuCore
import Foundation
import TDClient
import XCTest

/// Topics of a forum, of a channel's direct messages and of Saved Messages, as the updates make them.
final class TopicStoreTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var topics: TopicStore { account.topics }
    let forum: Int64 = -400, direct: Int64 = -500

    override func setUp() {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        client.deliver = { $0() }
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("topicstore-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        account.topics.refreshDelay = 0
        server.push(TDObject("updateOption", ["name": "my_id", "value": ["@type": "optionValueInteger", "value": "1"]]))
        for (id, group, flag) in [(forum, 4, "is_forum"), (direct, 5, "is_administered_direct_messages_group")] {
            server.push(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": group, flag: true]]))
            server.push(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": id, "title": "c", "type": ["@type": "chatTypeSupergroup", "supergroup_id": group]]]))
        }
    }

    func message(_ id: Int64, _ topic: Int, date: Int, outgoing: Bool = false) -> [String: Any] {
        ["@type": "message", "id": id << 20, "chat_id": forum, "date": date, "is_outgoing": outgoing, "topic_id": ["@type": "messageTopicForum", "forum_topic_id": topic],
         "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "m\(id)"]]]
    }

    func topic(_ id: Int, date: Int, unread: Int = 0, pinned: Bool = false) -> [String: Any] {
        ["@type": "forumTopic", "info": ["@type": "forumTopicInfo", "chat_id": forum, "forum_topic_id": id, "name": "t\(id)", "is_general": id == 1],
         "order": String(Int64(date) << 32), "unread_count": unread, "is_pinned": pinned, "last_message": message(Int64(id), id, date: date), "last_read_inbox_message_id": 0]
    }

    func forumTopics(_ list: [[String: Any]], next: Int = 0) -> TDObject {
        TDObject("forumTopics", ["total_count": 9, "topics": list, "next_offset_date": next, "next_offset_message_id": next, "next_offset_forum_topic_id": next])
    }

    var names: [String] { topics.topics(forum).map(\.name) }

    @MainActor func testAForumsPagesAndUpdates() async throws {
        server.on("getForumTopics") { [self] in $0.int("offset_date") == 0 ? forumTopics([topic(3, date: 10, pinned: true), topic(4, date: 90), topic(5, date: 80, unread: 1)], next: 80) : forumTopics([topic(6, date: 70)]) }
        await topics.open(forum)
        await topics.open(forum)
        XCTAssertEqual(server.requests("getForumTopics").count, 1, "asked for once")
        XCTAssertEqual(names, ["t3", "t4", "t5"], "pinned first, then the latest")
        XCTAssertTrue(topics.hasMore(forum))
        await topics.loadMore(forum)
        XCTAssertFalse(topics.hasMore(forum))
        XCTAssertEqual(server.requests("getForumTopics").last?.int("offset_forum_topic_id"), 80)
        for request in server.requests("getForumTopics") { XCTAssertEqual(TDSchema.shared?.problems(request), []) }
        // A new message counts and moves its topic up; an own one does not count.
        server.push(TDObject("updateNewMessage", ["message": message(100, 6, date: 100)]))
        XCTAssertEqual(names, ["t3", "t6", "t4", "t5"])
        XCTAssertEqual(topics.topic(forum, .forum(6))?.unread, 1)
        server.push(TDObject("updateNewMessage", ["message": message(101, 6, date: 101, outgoing: true)]))
        XCTAssertEqual(topics.topic(forum, .forum(6))?.unread, 1)
        // Read to its end elsewhere: nothing is unread.
        server.push(TDObject("updateForumTopic", ["chat_id": forum, "forum_topic_id": 6, "is_pinned": false, "last_read_inbox_message_id": Int64(101) << 20]))
        XCTAssertEqual(topics.topic(forum, .forum(6))?.unread, 0)
        // Renamed and closed.
        server.push(TDObject("updateForumTopicInfo", ["info": ["@type": "forumTopicInfo", "chat_id": forum, "forum_topic_id": 4, "name": "new", "is_closed": true]]))
        XCTAssertEqual(topics.topic(forum, .forum(4))?.name, "new")
        XCTAssertEqual(topics.topic(forum, .forum(4))?.isClosed, true)
        topics.remove(forum, .forum(4))
        XCTAssertEqual(names, ["t3", "t6", "t5"])
    }

    func testAnUnknownTopicIsAskedForOnce() {
        server.on("getForumTopic") { [self] in TDObject(topic(Int($0.int("forum_topic_id") ?? 0), date: 5)) }
        XCTAssertNil(topics.topic(forum, .forum(7)))
        _ = topics.forumTopic(forum, 7)
        XCTAssertEqual(topics.forumTopic(forum, 7)?.name, "t7")
        XCTAssertEqual(server.requests("getForumTopic").count, 1)
        server.fail("getForumTopic", "TOPIC_ID_INVALID")
        for _ in 0..<3 { XCTAssertNil(topics.forumTopic(forum, 8)) }
        XCTAssertEqual(server.requests("getForumTopic").count, 2)
    }

    func testPeopleWritingToAChannelAndSavedChats() {
        func push(_ id: Int64, order: Int, marked: Bool = false) {
            server.push(TDObject("updateDirectMessagesChatTopic", ["topic": ["@type": "directMessagesChatTopic", "chat_id": direct, "id": id, "sender_id": ["@type": "messageSenderUser", "user_id": id],
                                                                             "order": String(order), "unread_count": 2, "is_marked_as_unread": marked]]))
        }
        push(7, order: 5)
        push(8, order: 9, marked: true)
        XCTAssertEqual(topics.kind(direct), .directMessages)
        XCTAssertEqual(topics.topics(direct).map(\.peer), [.user(8), .user(7)])
        XCTAssertTrue(topics.topics(direct)[0].isMarkedUnread)
        push(8, order: 0)
        XCTAssertEqual(topics.topics(direct).map(\.peer), [.user(7)], "order 0: not in the list")
        XCTAssertEqual(topics.kind(1), .saved)
        for (id, type) in [(1, ["@type": "savedMessagesTopicTypeMyNotes"]), (2, ["@type": "savedMessagesTopicTypeSavedFromChat", "chat_id": 7])] as [(Int, [String: Any])] {
            server.push(TDObject("updateSavedMessagesTopic", ["topic": ["@type": "savedMessagesTopic", "id": id, "type": type, "is_pinned": id == 1, "order": String(id)]]))
        }
        XCTAssertEqual(topics.topics(1).map(\.peer), [.myNotes, .chat(7)])
    }

    func testWhoMayDoWhat() {
        func rights(_ status: [String: Any]) -> TopicRights {
            server.push(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 4, "is_forum": true, "status": status]]))
            return TopicRights(account.store, forum)
        }
        var closed = TopicSummary(chatId: forum, topic: .forum(3))
        closed.isClosed = true
        let member = rights(["@type": "chatMemberStatusMember"])
        XCTAssertFalse(member.canWrite(closed))
        XCTAssertFalse(member.canEdit(closed))
        closed.isOutgoing = true
        XCTAssertTrue(member.canWrite(closed) && member.canClose(closed), "one's own topic")
        XCTAssertTrue(rights(["@type": "chatMemberStatusAdministrator", "rights": ["@type": "chatAdministratorRights", "can_manage_topics": true]]).canPin)
        closed.isGeneral = true
        XCTAssertFalse(rights(["@type": "chatMemberStatusCreator"]).canDelete(closed), "General stays")
    }
}

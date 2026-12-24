import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import LoomCore
import TDClient
import XCTest

final class ChatListForumTests: XCTestCase {
    func testAForumsRowNamesItsTopics() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("forums-\(UUID().uuidString)")
        let account = Account(config: AccountConfig(directory: directory, testDC: true, credentials: .tdlibSampleForTestDC))
        func message(_ topic: Int, _ id: Int64) -> [String: Any] {
            ["@type": "message", "id": id, "chat_id": 7, "date": id, "topic_id": ["@type": "messageTopicForum", "forum_topic_id": topic] as [String: Any],
             "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "hello \(id)", "entities": [] as [Any]] as [String: Any]] as [String: Any]]
        }
        account.store.apply(TDObject("updateSupergroup", ["supergroup": ["@type": "supergroup", "id": 5, "is_forum": true] as [String: Any]]))
        account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": 7, "title": "Forum", "type": ["@type": "chatTypeSupergroup", "supergroup_id": 5, "is_channel": false] as [String: Any],
                                                               "last_message": message(3, 90)] as [String: Any]]))
        let list = ChatListLibrary(account: account, avatars: Avatars(account: account, palette: try XCTUnwrap(Palette.builtIn("day")), scale: 1), strings: Strings(language: "en"))
        list.loadsFromServer = false
        func row() -> [String: Value] { if case let .record(fields) = list.record(account.store.chats[7]!, pinned: false, next: "") { return Dictionary(uniqueKeysWithValues: fields.map { ($0.key, $0.value) }) }; return [:] }
        XCTAssertNil(row()["chips"], "nothing before the topics are known")
        for (id, name, unread, last) in [(2, "Rules", 0, Int64(95)), (3, "Rendering", 4, 90), (4, "Packages", 1, 80)] {
            account.topics.insert(TDObject("forumTopic", ["info": ["@type": "forumTopicInfo", "forum_topic_id": id, "name": name] as [String: Any], "order": "\(last)", "unread_count": unread,
                                                          "last_message": message(id, last)]), 7)
        }
        let fields = row()
        XCTAssertEqual(fields["topics"]?.isTruthy, true)
        func text(_ key: String) -> String { (fields[key]?.asList ?? []).map { if case let .record(span) = $0 { return span["text"]?.asString ?? "" }; return "" }.joined() }
        XCTAssertTrue(text("chips").contains("Rendering\nhello 90"), text("chips"))
        XCTAssertTrue(text("chipsMore").contains("Rules"))
        XCTAssertTrue(text("chipsMore").contains("Packages"))
        XCTAssertEqual(fields["chipsBlock"]?.isTruthy, true, "unread: a click opens it")
        XCTAssertTrue(list.unreadTopic("c7")?.topic == .forum(3))
        XCTAssertNotNil(TopicBlockImage.image("chatlist-topic-block:#8080801a:90;160", scale: 2))
    }
}

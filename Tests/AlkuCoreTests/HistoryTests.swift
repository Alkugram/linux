@testable import AlkuCore
import TDClient
import XCTest

final class HistoryTests: XCTestCase {
    private func message(_ id: Int64, _ text: String, chat: Int64 = 5) -> TDObject {
        TDObject(["@type": "message", "id": id, "chat_id": chat, "date": 1_700_000_000 + Int(id),
                  "sender_id": ["@type": "messageSenderUser", "user_id": 9],
                  "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": text]]])
    }

    /// The Mac's `Message.isIncoming`: posts in a broadcast channel are incoming even when TDLib says `is_outgoing`
    /// (a channel you own); in groups and private chats your own messages are outgoing.
    func testChannelPostsAreIncoming() {
        func make(outgoing: Bool, post: Bool) -> HistoryMessage {
            var fields = message(1, "a").fields
            fields["is_outgoing"] = outgoing
            fields["is_channel_post"] = post
            return HistoryMessage(TDObject(fields))
        }
        XCTAssertTrue(make(outgoing: true, post: true).isIncoming)
        XCTAssertTrue(make(outgoing: false, post: true).isIncoming)
        XCTAssertFalse(make(outgoing: true, post: false).isIncoming)
        XCTAssertTrue(make(outgoing: false, post: false).isIncoming)
    }

    /// `effectivelyIncoming` in Saved Messages: the side follows who sent the forwarded message, not TDLib's `is_outgoing`.
    func testSavedMessagesSides() {
        let me: Int64 = 9
        func make(_ origin: [String: Any]?, source: [String: Any]? = nil) -> HistoryMessage {
            var fields = message(1, "a", chat: me).fields
            if let origin {
                var info: [String: Any] = ["@type": "messageForwardInfo", "origin": origin, "date": 5]
                if let source { info["source"] = source.merging(["@type": "forwardSource"]) { a, _ in a } }
                fields["forward_info"] = info
            }
            return HistoryMessage(TDObject(fields)).inSaved(accountId: me)
        }
        func user(_ id: Int64) -> [String: Any] { ["@type": "messageOriginUser", "sender_user_id": id] }
        func sender(_ id: Int64) -> [String: Any] { ["@type": "messageSenderUser", "user_id": id] }
        // Written here, or forwarded from the user's own messages: on the right.
        XCTAssertFalse(make(nil).isIncoming)
        XCTAssertFalse(make(user(me)).isIncoming)
        XCTAssertFalse(make(user(4), source: ["is_outgoing": true]).isIncoming)
        XCTAssertFalse(make(user(4), source: ["sender_id": sender(me), "date": 3]).isIncoming)
        // A source with only a chat and a message says nothing about its author: the first author decides.
        XCTAssertFalse(make(user(me), source: ["chat_id": 7, "message_id": 1]).isIncoming)
        // Someone else sent it: on the left, under the first author's name.
        let other = make(user(4), source: ["sender_id": sender(4), "date": 3])
        XCTAssertTrue(other.isIncoming)
        XCTAssertEqual(other.senderId, 4)
        XCTAssertTrue(make(user(me), source: ["sender_id": sender(4), "date": 3]).isIncoming)
        let hidden = make(["@type": "messageOriginHiddenUser", "sender_name": "Ann"])
        XCTAssertTrue(hidden.isIncoming)
        XCTAssertEqual(hidden.senderName, "Ann")
        XCTAssertEqual(hidden.senderId, 0)
        let post = make(["@type": "messageOriginChannel", "chat_id": -100, "message_id": 3, "author_signature": "Bo"])
        XCTAssertTrue(post.isIncoming)
        XCTAssertEqual(post.senderId, -100)
        XCTAssertEqual(post.forward?.signature, "Bo")
    }

    func testChannelInteractionInfo() {
        var fields = message(1, "a").fields
        fields["is_channel_post"] = true
        fields["author_signature"] = "Admin"
        fields["interaction_info"] = ["@type": "messageInteractionInfo", "view_count": 23, "forward_count": 2,
                                      "reply_info": ["@type": "messageReplyInfo", "reply_count": 8, "last_message_id": 10, "last_read_inbox_message_id": 10,
                                                     "recent_replier_ids": [["@type": "messageSenderUser", "user_id": 4], ["@type": "messageSenderChat", "chat_id": -7]]]]
        let post = HistoryMessage(TDObject(fields))
        XCTAssertEqual(post.channel, HistoryMessage.Channel(views: 23, forwards: 2, replies: 8, repliers: [4, -7]))
        XCTAssertEqual(post.signature, "Admin")
        XCTAssertNil(HistoryMessage(message(2, "b")).channel)
    }

    func testMessagesStayOrderedById() {
        let store = HistoryStore()
        store.insert([message(3, "c"), message(1, "a"), message(2, "b")])
        XCTAssertEqual(store.messages(5).map(\.id), [1, 2, 3])
    }

    func testDeletedForEveryoneIsKeptAndMarked() {
        let store = HistoryStore()
        store.insert([message(1, "a"), message(2, "b")])
        store.apply(TDObject(["@type": "updateDeleteMessages", "chat_id": 5, "message_ids": [2], "is_permanent": true, "from_cache": false]))
        XCTAssertEqual(store.messages(5).count, 2)
        XCTAssertNotNil(store.messages(5)[1].deletedAt)
        XCTAssertNil(store.messages(5)[0].deletedAt)
    }

    func testCacheDropsAreIgnoredAndTemporaryIdsRemoved() {
        let store = HistoryStore()
        store.insert([message(1, "a"), message(2, "b")])
        store.apply(TDObject(["@type": "updateDeleteMessages", "chat_id": 5, "message_ids": [1], "is_permanent": true, "from_cache": true]))
        XCTAssertEqual(store.messages(5).count, 2)
        store.apply(TDObject(["@type": "updateDeleteMessages", "chat_id": 5, "message_ids": [2], "is_permanent": false, "from_cache": false]))
        XCTAssertEqual(store.messages(5).map(\.id), [1])
    }

    func testEditsKeepEarlierText() {
        let store = HistoryStore()
        store.insert([message(1, "first")])
        store.apply(TDObject(["@type": "updateMessageContent", "chat_id": 5, "message_id": 1,
                              "new_content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "second"]]]))
        XCTAssertEqual(store.messages(5)[0].text, "second")
        XCTAssertEqual(store.messages(5)[0].edits, ["first"])
    }

    func testNothingOfASecretChatIsKept() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kept-\(UUID().uuidString).json"), chat: Int64 = -1_999_999_999_995
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(HistoryStore.isSecret(chat) && HistoryStore.isSecret(-2_000_000_000_000 - 7))
        for other in [5, -5, -1_001_234_567_890, -1_997_000_000_000] as [Int64] { XCTAssertFalse(HistoryStore.isSecret(other)) }
        let store = HistoryStore(keptURL: url)
        store.insert([message(1, "a", chat: chat), message(2, "b", chat: chat)])
        store.apply(TDObject("updateMessageContent", ["chat_id": chat, "message_id": 1, "new_content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "c"]]]))
        store.apply(TDObject("updateDeleteMessages", ["chat_id": chat, "message_ids": [2], "is_permanent": true, "from_cache": false]))
        XCTAssertEqual(store.messages(chat).map(\.text), ["c"])
        XCTAssertEqual(store.messages(chat).first?.edits, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    /// With the database encrypted, the messages AlkuGram keeps are sealed too; the plain file goes once the sealed one is written.
    func testKeptMessagesAreSealedWithTheDatabasesKey() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kept-\(UUID().uuidString).json"), sealed = url.appendingPathExtension("sealed")
        defer { for file in [url, sealed] { try? FileManager.default.removeItem(at: file) } }
        func delete(_ store: HistoryStore, _ id: Int64) {
            store.insert([message(id, "words \(id)")])
            store.apply(TDObject("updateDeleteMessages", ["chat_id": 5, "message_ids": [id], "is_permanent": true, "from_cache": false]))
        }
        delete(HistoryStore(keptURL: url), 1)
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("words 1"))
        let key = KeySeal.random(), store = HistoryStore(keptURL: url)
        store.openKept(with: key)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        delete(store, 3)
        XCTAssertNil(try Data(contentsOf: sealed).range(of: Data("words".utf8)))
        let again = HistoryStore(keptURL: url)
        again.openKept(with: key)
        again.insert([message(1, "words 1"), message(4, "d")])
        XCTAssertEqual(again.messages(5).filter { $0.deletedAt != nil }.map(\.id), [1, 3])
        let other = HistoryStore(keptURL: url)
        other.openKept(with: KeySeal.random())
        other.insert([message(0, "d"), message(4, "d")])
        XCTAssertEqual(other.messages(5).map(\.id), [0, 4])
    }

    func testNewMessagesOnlyForLoadedChats() {
        let store = HistoryStore()
        store.apply(TDObject(["@type": "updateNewMessage", "message": message(1, "x", chat: 7).fields]))
        XCTAssertTrue(store.messages(7).isEmpty)
        store.markLoaded(7)
        store.apply(TDObject(["@type": "updateNewMessage", "message": message(1, "x", chat: 7).fields]))
        XCTAssertEqual(store.messages(7).count, 1)
    }
}

final class KeptMessagesTests: XCTestCase {
    func testDeletedMessagesSurviveARestart() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "/kept.json")
        func message(_ id: Int64) -> TDObject {
            TDObject(["@type": "message", "id": id, "chat_id": 5, "date": 1_700_000_000,
                      "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "m\(id)"]]])
        }
        let first = HistoryStore(keptURL: url)
        first.insert([message(1), message(2), message(3)])
        first.apply(TDObject(["@type": "updateDeleteMessages", "chat_id": 5, "message_ids": [2], "is_permanent": true, "from_cache": false]))

        // TDLib no longer returns message 2 after the restart.
        let second = HistoryStore(keptURL: url)
        second.insert([message(1), message(3)])
        XCTAssertEqual(second.messages(5).map(\.id), [1, 2, 3])
        XCTAssertNotNil(second.messages(5)[1].deletedAt)
        XCTAssertEqual(second.messages(5)[1].text, "m2")
    }
}

import AlkuCore
import TDClient
import XCTest

final class ChatFolderRulesTests: XCTestCase {
    func testParsesAndWritesTDLibFolders() {
        let folder = TDObject("chatFolder", [
            "name": ["@type": "chatFolderName", "text": ["@type": "formattedText", "text": "Work", "entities": []], "animate_custom_emoji": false],
            "icon": ["@type": "chatFolderIcon", "name": "Work"], "color_id": 3, "is_shareable": false,
            "pinned_chat_ids": [5], "included_chat_ids": [6, 7], "excluded_chat_ids": [8],
            "exclude_muted": true, "exclude_read": false, "exclude_archived": true,
            "include_contacts": true, "include_non_contacts": false, "include_bots": true, "include_groups": false, "include_channels": false,
        ])
        let rules = ChatFolderRules(folder)
        XCTAssertEqual(rules.title, "Work")
        XCTAssertEqual(rules.icon, "Work")
        XCTAssertFalse(rules.animateEmoji)
        XCTAssertEqual(rules.pinned, [5])
        XCTAssertEqual(rules.included, [6, 7])
        XCTAssertEqual(rules.excluded, [8])
        XCTAssertEqual(rules.categories, 1 | 16)
        XCTAssertTrue(rules.excludeMuted && rules.excludeArchived && !rules.excludeRead)
        // Written back, it reads the same.
        XCTAssertEqual(ChatFolderRules(TDObject(rules.td)), rules)
        var changed = rules
        changed.categories = 4 | 8
        XCTAssertTrue(changed.includeGroups && changed.includeChannels && !changed.includeContacts && !changed.includeBots)
    }

    func testContains() {
        var rules = ChatFolderRules(title: "Groups")
        rules.includeGroups = true
        rules.excludeMuted = true
        rules.included = [1]
        rules.excluded = [2]
        XCTAssertTrue(rules.contains(1, ChatFolderFacts(kind: .contact, muted: true)), "chosen chats always")
        XCTAssertFalse(rules.contains(2, ChatFolderFacts(kind: .group)), "excluded")
        XCTAssertTrue(rules.contains(3, ChatFolderFacts(kind: .group)))
        XCTAssertFalse(rules.contains(3, ChatFolderFacts(kind: .group, muted: true)), "muted excluded")
        XCTAssertFalse(rules.contains(4, ChatFolderFacts(kind: .channel)))
    }

    /// Add to Folder ▸ folder (the Mac's searchPeerFolderUpdate).
    func testToggling() {
        var rules = ChatFolderRules(title: "F")
        rules.included = [1, 2]
        guard case let .updated(added) = rules.toggling(3, ChatFolderFacts(kind: .contact), limit: 100) else { return XCTFail() }
        XCTAssertEqual(added.included, [1, 2, 3])
        guard case let .updated(removed) = added.toggling(1, ChatFolderFacts(kind: .contact), limit: 100) else { return XCTFail() }
        XCTAssertEqual(removed.included, [2, 3])
        XCTAssertEqual(rules.toggling(9, ChatFolderFacts(kind: .contact), limit: 2), .includeLimitReached)
        var single = ChatFolderRules(title: "One")
        single.included = [1]
        XCTAssertEqual(single.toggling(1, ChatFolderFacts(kind: .contact), limit: 100), .wouldBeEmpty)
        // A chat a chat type brings in is excluded instead.
        var typed = ChatFolderRules(title: "Contacts")
        typed.includeContacts = true
        guard case let .updated(excluded) = typed.toggling(5, ChatFolderFacts(kind: .contact), limit: 100) else { return XCTFail() }
        XCTAssertEqual(excluded.excluded, [5])
        guard case let .updated(back) = excluded.toggling(5, ChatFolderFacts(kind: .contact), limit: 100) else { return XCTFail() }
        XCTAssertEqual(back.excluded, [])
        XCTAssertEqual(back.included, [])
    }

    func testRemoving() {
        var chosen = ChatFolderRules(title: "F")
        chosen.included = [1, 2]
        guard case let .updated(a) = chosen.removing(1, limit: 100) else { return XCTFail() }
        XCTAssertEqual(a.included, [2])
        XCTAssertEqual(a.excluded, [])
        var typed = ChatFolderRules(title: "G")
        typed.includeGroups = true
        typed.included = [1]
        guard case let .updated(b) = typed.removing(1, limit: 100) else { return XCTFail() }
        XCTAssertEqual(b.included, [])
        XCTAssertEqual(b.excluded, [1])
    }

    func testStoreKeepsMarkedUnreadAndOrder() {
        let store = Store()
        store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": 1, "title": "a", "type": ["@type": "chatTypePrivate", "user_id": 1],
                                                        "positions": [["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": "42", "is_pinned": false]]]]))
        XCTAssertEqual(store.order(1, in: .main), 42)
        XCTAssertEqual(store.order(1, in: .archive), 0)
        store.apply(TDObject("updateChatIsMarkedAsUnread", ["chat_id": 1, "is_marked_as_unread": true]))
        XCTAssertTrue(store.chats[1]?.raw.bool("is_marked_as_unread") ?? false)
    }
}

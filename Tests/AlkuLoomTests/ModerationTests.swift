@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
@testable import TDClient
import XCTest

/// Deleting what others wrote in a group: nothing goes before Done, and then exactly what was chosen.
@MainActor
final class ModerationTests: AdminTestCase {
    private func message(_ id: Int64, _ sender: Int64) throws -> HistoryMessage {
        try XCTUnwrap(HistoryMessage(TDObject("message", ["id": id << 20, "chat_id": group, "date": 1_760_000_000, "is_outgoing": sender == account.store.myId, "sender_id": Account.sender(sender),
                                                          "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "spam", "entities": [Any]()] as [String: Any]] as [String: Any]])))
    }
    private let family = ["deleteChatMessagesBySender", "deleteAllRecentMessageReactionsFromSender", "deleteMessageReactionsFromSender", "reportSupergroupSpam", "banChatMember", "setChatMemberStatus"]
    private var sent: [TDObject] { server.requests.filter { family.contains($0.type) } }

    func testOnlyForMessagesOfOthersInAGroup() throws {
        XCTAssertFalse(admin.moderate([try message(1, account.store.myId ?? 0)], delete: {}))
        demo.setRights(group, ["pinMessages"])
        XCTAssertFalse(admin.moderate([try message(1, 2005)], delete: {}))
        XCTAssertFalse(modals.isOpen)
    }

    func testEverythingOfOnePerson() async throws {
        var deleted = 0
        XCTAssertTrue(admin.moderate([try message(1, 2005)], delete: { deleted += 1 }))
        let view = try XCTUnwrap(modals.top?.view)
        await pause()
        for option in ["spam", "history", "ban"] { view.handle("pickOption", [.string(option)]) }
        await pause()
        XCTAssertEqual(sent.count + deleted, 0, "nothing before Done")
        view.handle("primary")
        await wait("done") { !modals.isOpen }
        XCTAssertEqual(deleted, 1)
        XCTAssertEqual(sent.map(\.type), ["reportSupergroupSpam", "deleteChatMessagesBySender", "deleteAllRecentMessageReactionsFromSender", "banChatMember"])
        XCTAssertEqual(try last("deleteAllRecentMessageReactionsFromSender").object("sender_id")?.int("user_id"), 2005)
    }

    func testRestrictingOneOfTwo() async throws {
        XCTAssertTrue(admin.moderate([try message(1, 2005), try message(2, 2006)], delete: {}))
        let view = try XCTUnwrap(modals.top?.view)
        await pause()
        view.handle("pickOption", [.string("delete")])
        view.handle("pickPeer", [.string("ban"), .string("2006")])
        view.handle("link", [.string("part")])
        view.handle("primary")
        await wait("done") { !modals.isOpen }
        XCTAssertEqual(sent.map(\.type), ["setChatMemberStatus"])
        let request = try last("setChatMemberStatus")
        XCTAssertEqual(request.object("member_id")?.int("user_id"), 2006)
        XCTAssertEqual(request.object("status")?.type, "chatMemberStatusRestricted")
        XCTAssertEqual(request.object("status")?.object("permissions")?.bool("can_change_info"), false)
    }

    func testReactionsOfOnePersonAreAskedFor() async throws {
        admin.confirmDeleteReactions(try message(3, 2003), of: 2006)
        await answer(true, nothingSent: family)
        await wait("sent") { sent.count == 1 }
        XCTAssertEqual(try last("deleteMessageReactionsFromSender").int("message_id"), 3 << 20)
    }
}

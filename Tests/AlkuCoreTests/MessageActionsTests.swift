@testable import AlkuCore
import TDClient
import XCTest

/// The message actions' decisions (branch mac3-actions): the Mac's delete and pin confirmations, shift-click ranges,
/// Ctrl+C's text, and the user's own deletions leaving the history (not kept as deleted).
final class MessageActionsTests: XCTestCase {
    func testDeleteInPrivateChatOffersForEveryone() {
        let plan = MessageActions.deletePlan([.init(forSelf: true, forAll: true)], savedMessages: false)
        XCTAssertEqual(plan, .init(offersForEveryone: true, mustForEveryone: false, localOnly: false))
        XCTAssertTrue(plan!.revoke(checked: true))
        XCTAssertFalse(plan!.revoke(checked: false))
    }

    func testDeleteInSavedMessagesIsForMeOnly() {
        let plan = MessageActions.deletePlan([.init(forSelf: true, forAll: true)], savedMessages: true)
        XCTAssertEqual(plan?.offersForEveryone, false)
        XCTAssertEqual(plan?.revoke(checked: true), false)
    }

    func testDeleteInSupergroupIsForEveryone() {
        let plan = MessageActions.deletePlan([.init(forSelf: false, forAll: true), .init(forSelf: false, forAll: true)], savedMessages: false)
        XCTAssertEqual(plan, .init(offersForEveryone: false, mustForEveryone: true, localOnly: false))
        XCTAssertTrue(plan!.revoke(checked: false))
    }

    func testDeleteMixedRightsAndForbidden() {
        // One message only for me, one for both: no "for everyone" option, deleted for me.
        let mixed = MessageActions.deletePlan([.init(forSelf: true, forAll: false), .init(forSelf: true, forAll: true)], savedMessages: false)
        XCTAssertEqual(mixed, .init(offersForEveryone: false, mustForEveryone: false, localOnly: false))
        XCTAssertNil(MessageActions.deletePlan([.init(forSelf: false, forAll: false)], savedMessages: false))
        XCTAssertNil(MessageActions.deletePlan([], savedMessages: false))
    }

    func testDeleteKeptMessagesIsLocal() {
        let plan = MessageActions.deletePlan([.init(forSelf: true, forAll: false, kept: true)], savedMessages: false)
        XCTAssertEqual(plan?.localOnly, true)
        // Kept messages with live ones: the live ones decide.
        let both = MessageActions.deletePlan([.init(forSelf: true, forAll: false, kept: true), .init(forSelf: false, forAll: true)], savedMessages: false)
        XCTAssertEqual(both?.mustForEveryone, true)
    }

    func testPinPlans() {
        XCTAssertEqual(MessageActions.pinPlan(chatType: "chatTypePrivate", isChannel: false, savedMessages: true, peerName: "Me"), .direct)
        XCTAssertEqual(MessageActions.pinPlan(chatType: "chatTypeSupergroup", isChannel: true, savedMessages: false, peerName: ""), .direct)
        XCTAssertEqual(MessageActions.pinPlan(chatType: "chatTypeSupergroup", isChannel: false, savedMessages: false, peerName: ""), .notifyMembers)
        XCTAssertEqual(MessageActions.pinPlan(chatType: "chatTypeBasicGroup", isChannel: false, savedMessages: false, peerName: ""), .notifyMembers)
        XCTAssertEqual(MessageActions.pinPlan(chatType: "chatTypePrivate", isChannel: false, savedMessages: false, peerName: "Marina"), .pinForPeer("Marina"))
        XCTAssertTrue(MessageActions.pinFlags(.notifyMembers, checked: false).silent)
        XCTAssertFalse(MessageActions.pinFlags(.notifyMembers, checked: true).silent)
        XCTAssertTrue(MessageActions.pinFlags(.pinForPeer("M"), checked: false).onlyForSelf)
        XCTAssertFalse(MessageActions.pinFlags(.pinForPeer("M"), checked: true).onlyForSelf)
    }

    func testShiftRange() {
        let order: [Int64] = [1, 2, 3, 4, 5]
        XCTAssertEqual(MessageActions.range(order, from: 2, to: 4), [2, 3, 4])
        XCTAssertEqual(MessageActions.range(order, from: 5, to: 3), [3, 4, 5])
        XCTAssertEqual(MessageActions.range(order, from: 9, to: 3), [3])
    }

    func testCopyText() {
        let utc = TimeZone(identifier: "UTC")!
        let text = MessageActions.copyText([("Marina", 1_700_000_000, "Hi"), ("Alku", 1_700_000_060, "Hello\nthere")], timeZone: utc)
        XCTAssertEqual(text, "> Marina, [14.11.2023 22:13]:\nHi\n\n> Alku, [14.11.2023 22:14]:\nHello\nthere")
    }

    private func message(_ id: Int64, chat: Int64 = 5) -> TDObject {
        TDObject(["@type": "message", "id": id, "chat_id": chat, "date": 1_700_000_000, "is_outgoing": true,
                  "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "m\(id)"]]])
    }

    func testForgottenMessagesAreNotKept() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "/kept.json")
        let store = HistoryStore(keptURL: url)
        store.insert([message(1), message(2), message(3)])
        // Someone else deleted 3: kept. The user deletes 2 (and 3, the kept copy): both go.
        store.apply(TDObject(["@type": "updateDeleteMessages", "chat_id": 5, "message_ids": [3], "is_permanent": true, "from_cache": false]))
        XCTAssertNotNil(store.messages(5).last?.deletedAt)
        store.forget(5, [2, 3])
        store.apply(TDObject(["@type": "updateDeleteMessages", "chat_id": 5, "message_ids": [2], "is_permanent": true, "from_cache": false]))
        XCTAssertEqual(store.messages(5).map(\.id), [1])
        let again = HistoryStore(keptURL: url)
        again.insert([message(1)])
        XCTAssertEqual(again.messages(5).map(\.id), [1])
    }

    func testDeletedMessageCanBeDeletedLocally() {
        var fields = message(1).fields
        fields["is_outgoing"] = false
        let kept = HistoryMessage(TDObject(fields))
        let store = HistoryStore()
        store.insert([TDObject(fields)])
        store.apply(TDObject(["@type": "updateDeleteMessages", "chat_id": 5, "message_ids": [1], "is_permanent": true, "from_cache": false]))
        let deleted = store.messages(5)[0]
        XCTAssertNotNil(deleted.deletedAt)
        XCTAssertFalse(MessagePermissions.guess(kept, canSend: true, isPrivate: false, canPin: false, canDeleteOthers: false).canDelete)
        XCTAssertTrue(MessagePermissions.guess(deleted, canSend: true, isPrivate: false, canPin: false, canDeleteOthers: false).canDelete)
    }
}

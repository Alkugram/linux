import AlkuGramBase
import Foundation
import SwiftSignalKit
import TelegramCore
import XCTest
@testable import TelegramEngineBackend

final class AlkuGramUnreadAutoDeleteTests: XCTestCase {
    private let suite = "AlkuGramUnreadAutoDeleteTests-\(UUID().uuidString)"
    private let me = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(1))
    private let friend = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(2))
    private let channel = EnginePeer.Id(namespace: Namespaces.Peer.CloudChannel, id: ._internalFromInt64Value(3))
    private var seconds = 0, now = 1000.0, unread: Set<Int32> = [], deleted: [EngineMessage.Id] = []

    override func tearDown() { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

    private func make() -> AlkuGramUnreadAutoDelete {
        AlkuGramUnreadAutoDelete(queue: AlkuGramUnreadQueue(defaults: UserDefaults(suiteName: suite)!), seconds: { [unowned self] in seconds }, now: { [unowned self] in now })
    }

    private var actions: AlkuGramUnreadAutoDelete.Actions {
        .init(isUnread: { [unowned self] in .single(unread.contains($0.id)) }, delete: { [unowned self] in deleted.append($0) })
    }

    private func id(_ peer: EnginePeer.Id, _ id: Int32) -> EngineMessage.Id { .init(peerId: peer, namespace: Namespaces.Message.Cloud, id: id) }

    func testOnlyUnreadMessagesToPeopleAreDeletedAfterTheirTime() {
        let deletion = make()
        deletion.follow([me: actions])
        unread = [1, 2, 4, 5]
        deletion.delivered(id(friend, 1), from: me)
        seconds = 60
        deletion.delivered(id(friend, 2), from: me)
        deletion.delivered(id(friend, 3), from: me)
        deletion.delivered(id(channel, 4), from: me)
        deletion.delivered(id(me, 5), from: me)
        now = 1059
        deletion.check()
        XCTAssertEqual(deleted, [])
        now = 1060
        deletion.check()
        XCTAssertEqual(deleted, [id(friend, 2)], "1 was sent while it was off, 3 is read, 4 went to a channel, 5 to Saved Messages")
        now = 2000
        deletion.check()
        XCTAssertEqual(deleted.count, 1)
    }

    func testWhatBecameDueWhileAlkuGramWasClosedGoesWhenItsAccountIsBack() {
        seconds = 60
        unread = [7]
        make().delivered(id(friend, 7), from: me)
        now = 9000
        let next = make()
        next.follow([friend: actions])
        XCTAssertEqual(deleted, [])
        next.follow([me: actions])
        XCTAssertEqual(deleted, [id(friend, 7)])
    }

    func testAMissingMessageIsLeftAlone() {
        XCTAssertFalse(AlkuGramUnreadAutoDelete.isUnread(nil, peer: nil, isRead: { _ in false }))
    }
}

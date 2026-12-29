import TelegramCore
@testable import TelegramStart
import XCTest

final class StartAlkuGramHiddenTests: XCTestCase {
    func testOnlyChatsWithAnotherPersonCanBeHidden() {
        func peer(_ namespace: EnginePeer.Id.Namespace, _ number: Int64) -> EnginePeer.Id { EnginePeer.Id(namespace: namespace, id: EnginePeer.Id.Id._internalFromInt64Value(number)) }
        let own = peer(Namespaces.Peer.CloudUser, 1)
        XCTAssertTrue(StartAlkuGramHidden.canHide(peer(Namespaces.Peer.CloudUser, 2), own: own))
        for id in [own, peer(Namespaces.Peer.CloudGroup, 2), peer(Namespaces.Peer.CloudChannel, 2), peer(Namespaces.Peer.SecretChat, 2)] { XCTAssertFalse(StartAlkuGramHidden.canHide(id, own: own)) }
    }
}

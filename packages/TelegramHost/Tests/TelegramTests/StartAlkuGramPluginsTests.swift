import AlkuGramPlugins
import ChatCore
import HiddenChats
import LoomCore
import TelegramCore
@testable import TelegramStart
import XCTest

final class StartAlkuGramPluginsTests: XCTestCase {
    private func peer(_ namespace: EnginePeer.Id.Namespace, _ number: Int64) -> EnginePeer.Id { EnginePeer.Id(namespace: namespace, id: EnginePeer.Id.Id._internalFromInt64Value(number)) }

    func testBothNumbersOfAChatLeadToIt() {
        for id in [peer(Namespaces.Peer.CloudUser, 5), peer(Namespaces.Peer.CloudGroup, 77), peer(Namespaces.Peer.CloudChannel, 1_234_567_890)] {
            XCTAssertEqual(StartAlkuGramPlugins.peerId(.chat(id.toInt64())), id)
            XCTAssertEqual(StartAlkuGramPlugins.peerId(.dialog(StartAlkuGramPlugins.dialogId(id))), id)
        }
        XCTAssertEqual(StartAlkuGramPlugins.dialogId(peer(Namespaces.Peer.CloudChannel, 9)), -1_000_000_000_009)
        for place in [PluginManager.Place.dialog(0), .dialog(.min), .chat(0)] { XCTAssertNil(StartAlkuGramPlugins.peerId(place)) }
    }

    func testClosedChats() {
        let hidden = peer(Namespaces.Peer.CloudUser, 8), open = peer(Namespaces.Peer.CloudUser, 5)
        let visibility = HiddenChatsVisibility(hiddenPeerIds: [hidden], privatePeerIds: nil), inside = HiddenChatsVisibility(hiddenPeerIds: [], privatePeerIds: [hidden])
        XCTAssertFalse(StartAlkuGramPlugins.isClosed(open, visibility))
        for id in [hidden, peer(Namespaces.Peer.SecretChat, 3), peer(Namespaces.Peer.CloudUser, 777_000), peer(Namespaces.Peer.CloudUser, 489_000)] { XCTAssertTrue(StartAlkuGramPlugins.isClosed(id, visibility)) }
        XCTAssertTrue(StartAlkuGramPlugins.isClosed(hidden, inside), "also while its space is open")
        XCTAssertTrue(StartAlkuGramPlugins.isClosed(open, nil), "not before it is known what is hidden")
    }

    func testTheRowsOfAPluginsSettings() throws {
        let rows = StartAlkuGramPlugins.rows([["type": "header", "text": "Main"], ["type": "switch", "key": "a", "text": "A", "value": 1], ["type": "selector", "key": "b", "items": ["x", "y"], "value": 1], ["type": "text", "text": "Go", "button": true], ["text": "plain"]])
        guard case let .list(list) = rows else { return XCTFail("rows") }
        let fields = list.map { row -> [String] in
            guard case let .record(row) = row else { return [] }
            return ["kind", "value"].map { row[$0]?.asString ?? "" } + [String(row["on"]?.isTruthy ?? false)]
        }
        XCTAssertEqual(fields, [["header", "", "false"], ["switch", "", "true"], ["choice", "y", "false"], ["button", "", "false"], ["text", "", "false"]])
    }
}

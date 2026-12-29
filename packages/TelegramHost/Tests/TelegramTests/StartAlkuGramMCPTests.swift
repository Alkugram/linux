import AlkuGramBase
import AlkuGramMCP
import Foundation
import LoomCore
import TelegramCore
@testable import TelegramStart
import XCTest

final class StartAlkuGramMCPTests: XCTestCase {
    func testTheServerRunsOnlyWhileItsSwitchIsOn() throws {
        let suite = "StartAlkuGramMCPTests", defaults = try XCTUnwrap(UserDefaults(suiteName: suite)), folder = NSTemporaryDirectory() + "mcp-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(atPath: folder)
        }
        let store = AlkuGramSettingsStore(defaults: defaults), path = folder + "/alkugram/mcp.sock"
        XCTAssertFalse(store.current.mcpServer)
        let mcp = StartAlkuGramMCP(store: store, defaults: defaults, path: { path }, isLocked: { false }, context: { nil })
        mcp.serve(store.current.mcpServer)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        mcp.serve(true)
        XCTAssertEqual(mcp.problem, "")
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        mcp.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testAFolderForNobodyElseIsNeeded() {
        let mcp = StartAlkuGramMCP(store: AlkuGramSettingsStore(defaults: UserDefaults(suiteName: "StartAlkuGramMCPTests.none")!), path: { try McpSocket.path([:]) }, isLocked: { false }, context: { nil })
        mcp.serve(true)
        XCTAssertFalse(mcp.problem.isEmpty)
        guard case let .record(page) = mcp.page else { return XCTFail("no page") }
        XCTAssertEqual(page["error"]?.asString, mcp.problem)
    }

    func testMessagesThatTouchAClosedChat() {
        func peer(_ namespace: EnginePeer.Id.Namespace, _ number: Int64) -> EnginePeer.Id { EnginePeer.Id(namespace: namespace, id: EnginePeer.Id.Id._internalFromInt64Value(number)) }
        let user = peer(Namespaces.Peer.CloudUser, 5)
        XCTAssertFalse(StartAlkuGramMCP.isAnyClosed([user, nil, peer(Namespaces.Peer.CloudUser, 7)], McpService.serviceIds))
        XCTAssertTrue(StartAlkuGramMCP.isAnyClosed([user, nil, peer(Namespaces.Peer.CloudUser, 777_000)], McpService.serviceIds))
        XCTAssertTrue(StartAlkuGramMCP.isAnyClosed([user, peer(Namespaces.Peer.SecretChat, 7)], []))
        XCTAssertTrue(StartAlkuGramMCP.isAnyClosed([user], ["peer:0:5"]))
    }

    func testTheCommandIsQuoted() { XCTAssertEqual(StartAlkuGramMCP.command("/opt/It's/telegram"), "claude mcp add alkugram -- '/opt/It'\\''s/telegram' --alkugram-mcp") }
}

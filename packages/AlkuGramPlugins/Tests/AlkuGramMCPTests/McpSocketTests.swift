@testable import AlkuGramMCP
import Foundation
import Glibc
import XCTest

final class McpSocketTests: XCTestCase {
    private var folder = ""
    private var path: String { folder + "/alkugram/mcp.sock" }

    override func setUpWithError() throws {
        folder = NSTemporaryDirectory() + "mcp-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: folder) }

    private func exchange(_ request: [String: Any]) -> Result<[String: Any], Error> {
        var result: Result<[String: Any], Error> = .failure(McpError("no answer"))
        let done = expectation(description: "answer"), path = path
        Thread.detachNewThread { result = Result { try McpSocket.exchange(request, path: path, timeout: 5) }; done.fulfill() }
        wait(for: [done], timeout: 10)
        return result
    }

    func testOnlyThisUserReachesTheSocket() throws {
        let listener = McpListener(path: path) { $0.reply(["ok": true, "result": $0.request["name"] ?? ""]) }
        try listener.start()
        defer { listener.stop() }
        XCTAssertEqual(McpSocket.status(path)!.st_mode & 0o777, 0o600)
        XCTAssertEqual(McpSocket.status(folder + "/alkugram")!.st_mode & 0o777, 0o700)
        XCTAssertEqual(try exchange(["op": "call", "name": "x"]).get()["result"] as? String, "x")
        listener.stop()
        XCTAssertNil(McpSocket.status(path))
        XCTAssertThrowsError(try exchange(["op": "tools"]).get())
    }

    func testAnotherUserLearnsNothing() throws {
        let listener = McpListener(path: path, peer: { _ in getuid() + 1 }) { _ in XCTFail("answered") }
        try listener.start()
        defer { listener.stop() }
        XCTAssertThrowsError(try exchange(["op": "tools"]).get())
    }

    func testThePathNeedsAPrivateFolder() {
        XCTAssertThrowsError(try McpSocket.path([:]))
        XCTAssertEqual(try McpSocket.path(["XDG_RUNTIME_DIR": "/run/user/1000"]), "/run/user/1000/alkugram/mcp.sock")
    }

    func testTheProtocol() throws {
        let server = McpServer { request, _, _ in request["op"] as? String == "tools" ? ["ok": true, "result": [["name": "list_chats"]]] : ["ok": false, "error": "declined"] }
        func ask(_ object: [String: Any]) throws -> [String: Any]? { server.respond(try JSONSerialization.data(withJSONObject: object)) }
        XCTAssertNotNil(try ask(["jsonrpc": "2.0", "id": 1, "method": "tools/list"])?["error"])
        let ready = try XCTUnwrap(try ask(["jsonrpc": "2.0", "id": 2, "method": "initialize", "params": ["protocolVersion": "2025-06-18", "clientInfo": ["name": "Tool"]]])?["result"] as? [String: Any])
        XCTAssertEqual(ready["protocolVersion"] as? String, "2025-06-18")
        XCTAssertEqual(((try ask(["jsonrpc": "2.0", "id": 3, "method": "tools/list"])?["result"] as? [String: Any])?["tools"] as? [Any])?.count, 1)
        XCTAssertEqual((try ask(["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "send_message"]])?["result"] as? [String: Any])?["isError"] as? Bool, true)
        XCTAssertNil(try ask(["jsonrpc": "2.0", "method": "notifications/initialized"]))
    }
}

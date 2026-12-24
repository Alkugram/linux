@testable import AlkuLoom
import Foundation
import XCTest

/// The one door to AlkuGram's servers, on a stand-in on this computer. Nothing here may name or reach the real ones.
@MainActor
final class AlkuGramServiceTests: XCTestCase {
    /// The user's own run may ask; a test, like a shot and the demo, is not that (`OutsideGateTests`).
    func testOpenForTheUserOnly() async {
        XCTAssertTrue(AlkuGramService(allowed: true).isOpen)
        let here = AlkuGramService()
        XCTAssertFalse(here.isOpen)
        let answer = await here.request("GET", "/nothing")
        guard case .failure(.switchedOff) = answer else { return XCTFail("\(answer)") }
    }

    func testAClosedDoorOpensNoConnection() async throws {
        let server = try XCTUnwrap(AlkuGramStandIn { _ in .init(200, [String: Any]()) })
        let closed = AlkuGramService(standIn: server.port, isOpen: false)
        guard case .failure(.switchedOff) = await closed.object("POST", "/shop/v1/stats/ping", body: ["a": 1]) else { return XCTFail() }
        XCTAssertTrue(server.requests.isEmpty)
    }

    func testRequestAndAnswer() async throws {
        let server = try XCTUnwrap(AlkuGramStandIn { _ in .init(200, ["ok": true], headers: ["ETag": "\"1\""]) })
        let service = AlkuGramService(standIn: server.port)
        let answer = try await service.request("POST", "/shop/x", headers: ["X-Alk-Sig": "1.a"], body: ["b": "/", "a": 1]).get()
        XCTAssertEqual(answer.status, 200)
        XCTAssertEqual(answer.headers["etag"], "\"1\"")
        XCTAssertEqual(answer.object["ok"] as? Bool, true)
        let asked = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(asked.method, "POST")
        XCTAssertEqual(asked.path, "/shop/x")
        XCTAssertEqual(String(decoding: asked.body, as: UTF8.self), #"{"a":1,"b":"/"}"#)
        XCTAssertEqual(asked.headers["content-type"], "application/json")
        XCTAssertEqual(asked.headers["user-agent"], AlkuGramService.userAgent)
        XCTAssertEqual(Set(asked.headers.keys), ["host", "accept", "accept-encoding", "content-type", "content-length", "user-agent", "x-alk-sig"], "and nothing more is told")
    }

    func testErrors() async throws {
        let server = try XCTUnwrap(AlkuGramStandIn { request in
            switch request.path {
            case "/refused": return .init(400, ["detail": "platform must be ios or android"])
            case "/moved": return .init(302, headers: ["Location": "http://127.0.0.1:1/elsewhere"])
            case "/large": return .init(200, ["text": String(repeating: "a", count: AlkuGramService.answerLimit)])
            case "/slow": Thread.sleep(forTimeInterval: 1.5); return .init(200)
            default: return .init(500)
            }
        })
        let service = AlkuGramService(standIn: server.port)
        func failure(_ path: String) async -> AlkuGramService.Failure? { if case let .failure(failure) = await service.object("GET", path) { return failure }; return nil }
        let refused = await failure("/refused"), broken = await failure("/broken"), moved = await failure("/moved"), large = await failure("/large")
        XCTAssertEqual(refused, .refused(400, "platform must be ios or android"))
        XCTAssertEqual(broken?.description, "HTTP 500")
        XCTAssertEqual(moved, .refused(302, ""), "a redirect is not followed")
        guard case .network? = large else { return XCTFail("\(String(describing: large))") }
        guard case .failure(.network) = await service.request("GET", "/slow", timeout: 0.3) else { return XCTFail("the time limit") }
        guard case .failure(.invalid) = await service.request("GET", "/x", headers: ["Authorization": "Bearer a\r\nX: y"]) else { return XCTFail("a header of two lines") }
        XCTAssertFalse(server.requests.contains { $0.path == "/x" })
        server.stop()
        let gone = await failure("/refused")
        guard case .network? = gone else { return XCTFail("nobody there") }
    }

    /// The address is written down once in the whole program.
    func testNobodyElseKnowsTheAddress() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        var found: [String] = []
        for case let file as URL in try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)) where ["swift", "c", "h", "loom"].contains(file.pathExtension) {
            let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            if text.contains("push." + "alkugram") { found.append(file.lastPathComponent) }
        }
        XCTAssertEqual(found, ["AlkuGramService.swift"])
    }
}

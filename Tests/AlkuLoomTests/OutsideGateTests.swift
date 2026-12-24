@testable import AlkuLoom
import Foundation
import XCTest

/// Who may ask anyone but Telegram: the user's own run, and nothing else.
@MainActor
final class OutsideGateTests: XCTestCase {
    func testOnlyTheUsersOwnRunOpensIt() {
        XCTAssertTrue(OutsideGate.opens(shot: false, demo: false, test: false))
        for (shot, demo, test) in [(true, false, false), (false, true, false), (false, false, true), (true, true, false), (true, true, true)] {
            XCTAssertFalse(OutsideGate.opens(shot: shot, demo: demo, test: test), "\(shot) \(demo) \(test)")
        }
        XCTAssertFalse(OutsideGate.isOpen, "tests ask nobody")
    }

    /// The program decides it once, by its own options; no test and no feature does.
    func testNobodyElseDecides() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var found: [String] = []
        for folder in ["Sources", "Tests"] {
            for case let file as URL in try XCTUnwrap(FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)) where file.pathExtension == "swift" {
                let lines = String(decoding: try Data(contentsOf: file), as: UTF8.self).components(separatedBy: "\n").filter { $0.contains("OutsideGate." + "decide(") }
                found += lines.map { file.lastPathComponent + ": " + $0 }
            }
        }
        XCTAssertEqual(found, ["main.swift: OutsideGate." + #"decide(shot: shot != nil, demo: demo, test: testDC || CommandLine.arguments.contains("--fake-auth"))"#])
    }

    /// Even a service that was told to ask the real addresses does not get out of a test.
    func testTheWireIsShutToo() async {
        guard case .failure(.switchedOff) = await AlkuGramService(allowed: true).request("GET", "/nothing") else { return XCTFail() }
        for address in MarketService.addresses.values + ["http://127.0.0.1.example.com/", "https://127.0.0.1/", "http://127.0.0.1@example.com/", "http://localhost/"] {
            let reply = await MarketService.fetch(.init(url: address, method: "GET", headers: [], body: nil, proxy: nil, isLocal: true))
            XCTAssertEqual(reply.error, "not allowed", address)
        }
    }
}

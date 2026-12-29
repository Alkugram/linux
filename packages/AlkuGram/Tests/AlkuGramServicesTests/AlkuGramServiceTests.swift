import AlkuGramBase
import Foundation
import PlatformServices
import XCTest
@testable import AlkuGramServices

final class AlkuGramServiceTests: ServiceTestCase {
    private func answer(_ service: AlkuGramService, _ method: String = "GET", _ path: String = "/a", headers: [String: String] = [:], body: [String: Any]? = nil, limit: Int = 1000) -> Result<AlkuGramService.Answer, AlkuGramService.Failure>? {
        var result: Result<AlkuGramService.Answer, AlkuGramService.Failure>?
        service.request(method, path, headers: headers, body: body, limit: limit) { result = $0 }
        wait(for: { result != nil })
        return result
    }

    private func failure(_ result: Result<AlkuGramService.Answer, AlkuGramService.Failure>?) -> AlkuGramService.Failure? {
        if case let .failure(failure) = result { return failure } else { return nil }
    }

    func testNothingLeavesUntilTheRunIsKnownToBeTheUsersOwn() {
        let service = AlkuGramService(network: { StandInNetwork() })
        XCTAssertFalse(service.isOpen)
        XCTAssertEqual(failure(answer(service)), .switchedOff)
        for (sample, shot, testServers) in [(true, false, false), (false, true, false), (false, false, true), (true, true, true)] {
            AlkuGramGate.reset()
            AlkuGramGate.decide(sample: sample, shot: shot, testServers: testServers, environment: [:])
            XCTAssertFalse(service.isOpen)
            XCTAssertEqual(failure(answer(service)), .switchedOff)
            AlkuGramGate.decide(sample: false, shot: false, testServers: false, environment: [:])
            XCTAssertFalse(AlkuGramGate.isOpen)
        }
        XCTAssertTrue(StandInServer.requests.isEmpty)
        AlkuGramGate.reset()
        AlkuGramGate.decide(sample: false, shot: false, testServers: false, environment: [:])
        XCTAssertTrue(service.isOpen)
        XCTAssertNil(failure(answer(service)))
        XCTAssertEqual(StandInServer.requests.map(\.address), ["https://push.alkugram.lol/a"])
    }

    func testTheVariableStopsReportsOnly() {
        for (value, expected) in [("1", true), ("yes", true), ("0", false), ("", false)] { XCTAssertEqual(AlkuGramGate.unreported(["ALKUGRAM_NO_REPORTS": value]), expected, value) }
        XCTAssertFalse(AlkuGramGate.unreported([:]))
        AlkuGramGate.decide(sample: false, shot: false, testServers: false, environment: ["ALKUGRAM_NO_REPORTS": "1"])
        XCTAssertTrue(AlkuGramGate.isOpen && AlkuGramGate.isUnreported)
        XCTAssertTrue(AlkuGramReports.crashMark.isEmpty)
    }

    func testARequestAndItsAnswer() throws {
        StandInServer.start { _ in (404, ["ETag": "x"], Data(#"{"detail":"no\nsuch"}"#.utf8)) }
        let service = AlkuGramService(standIn: StandInNetwork())
        let answer = try XCTUnwrap(answer(service, "POST", "/b?c=d", headers: ["X-Test": "1"], body: ["a": "/"])).get()
        XCTAssertEqual([answer.status.description, answer.headers["etag"]], ["404", "x"])
        let asked = try XCTUnwrap(StandInServer.requests.first)
        XCTAssertEqual([asked.method, asked.address, asked.body["a"] as? String], ["POST", "http://127.0.0.1:9/b?c=d", "/"])
        XCTAssertEqual([asked.headers["X-Test"], asked.headers["User-Agent"], asked.headers["Content-Type"]], ["1", AlkuGramService.userAgent, "application/json"])
        var refused: Result<[String: Any], AlkuGramService.Failure>?
        service.object("GET", "/b") { refused = $0 }
        wait(for: { refused != nil })
        guard case .failure(.refused(404, "nosuch")) = refused else { return XCTFail("\(String(describing: refused))") }
    }

    func testBadRequestsAndLongAnswersAreRefused() {
        let service = AlkuGramService(standIn: StandInNetwork())
        XCTAssertEqual(failure(answer(service, "GET", "a")), .invalid)
        XCTAssertEqual(failure(answer(service, "GET", "/a", headers: ["X": "1\r\nY: 2"])), .invalid)
        XCTAssertTrue(StandInServer.requests.isEmpty)
        StandInServer.start { _ in (200, [:], Data(repeating: 1, count: 1001)) }
        XCTAssertEqual(failure(answer(service)), .invalid)
        StandInServer.start { _ in (0, [:], Data()) }
        guard case .network = failure(answer(service)) else { return XCTFail() }
    }

    func testTheKeyIsReadFromAPrivateFileOnly() throws {
        let digits = String(format: "%064d", 7), file = folder.appendingPathComponent("client-key")
        func load(_ environment: [String: String] = [:], packaged: String? = nil) -> String {
            switch AlkuGramServiceKey.load(environment: environment, file: file, packaged: { packaged }) {
            case let .success(key): return key.signature("POST", "/presence/session", time: 1_767_000_000)
            case let .failure(problem): return "\(problem)"
            }
        }
        let signature = "1767000000.dbce130fffcfd892dcd0fbf57e9a7e987a752c2378f9c7d3cf8b97c1f3b20d69"
        XCTAssertEqual(load(), "absent")
        XCTAssertEqual(load(packaged: digits), signature)
        XCTAssertEqual(load([AlkuGramServiceKey.variable: digits]), signature)
        XCTAssertEqual(load([AlkuGramServiceKey.variable: "xyz"]), "damaged")
        XCTAssertTrue(PlatformFiles.save(Array((digits + "\n").utf8), to: file))
        XCTAssertEqual(load(), signature)
        #if !os(Windows)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        XCTAssertEqual(load(), "readableByOthers")
        #endif
    }

    func testTheProofIsTakenFromTheAddress() {
        XCTAssertEqual(AlkuGramProof.initData(in: "https://a.test/#tgWebAppData=user%3D1%26hash%3Dab&tgWebAppVersion=9"), "user=1&hash=ab")
        XCTAssertNil(AlkuGramProof.initData(in: "https://a.test/#tgWebAppVersion=9"))
        XCTAssertNil(AlkuGramProof.initData(in: "https://a.test/?tgWebAppData=1"))
    }

    func testTheSystemIsNamedFromItsReleaseFile() {
        XCTAssertEqual(AlkuGramSystem.linux("NAME=\"Ubuntu\"\nVERSION_ID=\"24.04\"\nPRETTY_NAME=\"x\""), "Linux Ubuntu 24.04")
        XCTAssertEqual(AlkuGramSystem.linux(""), "Linux")
        XCTAssertEqual(AlkuGramSystem.linux("NAME=\"\(String(repeating: "a", count: 90))\"").count, 32)
    }
}

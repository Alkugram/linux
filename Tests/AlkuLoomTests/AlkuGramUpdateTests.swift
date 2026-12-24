@testable import AlkuLoom
import Foundation
import XCTest

@MainActor
final class AlkuGramUpdateTests: XCTestCase {
    var time = 1_700_000_000.0
    let settings = LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent("updates-\(UUID().uuidString)/settings.json"))

    func checker(_ server: AlkuGramStandIn, current: Int = 5) -> AlkuGramUpdateChecker {
        let checker = AlkuGramUpdateChecker(service: AlkuGramService(standIn: server.port), settings: settings, current: current)
        checker.now = { [unowned self] in time }
        return checker
    }
    func server(_ build: Int, url: String = "https://example.org/linux", min: Int = 0) throws -> AlkuGramStandIn {
        try XCTUnwrap(AlkuGramStandIn { _ in .init(200, ["platform": "linux", "build": build, "version": "0.2", "url": url, "notes": "New things", "min_build": min]) })
    }

    func testANewBuildIsToldAtMostEveryFourHours() async throws {
        let server = try server(7), checker = checker(server)
        let update = AlkuGramUpdateChecker.Update(build: 7, version: "0.2", url: "https://example.org/linux", notes: "New things", isRequired: false)
        var outcome = await checker.check(force: false)
        XCTAssertEqual(outcome, .available(update))
        XCTAssertEqual(server.requests.map { "\($0.method) \($0.path)" }, ["GET /shop/v1/app/latest?platform=linux"])
        XCTAssertTrue(server.requests[0].body.isEmpty)
        time += 3600
        outcome = await checker.check(force: false)
        XCTAssertEqual(outcome, .nothing)
        XCTAssertEqual(server.requests.count, 1)
        // Later: a day without a word, unless the user asks.
        checker.later(update)
        time += 4 * 3600
        outcome = await checker.check(force: false)
        XCTAssertEqual(outcome, .nothing)
        outcome = await checker.check(force: true)
        XCTAssertEqual(outcome, .available(update))
        time += 24 * 3600
        outcome = await checker.check(force: false)
        XCTAssertEqual(outcome, .available(update))
    }

    func testARequiredBuildIsNotPutOff() async throws {
        let server = try server(7, min: 6), checker = checker(server)
        guard case let .available(update) = await checker.check(force: false) else { return XCTFail() }
        XCTAssertTrue(update.isRequired)
        checker.later(update)
        time += 5 * 3600
        let outcome = await checker.check(force: false)
        XCTAssertEqual(outcome, .available(update))
    }

    func testNothingNewAndBadAddresses() async throws {
        for (build, url) in [(5, "https://example.org"), (4, "https://example.org"), (9, ""), (9, "http://example.org"), (9, "file:///etc/passwd"), (9, "https://a@example.org"), (9, "tg://resolve")] {
            let server = try server(build, url: url), outcome = await checker(server).check(force: true)
            XCTAssertEqual(outcome, .upToDate, url)
            XCTAssertEqual(server.requests.count, 1)
        }
    }

    func testSwitchedOffAndFailures() async throws {
        let server = try XCTUnwrap(AlkuGramStandIn { _ in .init(400, ["detail": "platform must be ios or android"]) }), checker = checker(server)
        let failed = await checker.check(force: false)
        XCTAssertEqual(failed, .failed(.refused(400, "platform must be ios or android")))
        XCTAssertNotNil(checker.words(failed))
        time += 60
        var outcome = await checker.check(force: false)
        XCTAssertEqual(outcome, .nothing, "not again at every click into the window")
        time += 3600
        outcome = await checker.check(force: false)
        XCTAssertEqual(outcome, .nothing, "the server has answered: the next question is in four hours")
        time += 4 * 3600
        settings.set(AlkuGramSwitch.checkUpdates.key, false)
        outcome = await checker.check(force: false)
        XCTAssertEqual(outcome, .nothing)
        XCTAssertEqual(server.requests.count, 1)
    }

    func testThePageSaysWhenTheServersAreNotAsked() {
        let cloud = AlkuGramCloud(CloudBench().account, service: AlkuGramService(), settings: settings)
        XCTAssertEqual(cloud.pages().map(\.id), ["hidden", "alk", "updates", "reports"])
        XCTAssertTrue(cloud.pages().allSatisfy { $0.footer?.contains(cloud.shutNote) == true && !cloud.shutNote.isEmpty })
    }
}

import AlkuGramBase
import Foundation
import XCTest
@testable import AlkuGramServices

final class AlkuGramUpdateCheckerTests: ServiceTestCase {
    private lazy var checker = AlkuGramUpdateChecker(service: AlkuGramService(standIn: StandInNetwork()), defaults: defaults, store: store, current: 10, now: { [unowned self] in time })

    private func serve(build: Int, minimum: Int = 0, url: String = "https://a.test/get") {
        StandInServer.start { _ in (200, [:], Self.json(["build": build, "min_build": minimum, "version": "14", "url": url, "notes": " new \n"])) }
    }

    private func check(force: Bool = false) -> AlkuGramUpdateChecker.Outcome? {
        var outcome: AlkuGramUpdateChecker.Outcome?
        checker.check(force: force) { outcome = $0 }
        wait(for: { outcome != nil })
        return outcome
    }

    func testANewerBuildIsToldAndLaterHidesItForADay() throws {
        serve(build: 11)
        guard case let .available(update) = check() else { return XCTFail() }
        XCTAssertEqual(update, .init(build: 11, version: "14", url: try XCTUnwrap(URL(string: "https://a.test/get")), notes: "new", isRequired: false))
        XCTAssertEqual(StandInServer.requests.first?.address, "http://127.0.0.1:9/shop/v1/app/latest?platform=" + AlkuGramSystem.platform)
        XCTAssertEqual(check(), .nothing)
        XCTAssertEqual(StandInServer.requests.count, 1)
        checker.later(update)
        time += 4 * 3600
        XCTAssertEqual(check(), .nothing)
        XCTAssertEqual(StandInServer.requests.count, 2)
        XCTAssertEqual(check(force: true), .available(update))
        time += 24 * 3600
        XCTAssertEqual(check(), .available(update))
        serve(build: 12, minimum: 11)
        time += 4 * 3600
        guard case let .available(required) = check() else { return XCTFail() }
        checker.later(required)
        time += 4 * 3600
        XCTAssertEqual(check(), .available(required))
        XCTAssertTrue(required.isRequired)
    }

    func testOnlyAPageOfTheWebIsOpened() {
        for url in ["http://a.test/", "file:///etc/passwd", "https://user@a.test/", "javascript:1", ""] {
            serve(build: 11, url: url)
            XCTAssertEqual(check(force: true), .upToDate, url)
        }
        serve(build: 10)
        XCTAssertEqual(check(force: true), .upToDate)
    }

    func testFailuresWait() {
        StandInServer.start { _ in (400, [:], Data()) }
        XCTAssertEqual(check(), .failed(.refused(400, "")))
        time += 3600
        XCTAssertEqual(check(), .nothing)
        defaults.removeObject(forKey: AlkuGramUpdateChecker.checkKey)
        StandInServer.start { _ in (500, [:], Data()) }
        XCTAssertEqual(check(), .failed(.refused(500, "")))
        XCTAssertEqual(check(), .nothing)
        time += 15 * 60
        XCTAssertEqual(check(), .failed(.refused(500, "")))
    }

    func testTheSwitchAndAShutRunAskNothing() {
        store.update { $0.checkUpdates = false }
        XCTAssertEqual(check(), .nothing)
        store.update { $0.checkUpdates = true }
        checker = AlkuGramUpdateChecker(service: AlkuGramService(network: { StandInNetwork() }), defaults: defaults, store: store, current: 10)
        XCTAssertEqual(check(), .nothing)
        XCTAssertEqual(check(force: true), .failed(.switchedOff))
        XCTAssertTrue(StandInServer.requests.isEmpty)
    }
}

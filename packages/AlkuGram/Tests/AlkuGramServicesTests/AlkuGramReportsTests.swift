import AlkuGramBase
import Foundation
import XCTest
@testable import AlkuGramServices

final class AlkuGramReportsTests: ServiceTestCase {
    private var files: [AlkuGramCrashFiles.File] = [], handled: [String] = []

    private func reports(_ service: AlkuGramService? = nil, unreported: Bool = false) -> AlkuGramReports {
        AlkuGramReports(service: service ?? AlkuGramService(standIn: StandInNetwork()), defaults: defaults, store: store, isUnreported: { unreported },
            crashes: AlkuGramCrashFiles(waiting: { [unowned self] in files }, handled: { [unowned self] file in
                handled.append(file.url.lastPathComponent)
                files.removeAll { $0.url == file.url }
            }), language: { "ru-pack" }, accounts: { 2 }, now: { [unowned self] in time })
    }

    private func addCrash(_ name: String, marked: Bool = true, age: TimeInterval = 60) throws {
        var header = ["app_name": "Telegram", "bug_type": "309"]
        if marked { header.merge(["alkugram_reported": "1", "alkugram_build": "3", "alkugram_version": "13.5"]) { $1 } }
        let body: [String: Any] = [
            "exception": ["signal": "SIGSEGV", "codes": "0x1, 0x10"], "usedImages": [["name": "/home/someone/Telegram"], ["name": "libc.so.6"]],
            "threads": [["frames": [["imageIndex": 1, "imageOffset": 1]]], ["triggered": true, "frames": [["imageIndex": 0, "imageOffset": 255], ["imageIndex": 1, "imageOffset": 16], ["imageIndex": 9, "imageOffset": 0]]]],
        ]
        let url = folder.appendingPathComponent(name)
        try (Self.json(header) + Data("\n".utf8) + Self.json(body)).write(to: url)
        files.append((url, time.addingTimeInterval(-age)))
    }

    func testTheCheckInSaysWhatTheServerKnowsAndComesEveryThreeHours() throws {
        let reports = reports()
        reports.sendStatistics()
        wait(for: { self.defaults.double(forKey: AlkuGramReports.pingKey) > 0 })
        let asked = try XCTUnwrap(StandInServer.requests.first), id = try XCTUnwrap(defaults.string(forKey: AlkuGramReports.installKey))
        XCTAssertEqual([asked.method, asked.path], ["POST", "/shop/v1/stats/ping"])
        XCTAssertEqual(Set(asked.body.keys), ["install_id", "version", "build", "os", "device", "lang", "accounts"])
        XCTAssertEqual([asked.body["install_id"] as? String, asked.body["lang"] as? String, asked.body["os"] as? String], [id, "ru", AlkuGramSystem.release])
        XCTAssertEqual(asked.body["accounts"] as? Int, 2)
        XCTAssertEqual(id, UUID(uuidString: id)?.uuidString.lowercased())
        time += 3 * 3600 - 1
        reports.sendStatistics(); settle()
        XCTAssertEqual(StandInServer.requests.count, 1)
        time += 1
        reports.sendStatistics()
        wait(for: { StandInServer.requests.count == 2 })
        XCTAssertEqual(StandInServer.requests[1].body["install_id"] as? String, id)
    }

    func testAFailedCheckInWaitsAQuarterOfAnHour() {
        StandInServer.start { _ in (500, [:], Data()) }
        let reports = reports()
        reports.sendStatistics(); wait(for: { StandInServer.requests.count == 1 }); settle()
        reports.sendStatistics(); settle()
        XCTAssertEqual(StandInServer.requests.count, 1)
        time += 15 * 60 + 1
        reports.sendStatistics(); wait(for: { StandInServer.requests.count == 2 })
    }

    func testACrashOfTheUsersOwnRunIsSentOnceWithoutFolders() throws {
        try addCrash("own.ips"); try addCrash("script.ips", marked: false, age: 50); try addCrash("old.ips", age: 15 * 86400)
        reports().sendCrashes()
        wait(for: { self.handled.count == 3 })
        XCTAssertEqual(handled, ["old.ips", "own.ips", "script.ips"])
        let requests = StandInServer.requests, body = try XCTUnwrap(requests.first?.body)
        XCTAssertEqual(requests.map(\.path), ["/shop/v1/crash"])
        XCTAssertEqual(Set(body.keys), ["install_id", "build", "version", "os", "device", "kind", "reason", "stack", "time"])
        XCTAssertEqual(["kind", "reason", "stack", "build", "version"].map { body[$0] as? String }, ["SIGSEGV", "SIGSEGV 0x1, 0x10", "Telegram(+0xff)\nlibc.so.6(+0x10)\n?(+0x0)", "3", "13.5"])
        XCTAssertEqual(body["time"] as? Int, Int(time.timeIntervalSince1970) - 60)
    }

    func testACrashThatWasNotTakenStays() throws {
        try addCrash("own.ips")
        StandInServer.start { _ in (0, [:], Data()) }
        let reports = reports()
        reports.sendCrashes(); wait(for: { StandInServer.requests.count == 1 }); settle()
        XCTAssertTrue(handled.isEmpty)
        StandInServer.start()
        reports.sendCrashes(); wait(for: { self.handled == ["own.ips"] })
    }

    func testARunWithoutReportsSendsNothingAndMakesNoNumber() throws {
        try addCrash("own.ips")
        let shut = AlkuGramService(standIn: StandInNetwork(), isOpen: { false })
        AlkuGramGate.decide(sample: false, shot: false, testServers: false, environment: ["ALKUGRAM_NO_REPORTS": "1"])
        let byVariable = AlkuGramReports(service: AlkuGramService(network: { StandInNetwork() }), defaults: defaults, store: store, crashes: AlkuGramCrashFiles(waiting: { [unowned self] in files }, handled: { [unowned self] in handled.append($0.url.path) }), language: { "ru" }, accounts: { 1 })
        for reports in [reports(unreported: true), reports(shut), byVariable] {
            reports.followSettings(); reports.sendStatistics(); reports.sendCrashes(); settle()
        }
        store.update { ($0.sendStats, $0.sendCrashes) = (false, false) }
        settle()
        XCTAssertTrue(StandInServer.requests.isEmpty)
        XCTAssertTrue(handled.isEmpty)
        XCTAssertNil(defaults.object(forKey: AlkuGramReports.installKey))
    }

    func testTheSwitches() throws {
        try addCrash("own.ips")
        let reports = reports()
        store.update { ($0.sendStats, $0.sendCrashes) = (false, false) }
        reports.sendStatistics(); reports.sendCrashes(); settle()
        XCTAssertTrue(StandInServer.requests.isEmpty)
        XCTAssertNil(defaults.object(forKey: AlkuGramReports.installKey))
        store.update { $0.sendCrashes = true }
        reports.followSettings(); reports.sendCrashes()
        wait(for: { self.handled.count == 1 })
        XCTAssertNotNil(defaults.object(forKey: AlkuGramReports.installKey))
        store.update { $0.sendCrashes = false }
        wait(for: { self.defaults.object(forKey: AlkuGramReports.installKey) == nil })
    }
}

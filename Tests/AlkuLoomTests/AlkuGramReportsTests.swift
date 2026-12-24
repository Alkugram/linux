@testable import AlkuLoom
import AlkuCore
import CAlkuCloud
import Foundation
import TDClient
import XCTest

@MainActor
final class AlkuGramReportsTests: XCTestCase {
    let bench = CloudBench()
    var time = 1_700_000_000.0

    func reports(_ server: AlkuGramStandIn) -> AlkuGramReports {
        let reports = AlkuGramReports(service: AlkuGramService(standIn: server.port), settings: bench.settings)
        reports.now = { [unowned self] in time }
        reports.accounts = { 2 }
        return reports
    }
    func server() throws -> AlkuGramStandIn { try XCTUnwrap(AlkuGramStandIn { _ in .init(200, ["ok": true]) }) }
    static let crash = "kind=SIGSEGV\ntime=1699999000\nbuild=1\nversion=0.1\nos=Linux Ubuntu 24.04\ndevice=x86_64\nreason=Signal 11\n--stack--\n/home/someone/apps/alkugram(+0x1234)[0x55]\n/usr/lib/libc.so.6(abort+0x10)[0x7f]\n"

    /// On as on the Mac, which has no switch for them.
    func testBothAreOnByDefault() async throws {
        let server = try server(), reports = reports(server)
        try SafeFile.write(Data(Self.crash.utf8), to: reports.crashFile)
        await reports.sendCrash()
        await reports.sendStatistics()
        XCTAssertEqual(server.requests.map(\.path), ["/shop/v1/crash", "/shop/v1/stats/ping"])
    }

    /// A shot of the user's account neither sends the report that waits there nor throws it away, and makes no number.
    func testARunThatSendsNothingTouchesNothing() async throws {
        let reports = AlkuGramReports(service: AlkuGramService(), settings: bench.settings)
        try SafeFile.write(Data(Self.crash.utf8), to: reports.crashFile)
        reports.launched()
        await reports.sendCrash()
        await reports.sendStatistics()
        _ = reports.shown(reports.statistics())
        XCTAssertTrue(FileManager.default.fileExists(atPath: reports.crashFile.path))
        XCTAssertNil(bench.settings.string("alkugram.installId"))
    }

    func testBothTurnedOff() async throws {
        bench.settings.set(AlkuGramSwitch.sendStats.key, false)
        bench.settings.set(AlkuGramSwitch.sendCrashes.key, false)
        let server = try server(), reports = reports(server)
        try SafeFile.write(Data(Self.crash.utf8), to: reports.crashFile)
        await reports.sendStatistics()
        await reports.sendCrash()
        XCTAssertTrue(server.requests.isEmpty)
        _ = reports.shown(reports.statistics())
        XCTAssertNil(bench.settings.string("alkugram.installId"), "looking at the page makes no number")
        reports.launched()
        XCTAssertFalse(FileManager.default.fileExists(atPath: reports.crashFile.path))
    }

    func testSendsWhatThePageShows() async throws {
        let server = try server(), reports = reports(server)
        bench.settings.set(AlkuGramSwitch.sendCrashes.key, false)
        let shown = reports.shown(reports.statistics())
        await reports.sendStatistics()
        let sent = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(sent.path, "/shop/v1/stats/ping")
        XCTAssertEqual(NSDictionary(dictionary: sent.object), NSDictionary(dictionary: try XCTUnwrap(JSONSerialization.jsonObject(with: Data(shown.utf8)) as? [String: Any])))
        XCTAssertEqual(Set(sent.object.keys), ["install_id", "version", "build", "os", "device", "lang", "accounts"])
        XCTAssertTrue((sent.object["os"] as? String)?.hasPrefix("Linux") == true)
        XCTAssertFalse(String(decoding: sent.body, as: UTF8.self).contains("\(CloudBench.me)"))
        await reports.sendStatistics()
        XCTAssertEqual(server.requests.count, 1)
        time += 3 * 3600
        await reports.sendStatistics()
        XCTAssertEqual(server.requests.count, 2)
        XCTAssertEqual(server.requests[1].object["install_id"] as? String, sent.object["install_id"] as? String)
        bench.settings.set(AlkuGramSwitch.sendStats.key, false)
        reports.settingsChanged()
        XCTAssertNil(bench.settings.string("alkugram.installId"), "off again: the number is forgotten")
    }

    func testACrash() async throws {
        let server = try server(), reports = reports(server)
        try SafeFile.write(Data(Self.crash.utf8), to: reports.crashFile)
        await reports.sendCrash()
        let sent = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(sent.path, "/shop/v1/crash")
        XCTAssertEqual(Set(sent.object.keys), ["install_id", "build", "version", "os", "device", "kind", "reason", "stack", "time"])
        XCTAssertEqual(sent.object["stack"] as? String, "alkugram(+0x1234)[0x55]\nlibc.so.6(abort+0x10)[0x7f]", "without the user's folder")
        XCTAssertEqual(sent.object["time"] as? Int, 1_699_999_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: reports.crashFile.path))
        time += 30 * 86400
        try SafeFile.write(Data(Self.crash.utf8), to: reports.crashFile)
        await reports.sendCrash()
        XCTAssertEqual(server.requests.count, 1, "too old")
        XCTAssertFalse(reports.exampleCrash().isEmpty)
    }

    /// The handler itself, in a process that crashes: this test binary again, with only the next test.
    func testTheHandlerWritesAReport() throws {
        let file = bench.folder.appendingPathComponent("crash.txt")
        try FileManager.default.createDirectory(at: bench.folder, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath()
        process.arguments = ["AlkuLoomTests.AlkuGramReportsTests/testCrashesWhenAsked"]
        process.environment = ProcessInfo.processInfo.environment.merging(["ALKUGRAM_CRASH_TEST": file.path, "SWIFT_BACKTRACE": "enable=no"]) { $1 }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationReason, .uncaughtSignal, "the system still ends it")
        XCTAssertEqual(process.terminationStatus, SIGSEGV)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix("kind=SIGSEGV\ntime="))
        XCTAssertTrue(text.contains("build=9\nreason=Signal 11\n--stack--\n"))
        XCTAssertGreaterThan(text.components(separatedBy: "--stack--\n")[1].split(separator: "\n").count, 3)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertNotNil(AlkuGramReports(service: AlkuGramService(), settings: bench.settings).crash(text))
    }

    func testCrashesWhenAsked() throws {
        guard let path = ProcessInfo.processInfo.environment["ALKUGRAM_CRASH_TEST"] else { return }
        XCTAssertEqual(alkucloud_catch_crashes(path, "build=9\n"), 0)
        raise(SIGSEGV)
    }
}

/// All that is asked of AlkuGram's servers, feature by feature: nothing in a run that is not the user's own, with every feature
/// on and everything there to be sent (Telegram is not asked for a proof either); the Mac's requests in the user's.
@MainActor
final class WholeServiceTests: XCTestCase {
    private func run(_ service: AlkuGramService, _ bench: CloudBench, _ keyring: MemoryKeyring) async {
        for item in AlkuGramSwitch.allCases { bench.settings.set(item.key, true) }
        bench.chat(2001, "Marina")
        bench.settings.set("alkugram.hidden.modePeers", ["\(CloudBench.me):2001"])
        try? SafeFile.write(Data(AlkuGramReportsTests.crash.utf8), to: bench.settings.url.deletingLastPathComponent().appendingPathComponent("crash-report.txt"))
        let key = bench.key, cloud = AlkuGramCloud(bench.account, service: service, settings: bench.settings, keyring: keyring) { .success(key) }
        cloud.reports.now = { 1_700_000_000 }
        await cloud.reports.sendCrash()
        await cloud.reports.sendStatistics()
        cloud.reports.launched()
        _ = await cloud.updates.check(force: false)
        _ = await cloud.updates.check(force: true)
        await cloud.presence.update(force: true)
        _ = cloud.presence.uses(2001)
        await cloud.hidden.update(force: true)
        _ = await cloud.hidden.seal("a", chat: 2001)
        _ = await cloud.hidden.verification(2001)
        for page in cloud.pages() { for row in page.rows { if case let .toggle(_, set) = row.kind { set(true) } } }
        bench.settings.set(AlkuGramSwitch.hiddenEnabled.key, false)
        await cloud.hidden.update(force: true)
    }

    func testNothingLeavesAShotTheDemoOrATest() async throws {
        let server = try XCTUnwrap(AlkuGramStandIn { _ in .init(200, [String: Any]()) }), bench = CloudBench(), keyring = MemoryKeyring()
        await run(AlkuGramService(standIn: server.port, isOpen: false), bench, keyring)
        XCTAssertEqual(server.requests.map(\.path), [])
        XCTAssertEqual(bench.telegram.requests.map(\.type), [])
        XCTAssertTrue(keyring.items.isEmpty)
        // The same with the service as the app makes it.
        let real = CloudBench()
        await run(AlkuGramService(), real, keyring)
        XCTAssertEqual(real.telegram.requests.map(\.type), [])
    }

    private func server() throws -> AlkuGramStandIn {
        try XCTUnwrap(AlkuGramStandIn { request in
            switch request.path {
            case "/presence/session": return .init(200, ["token": "t", "expires": 7 * 86400])
            case "/presence": return .init(200, ["v": 3, "h": [String]()])
            case "/keys/register", "/keys/remove": return .init(204)
            default: return .init(200, [String: Any]())
            }
        })
    }

    /// What the user's own run does at a launch, with the settings as they are.
    private func launch(_ bench: CloudBench, _ server: AlkuGramStandIn, withKey: Bool = true) async -> AlkuGramCloud {
        let key = bench.key
        let cloud = AlkuGramCloud(bench.account, service: AlkuGramService(standIn: server.port), settings: bench.settings, keyring: MemoryKeyring()) { withKey ? .success(key) : .failure(.missing) }
        try? SafeFile.write(Data(AlkuGramReportsTests.crash.utf8), to: cloud.reports.crashFile)
        cloud.reports.now = { 1_700_000_000 }
        await launch(cloud)
        return cloud
    }
    private func launch(_ cloud: AlkuGramCloud) async {
        await cloud.presence.update()
        await cloud.hidden.update()
        _ = await cloud.updates.check(force: false)
        await cloud.reports.sendCrash()
        await cloud.reports.sendStatistics()
    }
    private static let atLaunch = ["/presence/session", "/presence", "/keys/register", "/shop/v1/app/latest?platform=linux", "/shop/v1/crash", "/shop/v1/stats/ping"]

    /// A new installation, nothing touched in Settings: the Mac's requests, each once, and no others.
    func testALaunchAsksWhatTheMacAsks() async throws {
        let server = try server(), bench = CloudBench(), cloud = await launch(bench, server)
        XCTAssertEqual(server.requests.map(\.path), Self.atLaunch)
        XCTAssertEqual(server.requests.first?.object["register"] as? Bool, true)
        await launch(cloud)
        XCTAssertEqual(server.requests.count, Self.atLaunch.count, "a click into the window asks nothing again")
    }

    /// On the Mac ghost and spy mode are about what Telegram tells others; these requests go as always.
    func testGhostAndSpyModeChangeNothingHere() async throws {
        let server = try server(), bench = CloudBench()
        bench.settings.set(AlkuGramSwitch.ghostMode.key, true)
        bench.settings.set(AlkuGramSwitch.spyMode.key, true)
        _ = await launch(bench, server)
        XCTAssertEqual(server.requests.map(\.path), Self.atLaunch)
    }

    func testEverySwitchStopsItsOwn() async throws {
        let own: [(AlkuGramSwitch, [String])] = [
            (.checkUpdates, ["/shop/v1/app/latest?platform=linux"]), (.sendStats, ["/shop/v1/stats/ping"]), (.sendCrashes, ["/shop/v1/crash"]), (.hiddenEnabled, ["/keys/register"]), (.showAlkBadges, ["/presence"]),
        ]
        for (item, stopped) in own {
            let server = try server(), bench = CloudBench()
            bench.settings.set(item.key, false)
            _ = await launch(bench, server)
            XCTAssertEqual(server.requests.map(\.path), Self.atLaunch.filter { !stopped.contains($0) }, item.rawValue)
        }
        // Not shown to others, as on the Mac: the list is still read, and the account is not put into it.
        let server = try server(), bench = CloudBench()
        bench.settings.set(AlkuGramSwitch.showAlkuGramPresence.key, false)
        _ = await launch(bench, server)
        XCTAssertEqual(server.requests.map(\.path), Self.atLaunch)
        XCTAssertNil(server.requests.first?.object["register"])
    }

    /// Without the client key the badge asks neither the server nor Telegram, says why, and the rest works.
    func testWithoutTheClientKey() async throws {
        let server = try server(), bench = CloudBench()
        bench.settings.set(AlkuGramSwitch.hiddenEnabled.key, false)
        let cloud = await launch(bench, server, withKey: false)
        for _ in 0..<3 { await cloud.presence.update(force: true) }
        XCTAssertEqual(server.requests.map(\.path), Self.atLaunch.filter { !$0.hasPrefix("/presence") && $0 != "/keys/register" })
        XCTAssertEqual(bench.telegram.requests.map(\.type), [])
        XCTAssertEqual(cloud.pages().first { $0.id == "alk" }?.footer?.contains(AlkuGramClientKey.Problem.missing.words), true)
    }

    /// Every step with an open door does reach the server: the first test above would notice.
    func testEveryStepWithTheDoorOpen() async throws {
        let server = try server()
        await run(AlkuGramService(standIn: server.port), CloudBench(), MemoryKeyring())
        XCTAssertEqual(Set(server.requests.map(\.path)), ["/shop/v1/crash", "/shop/v1/stats/ping", "/shop/v1/app/latest?platform=linux", "/presence/session", "/presence", "/keys/register", "/keys/lookup", "/keys/remove"])
    }

    // MARK: The accounts that are not open

    private func other(_ bench: CloudBench, _ service: AlkuGramService, _ settings: LocalSettings, _ keyring: MemoryKeyring, user: Int64 = CloudBench.me) -> (AlkuGramAccounts, AccountFolder) {
        let key = bench.key, others = AlkuGramAccounts(service: service, settings: settings, keyring: keyring) { .success(key) }
        others.now = { 1_700_000_000 }
        others.patience = 0.1
        return (others, AccountFolder(name: "2", url: bench.folder, info: AccountInfo(userId: user, firstName: "", lastName: "", phone: "", testDC: false)))
    }

    /// Registered as the open one, but the list of who uses AlkuGram is not read again.
    func testAnotherAccountIsRegisteredAndTakenOut() async throws {
        let server = try server(), bench = CloudBench(), settings = bench.settings, keyring = MemoryKeyring()
        let (others, folder) = other(bench, AlkuGramService(standIn: server.port), settings, keyring)
        XCTAssertTrue(others.isDue(folder))
        await others.update(folder, bench.account)
        XCTAssertEqual(server.requests.map(\.path), ["/presence/session", "/keys/register"])
        XCTAssertEqual(server.requests.first?.object["register"] as? Bool, true)
        XCTAssertEqual(keyring.items.count, 1)
        // Nothing until a day has passed.
        others.now = { 1_700_000_000 + 3600 }
        XCTAssertFalse(others.isDue(folder))
        await others.update(folder, bench.account, force: true)
        XCTAssertEqual(server.requests.count, 2)
        others.now = { 1_700_000_000 + 25 * 3600 }
        XCTAssertTrue(others.isDue(folder))
        // Both switches off: taken out once.
        settings.set(AlkuGramSwitch.showAlkuGramPresence.key, false)
        settings.set(AlkuGramSwitch.hiddenEnabled.key, false)
        await others.update(folder, bench.account, force: true)
        XCTAssertEqual(server.requests.map(\.path).suffix(2), ["/presence/session", "/keys/remove"])
        XCTAssertEqual(server.requests[2].object["unregister"] as? Bool, true)
        others.now = { 1_700_000_000 + 90 * 3600 }
        XCTAssertFalse(others.isDue(folder))
    }

    func testAnotherAccountIsLeftAlone() async throws {
        let server = try server(), bench = CloudBench(), keyring = MemoryKeyring()
        let (shut, folder) = other(bench, AlkuGramService(standIn: server.port, isOpen: false), bench.settings, keyring)
        XCTAssertFalse(shut.isDue(folder))
        await shut.update(folder, bench.account, force: true)
        // Somebody else signed in there meanwhile.
        let (others, wrong) = other(bench, AlkuGramService(standIn: server.port), bench.settings, keyring, user: 77)
        await others.update(wrong, bench.account)
        XCTAssertFalse(others.isDue(wrong), "not again before a while")
        XCTAssertEqual(server.requests.map(\.path), [])
        XCTAssertEqual(bench.telegram.requests.map(\.type), [])
        XCTAssertTrue(keyring.items.isEmpty)
        var test = folder
        test.info?.testDC = true
        XCTAssertFalse(others.isDue(test))
    }

    /// A server that does not answer is asked again after a while, not at once.
    func testAFailureWaits() async throws {
        let server = try XCTUnwrap(AlkuGramStandIn { _ in .init(500, [String: Any]()) }), bench = CloudBench()
        let (others, folder) = other(bench, AlkuGramService(standIn: server.port), bench.settings, MemoryKeyring())
        await others.update(folder, bench.account)
        let count = server.requests.count
        XCTAssertGreaterThan(count, 0)
        XCTAssertFalse(others.isDue(folder))
        await others.update(folder, bench.account)
        XCTAssertEqual(server.requests.count, count)
        others.now = { 1_700_000_000 + 1000 }
        XCTAssertTrue(others.isDue(folder))
    }
}

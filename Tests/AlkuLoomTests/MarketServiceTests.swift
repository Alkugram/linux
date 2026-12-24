@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import Glibc
import TDClient
import XCTest

/// MarketService: nothing leaves a run that is not the user's own, and what it promises the services. All against 127.0.0.1.
@MainActor
final class MarketServiceTests: XCTestCase {
    static func settings(_ on: AlkuGramSwitch...) -> LocalSettings {
        let settings = LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent("market-\(UUID().uuidString)/settings.json"))
        for item in on { settings.set(item.key, true) }
        return settings
    }
    static let everything = AlkuGramSwitch.allCases

    private func failure(_ body: () async throws -> Void) async -> MarketService.Failure? {
        do { try await body(); return nil } catch { return error as? MarketService.Failure }
    }

    /// A run that is not the user's own (a shot, the demo, a test): nothing, with every switch on.
    func testNothingLeavesOtherRuns() async throws {
        let settings = Self.settings()
        for item in Self.everything { settings.set(item.key, true) }
        let asked = Counter()
        var routes = 0
        let service = MarketService(settings: settings, addresses: MarketService.addresses) { routes += 1; return .direct }
        service.transport = { _ in asked.add(); return .init(status: 200) }
        XCTAssertFalse(service.isOpen || service.maySignIn || service.may(nil))
        for site in MarketService.Site.allCases {
            for feature in Self.everything.map(Optional.some) + [nil] {
                let failed = await failure { _ = try await service.ask(site, "/x", for: feature, signed: site == .mrkt) }
                XCTAssertEqual(failed, .notAllowed)
            }
        }
        XCTAssertEqual(asked.count, 0)
        XCTAssertEqual(routes, 0)
    }

    /// The user's own run asks the real addresses. The wire is this test's: nothing leaves.
    func testTheUsersRunAsksTheRealAddresses() async throws {
        let seen = Urls()
        let service = MarketService(settings: Self.settings(), addresses: MarketService.addresses, allowed: true) { .direct }
        service.transport = { seen.add($0.url); return .init(status: 200, data: Data("{}".utf8)) }
        _ = try await service.ask(.tonapi, "/nfts/x", for: nil)
        let failed = await failure { _ = try await service.ask(.portals, "/collections", for: .giftMarketPrices) }
        XCTAssertEqual(failed, .switchedOff, "off until switched on, as on the Mac")
        XCTAssertEqual(seen.all, ["https://tonapi.io/v2/nfts/x"])
    }
    private final class Urls: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func add(_ url: String) { lock.withLock { list.append(url) } }
        var all: [String] { lock.withLock { list } }
    }

    /// One local address among real ones does not open the rest.
    func testLocalAddressesOpenOnlyThemselves() async throws {
        let web = try MarketStandIn { _ in .init([1]) }
        var addresses = MarketService.addresses
        addresses[.tonapi] = MarketService.local(port: web.port)[.tonapi]
        let service = MarketService(settings: Self.settings(), addresses: addresses) { .direct }
        let failed = await failure { _ = try await service.ask(.tonapi, "/x", for: nil) }
        XCTAssertEqual(failed, .notAllowed)
        XCTAssertEqual(web.seen.count, 0)
    }

    /// The addresses stand in one table, and no file talks to the network but this one and AlkuGram's own service, which has
    /// a gate and a test of its own (`WholeServiceTests`) and may not name these hosts either.
    func testOneDoor() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let hosts = ["portal-market.com", "tgmrkt.io", "mrkt.land", "api.kucoin.com", "tonapi.io/", "toncenter.com/", "https://tonapi", "https://toncenter"]
        for folder in ["AlkuLoom", "alkugram", "AlkuCore", "AlkuDesktop"] {
            for case let file as URL in try XCTUnwrap(FileManager.default.enumerator(at: sources.appendingPathComponent(folder), includingPropertiesForKeys: nil)) where file.pathExtension == "swift" {
                guard file.lastPathComponent != "MarketService.swift" else { continue }
                let text = try String(contentsOf: file, encoding: .utf8)
                for host in hosts { XCTAssertFalse(text.contains(host), "\(file.lastPathComponent) names \(host)") }
                guard file.lastPathComponent != "AlkuGramService.swift" else { XCTAssertFalse(text.contains("URLSession")); continue }
                XCTAssertFalse(text.contains("alkufetch_run") || text.contains("URLSession"), file.lastPathComponent)
            }
        }
    }

    private func make(_ web: MarketStandIn, _ settings: LocalSettings, route: MarketService.Route = .direct) -> MarketService {
        let service = MarketService(settings: settings, addresses: MarketService.local(port: web.port)) { route }
        service.sleep = { _ in }
        return service
    }

    func testSwitchesCloseTheirRequests() async throws {
        let web = try MarketStandIn { _ in .init(["a": 1]) }
        let settings = Self.settings(), service = make(web, settings)
        func ask(_ signed: Bool = false) async -> MarketService.Failure? { await failure { _ = try await service.ask(.portals, "/x", for: .giftMarketPrices, signed: signed) } }
        var failed = await ask()
        XCTAssertEqual(failed, .switchedOff)
        settings.set(AlkuGramSwitch.giftMarketPrices.key, true)
        failed = await ask()
        XCTAssertNil(failed)
        failed = await ask(true)
        XCTAssertNil(failed)
        XCTAssertEqual(web.seen.count, 2)
        settings.set(AlkuGramSwitch.giftMarketPrices.key, false)
        failed = await ask()
        XCTAssertEqual(failed, .switchedOff, "not even from memory")
        failed = await ask(true)
        XCTAssertEqual(failed, .switchedOff)
        XCTAssertEqual(web.seen.count, 2)
    }

    /// Turned off while a request waits for its turn: it is not sent.
    func testSwitchedOffWhileWaiting() async throws {
        let hold = DispatchSemaphore(value: 0)
        let web = try MarketStandIn { _ in hold.wait(); return .init(["a": 1]) }
        let settings = Self.settings(.giftMarketPrices), service = make(web, settings)
        async let first: Void = { _ = try await service.ask(.portals, "/1", for: .giftMarketPrices) }()
        while web.seen.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
        // Only now, or the second might be the first under load; and it has to be in the queue before the switch goes off.
        async let second = failure { _ = try await service.ask(.portals, "/2", for: .giftMarketPrices) }
        while service.waiting[.portals] != 2 { try await Task.sleep(nanoseconds: 1_000_000) }
        settings.set(AlkuGramSwitch.giftMarketPrices.key, false)
        hold.signal()
        hold.signal()
        try await first
        let failed = await second
        XCTAssertEqual(failed, .switchedOff)
        XCTAssertEqual(web.seen.count, 1)
    }

    func testOneAtATimeWithPausesAndMemory() async throws {
        let web = try MarketStandIn { _ in .init(["a": 1]) }
        let service = MarketService(settings: Self.settings(.giftMarketPrices), addresses: MarketService.local(port: web.port)) { .direct }
        let flying = Counter()
        service.transport = { wire in
            flying.enter()
            try? await Task.sleep(nanoseconds: 5_000_000)
            let reply = await MarketService.fetch(wire)
            flying.leave()
            return reply
        }
        var clock = Date(timeIntervalSince1970: 1_800_000_000), slept: [TimeInterval] = []
        service.now = { clock }
        service.sleep = { slept.append($0); clock += $0 }
        async let a = service.ask(.portals, "/a", for: .giftMarketPrices)
        async let same = service.ask(.portals, "/a", for: .giftMarketPrices)
        async let b = service.ask(.portals, "/b", query: [("q", "Night Shift & more")], for: .giftMarketPrices)
        let first = try await (a, same, b).0
        XCTAssertEqual(flying.most, 1)
        // Which of them starts first is the system's choice.
        XCTAssertEqual(web.seen.map(\.path).sorted(), ["/portals/a", "/portals/b"])
        XCTAssertEqual(web.seen.first { $0.path == "/portals/b" }?.query, ["q": "Night Shift & more"])
        XCTAssertEqual(slept.count, 1)
        XCTAssertEqual(slept[0], 0.6, accuracy: 0.01)
        clock += 60
        let old = try await service.ask(.portals, "/a", for: .giftMarketPrices)
        XCTAssertEqual(old.date, first.date, "an answer from memory keeps its time")
        clock += 601
        _ = try await service.ask(.portals, "/a", for: .giftMarketPrices)
        XCTAssertEqual(web.seen.count, 3)
    }

    /// A site that says "too many" is asked once more, then left alone for ten minutes; other failures are not repeated at once.
    func testLimitsAndErrors() async throws {
        let web = try MarketStandIn { $0.path.hasPrefix("/mrkt") ? .init(status: 429) : $0.path.hasSuffix("/away") ? .init(status: 302, headers: ["Location": "/portals/ok"]) : .init(status: 401) }
        let service = make(web, Self.settings(.giftMarketPrices))
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        service.now = { clock }
        service.sleep = { clock += $0 }
        for path in ["/a", "/b"] {
            let failed = await failure { _ = try await service.ask(.mrkt, path, for: .giftMarketPrices) }
            XCTAssertEqual(failed, .busy)
        }
        XCTAssertEqual(web.seen.count, 2)
        for _ in 0..<2 {
            let failed = await failure { _ = try await service.ask(.portals, "/a", for: .giftMarketPrices) }
            XCTAssertEqual(failed, .refused(401))
        }
        XCTAssertEqual(web.seen.count, 3)
        let failed = await failure { _ = try await service.ask(.portals, "/away", for: .giftMarketPrices) }
        XCTAssertEqual(failed, .refused(302), "redirects are not followed")
        XCTAssertEqual(web.seen.count, 4)
        clock += 700
        _ = await failure { _ = try await service.ask(.mrkt, "/a", for: .giftMarketPrices) }
        XCTAssertEqual(web.seen.count, 6)
    }

    // MARK: The proxy

    private func proxies(_ type: [String: Any], enabled: Bool = true) -> TDObject {
        TDObject("addedProxies", ["proxies": [["@type": "addedProxy", "id": 1, "last_used_date": 0, "is_enabled": enabled, "comment": "",
                                               "proxy": ["@type": "proxy", "server": "10.0.0.7", "port": 1080, "type": type] as [String: Any]] as [String: Any]]])
    }

    func testRoutes() {
        XCTAssertEqual(MarketService.route(TDObject("addedProxies", ["proxies": [] as [Any]])), .direct)
        XCTAssertEqual(MarketService.route(proxies(["@type": "proxyTypeSocks5", "username": "a@b", "password": "p:w"])), .through("socks5h://a%40b:p%3Aw@10.0.0.7:1080"))
        XCTAssertEqual(MarketService.route(proxies(["@type": "proxyTypeSocks5", "username": "", "password": ""])), .through("socks5h://10.0.0.7:1080"))
        for type in ["proxyTypeMtproto", "proxyTypeWeb", "proxyTypeHttp"] {
            XCTAssertEqual(MarketService.route(proxies(["@type": type, "secret": "00", "path": ""])), .closed, type)
            XCTAssertEqual(MarketService.route(proxies(["@type": type, "secret": "00", "path": ""], enabled: false)), .direct, type)
        }
    }

    func testAProxyThatCannotCarryItStopsTheRequest() async throws {
        let web = try MarketStandIn { _ in .init(["a": 1]) }
        let server = FakeTDServer()
        let account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("market-\(UUID().uuidString)"), testDC: true, credentials: .tdlibSampleForTestDC),
                              client: TDClient(fake: server))
        let service = MarketService(account: account, settings: Self.settings(.giftMarketPrices), addresses: MarketService.local(port: web.port))
        // Not known is as good as closed.
        for _ in 0..<2 {
            let failed = await failure { _ = try await service.ask(.portals, "/a", for: .giftMarketPrices) }
            XCTAssertEqual(failed, .proxy)
            server.on("getProxies", proxies(["@type": "proxyTypeMtproto", "secret": "00"]))
        }
        XCTAssertEqual(web.seen.count, 0)
    }

    /// The request goes to the SOCKS server and nowhere else, whatever the environment's NO_PROXY says.
    func testSocksProxyCarriesTheRequest() async throws {
        setenv("NO_PROXY", "*", 1)
        defer { unsetenv("NO_PROXY") }
        let web = try MarketStandIn { _ in .init(["a": "direct"]) }
        let socks = try Socks()
        let service = make(web, Self.settings(.giftMarketPrices), route: .through("socks5h://127.0.0.1:\(socks.port)"))
        let answer = try await service.ask(.portals, "/a", for: .giftMarketPrices)
        XCTAssertEqual(answer.object?["a"] as? String, "proxied")
        XCTAssertEqual(web.seen.count, 0)
    }

    /// A SOCKS5 server for one connection that answers the request behind it itself.
    private final class Socks {
        let port: UInt16
        private let listener: Int32
        init() throws {
            let listener = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
            self.listener = listener
            var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = UInt32(0x7f000001).bigEndian
            let bound = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) == 0 && listen(listener, 4) == 0 && getsockname(listener, $0, &size) == 0 } }
            guard bound else { throw POSIXError(.EADDRNOTAVAIL) }
            port = UInt16(bigEndian: address.sin_port)
            Thread.detachNewThread {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                var buffer = [UInt8](repeating: 0, count: 4096)
                _ = read(client, &buffer, 4096)
                _ = write(client, [5, 0] as [UInt8], 2)
                _ = read(client, &buffer, 4096)
                _ = write(client, [5, 0, 0, 1, 127, 0, 0, 1, 0, 1] as [UInt8], 10)
                _ = read(client, &buffer, 4096)
                let reply = Array("HTTP/1.1 200 OK\r\nContent-Length: 15\r\nConnection: close\r\n\r\n{\"a\":\"proxied\"}".utf8)
                _ = write(client, reply, reply.count)
                close(client)
            }
        }
        deinit { close(listener) }
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var inside = 0
    private(set) var count = 0, most = 0
    func add() { lock.withLock { count += 1 } }
    func enter() { lock.withLock { inside += 1; most = max(most, inside) } }
    func leave() { lock.withLock { inside -= 1 } }
}

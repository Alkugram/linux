@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
import TDClient
import XCTest

/// Prices of a collectible gift, against invented markets on 127.0.0.1 and a pretend Telegram.
@MainActor
final class GiftMarketTests: XCTestCase {
    private var server: FakeTDServer!, account: Account!, web: MarketStandIn!, settings: LocalSettings!, desk: MarketDesk!
    private let gift = TDObject(DemoServer.collectible(0)) // Sea Glass on Aquamarine, #2048
    private static let identity = "user=%7B%22id%22%3A1000%7D&hash=abc"

    override func setUp() async throws {
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("market-\(UUID().uuidString)"), testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        server.on("getProxies", TDObject("addedProxies", ["proxies": [] as [Any]]))
        server.on("searchPublicChat") { TDObject("chat", ["id": $0.string("username") == "portals" ? 91 : 92, "type": ["@type": "chatTypePrivate", "user_id": $0.string("username") == "portals" ? 91 : 92] as [String: Any]]) }
        server.on("getMainWebApp") { request in
            let page = request.int("bot_user_id") == 91 ? "https://portals.example" : "https://mrkt.example:8443"
            return TDObject("mainWebApp", ["url": ["@type": "webAppUrl", "url": page + "/app?x=1#tgWebAppData=" + Self.identity.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! + "&tgWebAppVersion=9", "require_same_origin": false] as [String: Any],
                                           "mode": ["@type": "webAppOpenModeCompact"] as [String: Any]])
        }
        web = try MarketStandIn.demo()
        settings = MarketServiceTests.settings(.giftMarketPrices)
        make(MarketService.local(port: web.port))
    }

    private func make(_ addresses: [MarketService.Site: String]) {
        let service = MarketService(account: account, settings: settings, addresses: addresses)
        service.sleep = { _ in }
        desk = MarketDesk(account: account, service: service)
    }

    override func tearDown() async throws {
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl")
        for sent in server.requests { XCTAssertEqual(schema.problems(sent), [], sent.type) }
    }

    private func look(_ gift: TDObject? = nil) async {
        var done = false
        desk.look(at: gift ?? self.gift, wanted: { true }) { done = true }
        for _ in 0..<500 where !done { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done)
    }

    private func text(_ id: String, _ gift: TDObject? = nil) -> String? {
        desk.rows(for: gift ?? self.gift).first { $0.id == id }.map { $0.spans.compactMap { span in if case let .record(fields) = span { return fields["text"]?.asString }; return nil }.joined() }
    }

    /// In a run that is not the user's own, with every switch on, a gift's window asks nobody: not the markets, and not Telegram for a sign-in.
    func testOtherRunsAskNobody() async throws {
        for item in AlkuGramSwitch.allCases { settings.set(item.key, true) }
        make(MarketService.addresses)
        let asked = Counter()
        desk.service.transport = { _ in asked.add(); return .init(status: 200) }
        desk.look(at: gift, wanted: { true }) { XCTFail("nothing was asked") }
        do {
            _ = try await desk.gifts.info(.init(collection: "Loom Shuttle", number: 1, model: "Moss", backdrop: "Black"))
            XCTFail("answered")
        } catch { XCTAssertEqual(error as? MarketService.Failure, .notAllowed) }
        XCTAssertEqual(asked.count, 0)
        XCTAssertEqual(server.requests.count, 0)
        XCTAssertTrue(desk.rows(for: gift).isEmpty)
    }

    /// Off, as at first: a gift's window asks nobody.
    func testOffByDefault() async throws {
        settings.set(AlkuGramSwitch.giftMarketPrices.key, nil)
        desk.look(at: gift, wanted: { true }) { XCTFail("nothing was asked") }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(web.seen.count + server.requests.count, 0)
    }

    /// Telegram gives no sign-in: Portals is asked without a word of who asks. MRKT, which wants one, is not asked.
    func testPricesWithoutIdentity() async throws {
        server.on("searchPublicChat", TDObject("error", ["code": 400, "message": "USERNAME_NOT_OCCUPIED"]))
        await look()
        let seen = web.seen
        XCTAssertEqual(Set(seen.map { $0.path.split(separator: "/")[0] }), ["portals", "kucoin"])
        XCTAssertFalse(seen.contains { $0.headers["authorization"] != nil || $0.headers["cookie"] != nil || $0.headers["origin"] != nil || !$0.body.isEmpty })
        XCTAssertEqual(Set(server.requests.map(\.type)), ["getProxies", "searchPublicChat"])
        XCTAssertEqual(seen.first { $0.query["external_collection_number"] != nil }?.query["external_collection_number"], "2048")
        // Sales need a sign-in (401 here), so the estimate stands on the floor.
        XCTAssertNil(text("alkuSales"))
        XCTAssertTrue(try XCTUnwrap(text("alkuMarketValue")).hasPrefix("≈5"), text("alkuMarketValue") ?? "")
        XCTAssertTrue(try XCTUnwrap(text("alkuMarketValue")).contains("~$"))
        XCTAssertTrue(try XCTUnwrap(text("alkuSource")).hasPrefix("Portals, KuCoin · "))
        XCTAssertEqual(desk.floor("model", of: gift)?.count, 2)
        XCTAssertNil(desk.floor("symbol", of: gift))
        await look()
        XCTAssertEqual(web.seen.count, seen.count, "remembered")
    }

    /// The one switch signs in too, as on the Mac.
    func testPricesWithIdentity() async throws {
        await look()
        let portals = web.seen.filter { $0.path.hasPrefix("/portals") }, mrkt = web.seen.filter { $0.path.hasPrefix("/mrkt") }
        XCTAssertTrue(portals.allSatisfy { $0.headers["authorization"] == "tma " + Self.identity && $0.headers["origin"] == "https://portals.example" })
        XCTAssertEqual(mrkt.first?.path, "/mrkt/auth")
        XCTAssertEqual(mrkt.first?.json["data"] as? String, Self.identity)
        XCTAssertTrue(mrkt.dropFirst().allSatisfy { $0.headers["authorization"] == "demo-token" && $0.headers["origin"] == "https://mrkt.example:8443" })
        XCTAssertNil(web.seen.first { $0.path.hasPrefix("/kucoin") }?.headers["authorization"], "only the market that was signed in to")
        XCTAssertEqual(text("alkuSales")?.contains("·\u{a0}7"), true, text("alkuSales") ?? "")
        XCTAssertTrue(try XCTUnwrap(text("alkuSource")).hasPrefix("Portals, MRKT, KuCoin · "))
        XCTAssertEqual(server.requests("getMainWebApp").count, 2)
        // Only questions, on either side.
        let paths: Set = ["/portals/collections", "/portals/collections/filters", "/portals/nfts/search", "/portals/market/actions/", "/mrkt/auth", "/mrkt/gifts/collections", "/mrkt/gifts/models",
                          "/mrkt/gifts/backdrops", "/mrkt/gifts/saling", "/mrkt/feed", "/kucoin/market/orderbook/level1"]
        XCTAssertTrue(paths.isSuperset(of: web.seen.map(\.path)))
        XCTAssertEqual(Set(server.requests.map(\.type)), ["getProxies", "searchPublicChat", "getMainWebApp"])

        // Turned off: nothing is asked and nothing shown; on again, the old sign-in is gone.
        settings.set(AlkuGramSwitch.giftMarketPrices.key, false)
        desk.settingsChanged()
        let before = web.seen.count
        desk.look(at: gift, wanted: { true }) { XCTFail("nothing was asked") }
        XCTAssertTrue(desk.rows(for: gift).isEmpty)
        XCTAssertEqual(web.seen.count, before)
        settings.set(AlkuGramSwitch.giftMarketPrices.key, true)
        desk.settingsChanged()
        await look()
        XCTAssertEqual(server.requests("getMainWebApp").count, 4)
    }

    func testAListedGiftOpensItsMarket() async throws {
        let listed = TDObject(DemoServer.collectible(2))
        await look(listed)
        XCTAssertTrue(try XCTUnwrap(text("alkuListed", listed)).hasPrefix("Portals · 4"))
        guard case let .record(link)? = desk.rows(for: listed).first(where: { $0.id == "alkuMarket" })?.spans.first else { return XCTFail() }
        XCTAssertEqual(link["link"]?.asString, "https://t.me/portals?startapp=collection-demo-loom-shuttle")
    }

    func testFailureIsSaidAndTheWindowsEndStopsTheRest() async throws {
        web.reply { _ in .init(status: 503) }
        await look()
        XCTAssertNotNil(text("alkuMarketFailed"))
        XCTAssertNil(text("alkuMarketValue"))
        web.reply { DemoMarket(now: Date()).reply($0) }
        let before = web.seen.count
        make(MarketService.local(port: web.port))
        var looks = 0, done = false
        desk.look(at: gift, wanted: { looks += 1; return looks < 3 }) { done = true }
        for _ in 0..<300 where !done { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(web.seen.count - before, 2)
    }

    func testMiniAppAddresses() {
        XCTAssertEqual(MarketSignIn.read("https://a.example/x?y=1#tgWebAppData=a%3Db%26c%3Dd&tgWebAppVersion=8"), .init(data: "a=b&c=d", origin: "https://a.example"))
        XCTAssertNil(MarketSignIn.read("https://a.example/x"))
        XCTAssertNil(MarketSignIn.read("https://a.example/#tgWebAppVersion=8"))
    }

    // MARK: The estimate

    private func sale(_ price: Double, days: Double, model: String? = nil, backdrop: String? = nil, number: Int = 0) -> GiftSale { GiftSale(price: price, time: 1_800_000_000 - days * 86400, number: number, model: model, backdrop: backdrop) }

    func testEstimates() throws {
        var input = GiftValuation.Input(now: 1_800_000_000)
        XCTAssertNil(GiftValuation(input))
        (input.collectionFloor, input.modelFloor) = (4, 4.4)
        // An ordinary gift: its model's floor.
        XCTAssertEqual(try XCTUnwrap(GiftValuation(input)).value, 4.4)
        XCTAssertNil(GiftValuation(input)?.range)
        // Pulled down to its sales, never under the collection's floor; old sales and black ones do not count.
        input.modelSales = [sale(4.0, days: 1), sale(4.0, days: 2), sale(4.0, days: 3), sale(90, days: 1, backdrop: "Onyx Black"), sale(90, days: 9)]
        XCTAssertEqual(try XCTUnwrap(GiftValuation(input)).value, 4.2, accuracy: 0.001)
        // A rare model without sales: under its floor, with a range.
        (input.modelFloor, input.modelSales) = (12, [])
        let rare = try XCTUnwrap(GiftValuation(input))
        XCTAssertEqual(rare.value, 10.2, accuracy: 0.001)
        XCTAssertTrue(rare.lowConfidence && rare.range?.contains(10.2) == true)
        // A backdrop with a premium: the median of its sales, each brought to an ordinary model.
        (input.modelFloor, input.backdrop, input.backdropAsk) = (4, "Black", 50)
        input.modelFloors = ["raremodel": 10]
        input.backdropSales = [sale(40, days: 1), sale(80, days: 2, model: "Rare Model"), sale(42, days: 3)]
        XCTAssertEqual(try XCTUnwrap(GiftValuation(input)).value, 40, accuracy: 0.001)
        // Black on black sells higher, but not above what is asked for the same.
        input.monochrome = true
        XCTAssertEqual(try XCTUnwrap(GiftValuation(input)).value, 60, accuracy: 0.001)
        input.comboAsk = 55
        XCTAssertEqual(try XCTUnwrap(GiftValuation(input)).value, 55, accuracy: 0.001)
    }

    func testSalesOfBothMarketsCountOnce() {
        let merged = GiftSale.merged([sale(5, days: 2, number: 7), sale(5.01, days: 2.0005, number: 7), sale(6, days: 1, number: 7), sale(5, days: 2), sale(5, days: 2)])
        XCTAssertEqual(merged.map(\.price), [6, 5, 5, 5])
    }

    func testFormats() {
        XCTAssertEqual(MarketFormat.plain("Onyx-Black №2"), "onyxblack2")
        XCTAssertEqual(MarketFormat.date("2026-12-22T10:00:00"), MarketFormat.date("2026-12-22T10:00:00.000Z"))
        XCTAssertEqual(MarketFormat.date(1_800_000_000_000), 1_800_000_000)
        XCTAssertEqual(MarketFormat.mrktTon(2_500_000_000), 2.5)
        XCTAssertNil(MarketFormat.mrktTon("NaN"))
        XCTAssertEqual(MarketFormat.usd(10, rate: 3.12), "~$31.20")
        XCTAssertEqual(MarketFormat.usd(6.4, rate: 3.12), "~$19.97")
        XCTAssertEqual(MarketFormat.usd(1000, rate: 3.12), "~$3,120")
    }
}

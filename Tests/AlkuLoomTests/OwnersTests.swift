@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// Owners of NFTs and +888 numbers and the price of a purchase's day, against 127.0.0.1.
@MainActor
final class OwnersTests: XCTestCase {
    private var web: MarketStandIn!, settings: LocalSettings!, desk: MarketDesk!, server: FakeTDServer!
    private let account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("owners-\(UUID().uuidString)"), testDC: true, credentials: .tdlibSampleForTestDC),
                                  client: TDClient(fake: FakeTDServer()))

    override func setUp() async throws {
        web = try MarketStandIn.demo()
        settings = MarketServiceTests.settings(.showNumberOwnerWallet)
        make()
    }

    private func make(_ addresses: [MarketService.Site: String]? = nil) {
        let service = MarketService(settings: settings, addresses: addresses ?? MarketService.local(port: web.port)) { .direct }
        service.sleep = { _ in }
        desk = MarketDesk(account: account, service: service)
    }

    private func until(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<500 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), what)
    }

    func testAddresses() throws {
        let raw = "0:" + String(repeating: "a5", count: 32), friendly = try XCTUnwrap(TonAddress.friendly(raw))
        XCTAssertTrue(friendly.hasPrefix("UQ") && friendly.count == 48)
        XCTAssertEqual(TonAddress.raw(friendly), raw)
        XCTAssertTrue(TonAddress.isSame(raw.uppercased(), friendly))
        XCTAssertFalse(TonAddress.isSame(DemoMarket.nft, DemoMarket.wallet))
        for bad in ["", "0:12", "UQabc", "x:" + String(repeating: "a", count: 64), "../../x"] { XCTAssertNil(TonAddress.raw(bad), bad) }
        // A known pair: the zero address, bounceable and not, from TON's documentation of the format.
        XCTAssertEqual(TonAddress.raw("EQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAM9c"), "0:" + String(repeating: "0", count: 64))
        XCTAssertEqual(TonAddress.friendly("0:" + String(repeating: "0", count: 64)), "UQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAJKZ")
    }

    func testOtherRunsAskNobody() async throws {
        for item in AlkuGramSwitch.allCases { settings.set(item.key, true) }
        make(MarketService.addresses)
        let asked = Counter()
        desk.service.transport = { _ in asked.add(); return .init(status: 200) }
        desk.look(at: TDObject(DemoMarket.hosted(3)), wanted: { true }) { XCTFail() }
        XCTAssertNil(desk.numberRow("88804175353", usernames: []))
        XCTAssertNil(desk.purchasePrice(TDObject("collectibleItemInfo", ["purchase_date": 1_735_000_000, "cryptocurrency": "TON", "cryptocurrency_amount": "48500000000"])) { XCTFail() })
        for ask in [{ _ = try await self.desk.owners.nft(DemoMarket.nft) }, { _ = try await self.desk.owners.number("88804175353") }, { _ = try await self.desk.rates.rate(at: 1_735_000_000) }] as [() async throws -> Void] {
            do { try await ask(); XCTFail("answered") } catch { XCTAssertEqual(error as? MarketService.Failure, .notAllowed) }
        }
        XCTAssertEqual(asked.count, 0)
    }

    func testTheRealOwnerOfANft() async throws {
        let gift = TDObject(DemoMarket.hosted(3))
        XCTAssertNil(MarketDesk.unowned(TDObject(DemoServer.collectible(3))), "Telegram knows the owner: nobody is asked")
        var changed = false
        desk.look(at: gift, wanted: { true }) { changed = true }
        await until("the owner") { changed }
        XCTAssertEqual(desk.owner(of: gift)?.address, DemoMarket.wallet)
        XCTAssertEqual(web.seen.map(\.path), ["/tonapi/nfts/" + DemoMarket.nft])
    }

    /// With both switches off, as at first, the Mac asks two things still: the owner of such an NFT and the rate of a purchase's day.
    func testWhatIsAskedWithTheSwitchesOff() async throws {
        settings = MarketServiceTests.settings()
        make()
        var came = 0
        desk.look(at: TDObject(DemoMarket.hosted(3)), wanted: { true }) { came += 1 }
        XCTAssertNil(desk.numberRow("88804175353", usernames: []))
        XCTAssertNil(desk.purchasePrice(TDObject("collectibleItemInfo", ["purchase_date": 1_735_000_000, "cryptocurrency": "TON", "cryptocurrency_amount": "48500000000"])) { came += 1 })
        await until("both") { came == 2 }
        XCTAssertEqual(Set(web.seen.map(\.path)), ["/tonapi/nfts/" + DemoMarket.nft, "/kucoin/market/candles"])
    }

    func testFragmentsPages() {
        func page(_ status: String, _ rest: String = "") -> String { "<div><span class=\"tm-section-header-status tm-x\">\n\(status)</span></div>\(rest)" }
        let table = "<a href=\"https://tonviewer.com/other\">x</a><th>Owner</th></tr><td><a href=\"https://tonviewer.com/\(DemoMarket.wallet)\" class=\"tm-wallet\">"
        XCTAssertEqual(Owners.lot(page("Sold", table)).owner, DemoMarket.wallet)
        XCTAssertNil(Owners.lot(page("Sold", table)).sale)
        XCTAssertEqual(Owners.lot(page("For sale")).sale, .fragment)
        XCTAssertEqual(Owners.lot(page("On auction")).sale, .fragmentAuction)
        XCTAssertNil(Owners.lot(page("Sold", table.replacingOccurrences(of: DemoMarket.wallet, with: "javascript"))).owner)
        XCTAssertNil(Owners.lot("").owner)
    }

    func testNumberOwners() async throws {
        let demo = DemoMarket(now: Date())
        let factory = "0:factory"
        var account: [String: Any] = [:], maker = "0:renter", count = 1
        web.reply { request in
            switch request.path {
            case "/toncenter/accountStates": return .init(["accounts": [request.query["address"] == factory ? ["code_hash": "7Jj1I3I5zySNPpF+cFblB8ZjAoxhfwCv9rjbO6kxtN0="] : account]])
            case "/toncenter/transactions": return .init(["transactions": [["in_msg": ["source": maker]]]])
            case "/toncenter/nft/items" where count > 1: return .init(["nft_items": (0..<count).map { ["address": "\($0)"] }])
            default: return demo.reply(request)
            }
        }
        func holder(_ fields: [String: Any]) async throws -> NumberOwner? {
            account = fields
            make()
            return try await desk.owners.number("+888 0417 5353")
        }
        var owner = try await holder(["status": "active", "interfaces": ["wallet_v5r1"]])
        XCTAssertEqual(owner?.address, DemoMarket.wallet)
        XCTAssertEqual(owner?.holder, .wallet(numbers: 1, usernames: ["marina_demo"]))
        XCTAssertEqual(web.seen.first?.path, "/fragment/number/88804175353")
        XCTAssertEqual(Set(web.seen.dropFirst().compactMap { $0.query["address"] ?? $0.query["owner_address"] }), [DemoMarket.wallet])
        count = 6
        owner = try await holder(["status": "uninit"])
        XCTAssertEqual(owner?.label(usernames: ["someone"]).hasPrefix("⚠️"), true, "a farm")
        for (fields, kind) in [(["status": "active", "interfaces": ["nft_sale_getgems_v3"]], .onSale(.getgems)), (["status": "active", "interfaces": ["nft_auction_v1"]], .onSale(.marketplace)),
                               (["status": "active", "interfaces": [String]()], .contract), (["status": "active", "interfaces": ["wallet_v4r2"], "code_hash": "EqNWTBJkEgG/eZu4Z0MlCGGsgpFcst4F/hZVywYuIko="], .contract),
                               (["status": "active", "interfaces": ["wallet_highload_v2"]], .contract)] as [([String: Any], NumberOwner.Holder)] {
            owner = try await holder(fields)
            XCTAssertEqual(owner?.holder, kind)
        }
        maker = factory
        owner = try await holder(["status": "active", "interfaces": ["wallet_highload_v2"]])
        XCTAssertEqual(owner?.holder, .marketapp)
        let before = web.seen.count
        owner = try await desk.owners.number("79991234567")
        XCTAssertNil(owner)
        XCTAssertEqual(web.seen.count, before, "an ordinary number is told to nobody")
    }

    func testTheProfilesRow() async throws {
        XCTAssertNil(desk.numberRow("79991234567", usernames: []))
        var came = 0
        desk.onProfile = { came += 1 }
        XCTAssertNil(desk.numberRow("88804175353", usernames: []))
        XCTAssertNil(desk.numberRow("88804175353", usernames: []))
        await until("the owner") { came == 1 }
        let row = try XCTUnwrap(desk.numberRow("88804175353", usernames: []))
        XCTAssertEqual(row.copy, DemoMarket.wallet)
        XCTAssertTrue(row.value.contains("Fragment, toncenter.com, "))
        XCTAssertEqual(web.seen.filter { $0.path.hasPrefix("/fragment") }.count, 1)
    }

    func testThePriceOfThePurchaseDay() async throws {
        func info(_ coin: String) -> TDObject { TDObject("collectibleItemInfo", ["purchase_date": 1_735_000_123, "currency": "USD", "amount": 100, "cryptocurrency": coin, "cryptocurrency_amount": "48500000000", "url": ""]) }
        XCTAssertNil(desk.purchasePrice(info("BTC")) {})
        var came = false
        XCTAssertNil(desk.purchasePrice(info("TON")) { came = true })
        await until("the rate") { came }
        let text = try XCTUnwrap(desk.purchasePrice(info("TON")) {})
        XCTAssertTrue(text.contains("263.36") || text.contains("263,36"), text) // 48.5 × 5.43 = 263.355
        XCTAssertTrue(text.contains("$5.43 (KuCoin)"), text)
        XCTAssertEqual(web.seen.map(\.query), [["type": "1hour", "symbol": "GRAM-USDT", "startAt": "1734998400", "endAt": "1735002000"]])
    }

    /// The window of a bought name shows Telegram's figure first, then the day's.
    func testTheBoughtNamesWindow() async throws {
        let palette = try XCTUnwrap(Palette.builtIn("day")), emoji = CustomEmoji(account: account, palette: palette)
        let modals = ModalHost(strings: .shared) { _, _ in throw CocoaError(.featureUnsupported) }
        let stars = StarsLibrary(account: account, strings: .shared, modals: modals, avatars: Avatars(account: account, palette: palette, scale: 1), emoji: emoji,
                                 art: GiftArt(emoji: emoji, icons: IconStore(palette: palette, scale: 1), scale: 1), palette: { palette })
        stars.market = desk
        let info = TDObject("collectibleItemInfo", ["purchase_date": 1_735_000_000, "currency": "USD", "amount": 10_000, "cryptocurrency": "TON", "cryptocurrency_amount": "48500000000", "url": ""])
        func fiat() -> String {
            guard case let .record(card) = stars.usernameCard("marina", 2001, info) else { return "" }
            return card["fiat"]?.asString ?? ""
        }
        XCTAssertTrue(fiat().contains("100"), fiat())
        await until("the day's price") { fiat().contains("KuCoin") }
    }
}

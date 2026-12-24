@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// The wallet to look at: the exact requests, amounts without floating point, paging, an account without a wallet, and that
/// nothing here can sign, send or change.
@MainActor
final class WalletTests: XCTestCase {
    private var server: FakeTDServer!
    private var account: Account!
    private var stars: StarsLibrary!
    private var wallet: WalletLibrary!
    private var emoji: CustomEmoji!
    private var before: LocalSettings!

    override func setUp() async throws {
        before = LocalSettings.shared
        LocalSettings.shared = MarketServiceTests.settings()
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("wallet-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day")), icons = IconStore(palette: palette, scale: 1)
        emoji = CustomEmoji(account: account, palette: palette)
        let modals = ModalHost(strings: .shared) { _, _ in throw CocoaError(.featureUnsupported) }
        let art = GiftArt(emoji: emoji, icons: icons, scale: 1)
        stars = StarsLibrary(account: account, strings: .shared, modals: modals, avatars: Avatars(account: account, palette: palette, scale: 1), emoji: emoji, art: art, palette: { palette })
        wallet = WalletLibrary(stars: stars, art: WalletArt(emoji: emoji, gifts: art, icons: icons, scale: 1))
        wallet.gate = { true }
        account.onRawUpdate = { [weak self] in self?.wallet.apply($0) }
    }

    override func tearDown() async throws {
        LocalSettings.shared = before
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl")
        for sent in server.requests { XCTAssertEqual(schema.problems(sent), [], sent.type) }
    }

    private func wait(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), what)
    }

    private func allow(staking: Bool = false) {
        for name in ["can_use_ton_wallet"] + (staking ? ["can_use_ton_wallet_staking"] : []) {
            account.store.apply(TDObject("updateOption", ["name": name, "value": ["@type": "optionValueBoolean", "value": true]]))
        }
    }

    private func state(_ kind: DemoServer.WalletKind, amount: String? = nil) -> TDObject {
        var state = DemoServer.walletState(kind)
        if let amount { state["gram_amount"] = amount }
        return TDObject("updateTonWalletState", ["state": state])
    }

    private func transfer(_ id: String, _ amount: String, spam: Bool = false) -> [String: Any] {
        ["@type": "tonWalletTransaction", "id": id, "peer_address": DemoServer.tonAddress("a5"), "peer_user_id": 0, "peer_domain": "", "date": 1_760_000_000, "fee_amount": "3912400", "is_suspected_spam": spam,
         "state": ["@type": "tonWalletTransactionStateSucceeded", "tx_hash": "QUJD"] as [String: Any],
         "type": ["@type": "tonWalletTransactionTypeTransfer", "amount": amount, "is_gasless": false, "comment": "", "is_comment_encrypted": false] as [String: Any]]
    }

    private func field(_ value: Value, _ name: String) -> Value? { if case let .record(fields) = value { return fields[name] } else { return nil } }

    // MARK: - Amounts

    func testAmounts() {
        let was = Strings.shared.language
        defer { XCTAssertEqual(Strings.shared.language, was) }
        let point = WalletMoney.separator
        func text(_ nanos: Int64, _ digits: Int? = 2) -> String { WalletMoney.text(nanos, digits: digits).replacingOccurrences(of: point, with: "!") }
        XCTAssertEqual(text(0), "0")
        XCTAssertEqual(text(1_000_000_000), "1")
        XCTAssertEqual(text(1_999_999_999), "1!99", "cut, not rounded")
        XCTAssertEqual(text(1_200_000_000), "1!2")
        XCTAssertEqual(text(1, 2), "0!000000001", "too small for two decimals: whole")
        XCTAssertEqual(text(-3_912_400, 5), "0!00391")
        XCTAssertEqual(text(3_912_400, nil), "0!0039124")
        // 2^63 − 1 and beyond what a Double keeps.
        XCTAssertEqual(text(.max, nil).filter(\.isNumber), "9223372036854775807")
        XCTAssertEqual(text(.min, nil).filter(\.isNumber), "9223372036854775808")
        XCTAssertEqual(text(9_007_199_254_740_993, nil).filter(\.isNumber), "9007199254740993")
    }

    func testFiatAndTokens() throws {
        let point = WalletMoney.separator
        XCTAssertEqual(WalletMoney.fiat(1_500_000_000, 3, "$"), "$4\(point)50")
        XCTAssertEqual(WalletMoney.fiat(1_000, 3, "$"), "$0\(point)000003")
        XCTAssertEqual(WalletMoney.fiat(0, 3, "$"), "$0\(point)00")
        XCTAssertEqual(WalletMoney.fine(3_912_400, 3, "$"), "$0\(point)012")
        XCTAssertEqual(WalletMoney.digits(try XCTUnwrap(Decimal(string: "9007199254740993.005")), 2).whole, "9007199254740993")
        XCTAssertEqual(WalletMoney.token("123456789012345678901", decimals: 18).map(WalletMoney.short), "123\(point)46")
        XCTAssertEqual(WalletMoney.token("1500000000000", decimals: 9).map(WalletMoney.short), "1\u{a0}500")
        XCTAssertEqual(WalletMoney.token("123", decimals: 9).map(WalletMoney.short), "0\(point)000000123")
        for bad in ["", "-5", "1e9", "1.5"] { XCTAssertNil(WalletMoney.token(bad, decimals: 9), bad) }
    }

    // MARK: - Requests

    /// Nothing is asked before TDLib allows a wallet, nor in a run that may not ask (a shot of a real account).
    func testNothingIsAskedWithoutLeave() async {
        wallet.start()
        XCTAssertTrue(server.requests.isEmpty, "the account may not have a wallet")
        XCTAssertTrue(wallet.settingsFields.isEmpty)
        allow(staking: true)
        wallet.gate = { false }
        wallet.start()
        wallet.apply(state(.full))
        wallet.loadDeals(); wallet.loadNfts(); wallet.loadStake(); wallet.show("assets")
        wallet.open()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(server.requests.filter { $0.type.contains("Wallet") || $0.type.contains("Currency") }.isEmpty, "a shut gate")
        XCTAssertTrue(wallet.settingsFields.isEmpty)
    }

    func testStateAndRequests() async throws {
        server.on("loadTonWalletState") { [self] _ in server.push(state(.full)); return TDObject("ok") }
        allow(staking: true)
        wallet.start(); wallet.start()
        await wait("the wallet") { wallet.phase == .wallet }
        XCTAssertEqual(server.requests("loadTonWalletState").count, 1)
        XCTAssertEqual(wallet.balance, 1_284_507_250_000)
        XCTAssertEqual(wallet.settingsFields["wallet"], .bool(true))
        XCTAssertTrue(server.requests("getTonWalletTransactions").isEmpty, "only once the page is open")
        wallet.loadDeals(); wallet.loadNfts(); wallet.loadStake()
        await wait("asked") { server.requests.count >= 4 }
        let history = try XCTUnwrap(server.requests("getTonWalletTransactions").first)
        XCTAssertEqual(history.string("offset"), "")
        XCTAssertEqual(history.int("limit"), 50)
        XCTAssertNil(history.object("direction"))
        let nfts = try XCTUnwrap(server.requests("getTonWalletNfts").first)
        XCTAssertEqual(nfts.string("offset"), "")
        XCTAssertEqual(nfts.int("limit"), 20)
        XCTAssertEqual(server.requests("getTonWalletStakingInfo").count, 1)
    }

    func testPaging() async {
        server.on("getTonWalletTransactions") { [self] request in
            let first = request.string("offset") == ""
            return TDObject("tonWalletTransactions", ["gram_amount": "5", "transactions": first ? [transfer("a", "5000000000"), transfer("b", "-7")] : [transfer("b", "-7"), transfer("c", "1"), transfer("d", "9000000000", spam: true)], "next_offset": first ? "2" : ""])
        }
        allow()
        wallet.apply(state(.full))
        wallet.loadDeals(); wallet.loadDeals() // one at a time
        await wait("first page") { wallet.deals.count == 2 }
        XCTAssertEqual(server.requests("getTonWalletTransactions").count, 1)
        wallet.loadDeals()
        await wait("second page") { wallet.next == "" }
        XCTAssertEqual(server.requests("getTonWalletTransactions").map { $0.string("offset") }, ["", "2"])
        XCTAssertEqual(wallet.deals.map(\.id), ["a", "b", "c", "d"], "the repeated line once")
        XCTAssertEqual(wallet.shownDeals.map(\.id), ["a", "b"], "dust and spam are hidden")
        wallet.loadDeals()
        XCTAssertEqual(server.requests("getTonWalletTransactions").count, 2, "the end was reached")
    }

    /// A failed page is not asked again by itself, only when asked for.
    func testFailedPage() async {
        server.fail("getTonWalletTransactions", "TEST", code: 500)
        allow()
        wallet.apply(state(.full))
        wallet.loadDeals()
        await wait("failed") { wallet.hasFailed }
        XCTAssertNil(wallet.next)
        XCTAssertEqual(field(wallet.homeState(), "canLoadMore"), .bool(true))
    }

    func testEmptyWallet() async {
        allow()
        wallet.apply(state(.empty))
        XCTAssertEqual(wallet.phase, .empty)
        wallet.loadDeals(); wallet.loadNfts(); wallet.loadStake(); wallet.show("assets")
        XCTAssertTrue(server.requests.isEmpty)
        let page = wallet.homeState()
        XCTAssertEqual(field(page, "phase"), .string("empty"))
        XCTAssertEqual(field(page, "hasAddress"), .bool(false))
        XCTAssertFalse(field(page, "notice")?.text.isEmpty ?? true)
        XCTAssertNil(wallet.openReceive())
        wallet.apply(state(.creating))
        XCTAssertEqual(wallet.phase, .creating)
    }

    /// Another wallet in the account: nothing of the old one stays.
    func testAnotherWallet() async {
        server.on("getTonWalletTransactions") { [self] _ in TDObject("tonWalletTransactions", ["gram_amount": "5", "transactions": [transfer("a", "5000000000")], "next_offset": ""]) }
        allow()
        wallet.apply(state(.full))
        wallet.loadDeals()
        await wait("a page") { !wallet.deals.isEmpty }
        var other = DemoServer.walletState(.full)
        other["address"] = DemoServer.tonAddress("5d")
        wallet.apply(TDObject("updateTonWalletState", ["state": other]))
        XCTAssertTrue(wallet.deals.isEmpty)
        XCTAssertNil(wallet.next)
    }

    // MARK: - Transactions

    /// Every kind has a row and a page, and the signs are right.
    func testEveryKindOfTransaction() throws {
        let deals = DemoServer.walletDeals(now: 1_790_000_000).map { WalletDeal(TDObject($0)) }
        let known = Set(try XCTUnwrap(TDSchema.shared).names(startingWith: "tonWalletTransactionType"))
        let shown = Set(deals.compactMap { $0.raw.object("type")?.type })
        XCTAssertTrue(shown.isSubset(of: known))
        XCTAssertFalse(deals.contains(where: \.isUnknown))
        for name in known.subtracting(["TonWalletTransactionType"]) {
            let deal = WalletDeal(TDObject(["@type": "tonWalletTransaction", "id": "x", "type": ["@type": name] as [String: Any]]))
            XCTAssertFalse(deal.isUnknown, name)
        }
        for deal in deals {
            XCTAssertNotNil(field(wallet.row(deal), "title"))
            XCTAssertNotNil(field(wallet.dealRecord(deal), "detailsRows"))
        }
        func amount(_ id: String) -> String {
            let row = wallet.row(deals.first { $0.id == id }!)
            return (field(row, "integral")?.text ?? "") + (field(row, "fraction")?.text ?? "")
        }
        let point = WalletMoney.separator
        XCTAssertEqual(amount("demo0"), "+12\(point)5")
        XCTAssertEqual(amount("demo1"), "–3\(point)27")
        XCTAssertEqual(amount("demo8"), "+42")
        XCTAssertEqual(amount("demo5"), "–24")
    }

    func testOffers() {
        func deal(_ type: String, _ fields: [String: Any]) -> WalletDeal {
            WalletDeal(TDObject(["@type": "tonWalletTransaction", "id": "x", "type": fields.merging(["@type": "tonWalletTransactionTypeTelegramGiftOffer" + type]) { $1 }]))
        }
        let sent = deal("Creation", ["price": "20", "amount": "21", "service_fee_amount": "1", "expiration_date": 0])
        XCTAssertEqual(sent.amount, -21)
        XCTAssertNil(sent.offer?.expires)
        XCTAssertEqual(deal("Acceptance", ["price": "20", "is_buyer": true]).amount, 0)
        XCTAssertEqual(deal("Acceptance", ["price": "20", "is_buyer": false]).amount, 20)
        let cancelled = deal("Cancellation", ["price": "0", "refund_amount": "19", "fine_amount": "-1"])
        XCTAssertEqual(cancelled.amount, 19)
        XCTAssertNil(cancelled.offer?.price)
        XCTAssertNil(cancelled.offer?.fine, "-1: unknown")
    }

    func testFiatOfTheRate() async {
        server.on("getCurrencyExchangeRates") { _ in TDObject("currencyExchangeRates", ["rates": [["@type": "currencyExchangeRate", "currency": "RUB", "rate": 80.0] as [String: Any]]]) }
        account.store.apply(TDObject("updateOption", ["name": "million_gram_to_usd_rate", "value": ["@type": "optionValueInteger", "value": "3000000"]]))
        allow()
        XCTAssertEqual(wallet.rate, 3)
        LocalSettings.shared.set(WalletLibrary.currencyKey, "RUB")
        XCTAssertNil(wallet.fiat(1_000_000_000), "no rate, no made-up sum")
        wallet.loadRates()
        await wait("rates") { wallet.rate != nil }
        XCTAssertEqual(wallet.rate, 240)
        LocalSettings.shared.set(WalletLibrary.currencyKey, "XXX")
        XCTAssertEqual(wallet.currency, "USD")
    }

    // MARK: - tonapi.io

    func testTokensAndMoves() async throws {
        let web = try MarketStandIn.demo()
        let service = MarketService(settings: LocalSettings.shared, addresses: MarketService.local(port: web.port)) { .direct }
        let tokens = WalletTokens(service: service), address = DemoServer.walletAddress
        let assets = try await tokens.assets(address)
        XCTAssertEqual(assets.map(\.symbol), ["USDL", "YARN", "WEFT"], "dearest first, no scam")
        XCTAssertEqual(assets[1].usd, Decimal(string: "18.75"))
        let moves = try await tokens.moves(address)
        XCTAssertEqual(moves.map(\.incoming), [true, false, true])
        XCTAssertEqual(moves[2].peerName, "Squares", "a mint: its collection")
        XCTAssertEqual(web.seen.map(\.path), ["/tonapi/accounts/\(address)/jettons", "/tonapi/accounts/\(address)/nfts/history"])
        XCTAssertEqual(web.seen.map(\.query), [["currencies": "usd"], ["limit": "100"]])
    }

    /// The tabs in a run that may ask nobody: no request, and the page says so instead of loading forever.
    func testTabsAskNobodyInTests() async {
        let asked = Counter()
        let service = MarketService(settings: LocalSettings.shared, addresses: MarketService.addresses) { .direct }
        service.transport = { _ in asked.add(); return .init(status: 200) }
        stars.market = MarketDesk(account: account, service: service)
        allow()
        wallet.apply(state(.full))
        wallet.show("assets"); wallet.show("nftHistory")
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(asked.count, 0)
        XCTAssertEqual(field(wallet.homeState(), "alkuAssetsLoaded"), .bool(true))
        XCTAssertTrue(field(wallet.homeState(), "alkuAssetsEmpty")?.text.contains("tonapi.io") == true)
    }

    // MARK: - Settings

    func testHideWallet() {
        let bots = SideMenuBots(account: account, emoji: emoji)
        account.store.apply(TDObject("updateUser", ["user": ["@type": "user", "id": 77, "first_name": "W", "type": ["@type": "userTypeBot"], "usernames": ["@type": "usernames", "active_usernames": ["Wallet"], "editable_username": "Wallet"] as [String: Any]] as [String: Any]]))
        func bot(_ id: Int64, _ name: String, side: Bool = true) -> [String: Any] { ["@type": "attachmentMenuBot", "bot_user_id": id, "is_added": id == 77, "show_in_side_menu": side, "show_disclaimer_in_side_menu": false, "name": name] }
        bots.apply(TDObject("updateAttachmentMenuBots", ["bots": [bot(77, "Pay"), bot(78, "Other"), bot(79, "Attach only", side: false)]]))
        XCTAssertTrue(AlkuGramSwitch.hideWallet.isOn, "on by default, as on the Mac")
        XCTAssertEqual(bots.shown.map { $0.int("bot_user_id") }, [78])
        XCTAssertNil(bots.bot("bot:77"))
        XCTAssertEqual(bots.bot("bot:78")?.isAdded, false)
        LocalSettings.shared.set(AlkuGramSwitch.hideWallet.key, false)
        XCTAssertEqual(bots.shown.map { $0.int("bot_user_id") }, [77, 78])
        XCTAssertEqual(bots.bot("bot:77")?.isAdded, true)
    }

    func testCardDesigns() {
        XCTAssertEqual(WalletCardDesign.current.id, "")
        for design in WalletCardDesign.all {
            LocalSettings.shared.set(WalletCardDesign.key, design.id)
            XCTAssertEqual(WalletCardDesign.current.id, design.id)
            XCTAssertEqual(wallet.art.card(WalletCard(balance: "1", unit: "GRAM", fiat: "$3", name: "A", address: DemoServer.walletAddress), design, width: 370, height: 220, 1)?.width, 370, design.id)
        }
        LocalSettings.shared.set(WalletCardDesign.key, "gone")
        XCTAssertEqual(WalletCardDesign.current.id, "")
    }

    // MARK: - What must not be here

    /// The only requests with "Wallet" in their name are the reading ones, in the program and in the documents.
    func testNothingHereSignsSendsOrChanges() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let names = Set(try XCTUnwrap(TDSchema.shared).names(startingWith: ""))
        let reading: Set<String> = ["loadTonWalletState", "getTonWalletTransactions", "getTonWalletNfts", "getTonWalletStakingInfo"]
        let forbidden = names.filter { name in (name.contains("TonWallet") || name.contains("TonConnect")) && name.first?.isLowercase == true && !reading.contains(name) && !name.hasPrefix("tonWallet") && !name.hasPrefix("message") && !name.hasPrefix("updateTonWalletState") && !name.hasPrefix("userTonWallet") }
        XCTAssertTrue(forbidden.isSuperset(of: ["createUserTonWallet", "deleteTonWallet", "replaceTonWallet", "getTonWalletSecretPhrase"]))
        var files = 0
        for case let url as URL in try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)) where ["swift", "loom"].contains(url.pathExtension) {
            let text = try String(contentsOf: url, encoding: .utf8)
            files += 1
            for name in forbidden where text.contains("\"" + name + "\"") { XCTFail("\(url.lastPathComponent) names \(name)") }
        }
        XCTAssertGreaterThan(files, 100)
        for page in ["home", "receive", "transaction", "collectible", "staking", "info"] {
            let text = try String(contentsOf: sources.appendingPathComponent("AlkuLoom/Mac/Loom/wallet.\(page).loom"), encoding: .utf8)
            for call in ["walletHome.send", "walletHome.buy", "walletHome.create", "walletHome.settings", "walletStaking.submit", "walletStaking.deposit(", "walletStaking.withdraw(", "secretPhrase", "walletTransaction.confirm", "walletCollectible.transfer"] {
                XCTAssertFalse(text.contains(call), "wallet.\(page) calls \(call)")
            }
        }
    }
}

@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// Stars, gifts and Premium: the history's paging, what a transaction says, the Gifts tab, and that nothing here can pay or change.
@MainActor
final class StarsTests: XCTestCase {
    private var server: FakeTDServer!
    private var account: Account!
    private var stars: StarsLibrary!

    override func setUp() async throws {
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("stars-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day")), emoji = CustomEmoji(account: account, palette: palette)
        let modals = ModalHost(strings: .shared) { _, _ in throw CocoaError(.featureUnsupported) }
        stars = StarsLibrary(account: account, strings: .shared, modals: modals, avatars: Avatars(account: account, palette: palette, scale: 1), emoji: emoji,
                             art: GiftArt(emoji: emoji, icons: IconStore(palette: palette, scale: 1), scale: 1), palette: { palette })
    }

    override func tearDown() async throws {
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl")
        for sent in server.requests { XCTAssertEqual(schema.problems(sent), [], sent.type) }
    }

    private func wait(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), what)
    }

    /// Marks in a text: the signs, and any other animation standing on its first picture.
    func testMarksInATextStandStill() throws {
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let art = GiftArt(emoji: CustomEmoji(account: account, palette: palette), icons: IconStore(palette: palette, scale: 1), scale: 1)
        let ink = LoomCGColor(red: 0, green: 0, blue: 0, alpha: 1)
        for name in ["lottie:star_currency_new:still", "lottie:duck_empty:still", "lottie:duck_empty"] { XCTAssertEqual(art.mark(name, side: 32, tint: ink)?.width, 32, name) }
        for name in ["lottie:no_such_animation:still", "lottie:", "duck_empty", "5368324170671202286"] { XCTAssertNil(art.mark(name, side: 32, tint: ink), name) }
    }

    private func deal(_ id: String, _ count: Int, _ type: [String: Any], refund: Bool = false) -> [String: Any] {
        ["@type": "starTransaction", "id": id, "star_amount": ["@type": "starAmount", "star_count": count, "nanostar_count": 0] as [String: Any], "is_refund": refund, "date": 1_760_000_000, "type": type]
    }

    func testHistoryPages() async {
        let fragment: [String: Any] = ["@type": "starTransactionTypeFragmentDeposit"]
        server.on("getStarTransactions") { [self] request in
            let first = request.string("offset") == ""
            // The second page repeats the first one's last line, as happens when a transaction came in between.
            return TDObject("starTransactions", ["star_amount": ["@type": "starAmount", "star_count": 12, "nanostar_count": 500_000_000] as [String: Any],
                                                 "transactions": first ? [deal("a", 5, fragment), deal("b", -3, fragment)] : [deal("b", -3, fragment), deal("b", 3, fragment, refund: true)], "next_offset": first ? "2" : ""])
        }
        stars.loadDeals(stars.stars)
        stars.loadDeals(stars.stars) // one at a time
        await wait("first page") { stars.stars.deals.count == 2 }
        XCTAssertEqual(server.requests("getStarTransactions").count, 1)
        XCTAssertEqual(stars.stars.nanos, 12_500_000_000)
        stars.loadDeals(stars.stars)
        await wait("second page") { stars.stars.next == "" }
        XCTAssertEqual(stars.stars.deals.map(\.key), ["a_0", "b_0", "b_1"])
        stars.loadDeals(stars.stars)
        XCTAssertEqual(server.requests("getStarTransactions").count, 2, "the end was reached")
    }

    /// AlkuGram's "Hide Expired Subscriptions", on by default: a cancelled one that still runs stays.
    func testExpiredSubscriptionsAreHidden() async {
        let before = LocalSettings.shared, now = Int(Date().timeIntervalSince1970)
        defer { LocalSettings.shared = before }
        LocalSettings.shared = LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent("plans-\(UUID().uuidString).json"))
        func plan(_ id: String, _ end: Int, cancelled: Bool = false) -> [String: Any] {
            ["@type": "starSubscription", "id": id, "chat_id": 3002, "expiration_date": now + end, "is_canceled": cancelled, "is_expiring": false,
             "pricing": ["@type": "starSubscriptionPricing", "period": 2_592_000, "star_count": 5] as [String: Any], "type": ["@type": "starSubscriptionTypeChannel"] as [String: Any]]
        }
        server.on("getStarSubscriptions", TDObject("starSubscriptions", ["next_offset": "", "subscriptions": [plan("a", 9000), plan("b", 9000, cancelled: true), plan("c", -9000)]]))
        stars.loadPlans()
        await wait("the subscriptions") { stars.plans.count == 3 }
        func shown() -> [String] {
            guard case let .record(page) = stars.pageRecord(stars.stars), case let .list(rows)? = page["subscriptions"] else { return [] }
            return rows.compactMap { row in if case let .record(fields) = row { return fields["key"]?.asString }; return nil }
        }
        XCTAssertEqual(shown(), ["3002_a", "3002_b"])
        LocalSettings.shared.set(AlkuGramSwitch.hideExpiredSubscriptions.key, false)
        XCTAssertEqual(shown(), ["3002_a", "3002_b", "3002_c"])
    }

    func testDealsSayWhoAndWhat() {
        let fragment = StarDeal(stars: TDObject(deal("f", 50, ["@type": "starTransactionTypeFragmentDeposit"])))
        XCTAssertEqual(fragment.source, "fragment")
        XCTAssertEqual(fragment.units, 50)
        let gift = StarDeal(stars: TDObject(deal("g", -15, ["@type": "starTransactionTypeGiftPurchase", "owner_id": ["@type": "messageSenderUser", "user_id": 2001] as [String: Any], "gift": DemoServer.gift(0)])))
        XCTAssertEqual(gift.peer, 2001)
        XCTAssertNotNil(gift.gift)
        XCTAssertLessThan(gift.nanos, 0)
        XCTAssertEqual(StarDeal(stars: TDObject(deal("u", 1, ["@type": "starTransactionTypeUnsupported"]))).source, "unknown")
    }

    func testGiftsTabFiltersAndCollections() async throws {
        server.on("getGiftCollections", TDObject("giftCollections", ["collections": [["@type": "giftCollection", "id": 4, "name": "Mine", "gift_count": 1]]]))
        server.on("getReceivedGifts") { TDObject("receivedGifts", ["total_count": 1, "are_notifications_enabled": false, "gifts": [["@type": "receivedGift", "gift": ["@type": "sentGiftRegular", "gift": DemoServer.gift(0)] as [String: Any], "date": Int($0.int("collection_id") ?? 0)]], "next_offset": ""]) }
        var owner: Int64 = 2001
        let gifts = ProfileGifts(stars: stars, owner: { owner }, width: { 400 })
        gifts.show()
        await wait("gifts") { gifts.page.gifts.count == 1 && gifts.collections.count == 1 }
        var request = try XCTUnwrap(server.requests("getReceivedGifts").last)
        XCTAssertTrue(request.bool("exclude_unsaved"), "someone else's hidden gifts are not asked for")
        XCTAssertFalse(request.bool("exclude_saved"))
        gifts.show()
        XCTAssertEqual(server.requests("getReceivedGifts").count, 1, "kept while the profile stays")
        gifts.pick("order")
        await wait("sorted") { gifts.page.gifts.count == 1 }
        XCTAssertTrue(try XCTUnwrap(server.requests("getReceivedGifts").last).bool("sort_by_price"))
        gifts.select(4)
        await wait("collection") { gifts.page.gifts.first?.int("date") == 4 }
        owner = 1000
        gifts.show()
        await wait("own gifts") { gifts.page.gifts.count == 1 }
        request = try XCTUnwrap(server.requests("getReceivedGifts").last)
        XCTAssertEqual(request.int("collection_id"), 0)
        XCTAssertFalse(request.bool("exclude_unsaved"), "your own hidden gifts are shown")
    }

    func testGiftMessagesOpenAWindowOnlyForGifts() throws {
        func message(_ content: [String: Any]) throws -> HistoryMessage {
            try XCTUnwrap(HistoryMessage(TDObject(["@type": "message", "id": 5, "chat_id": 2001, "date": 1_760_000_000, "is_outgoing": false,
                                                   "sender_id": ["@type": "messageSenderUser", "user_id": 2001] as [String: Any], "content": content])))
        }
        XCTAssertFalse(stars.openGift(message: try message(["@type": "messageText", "text": ["@type": "formattedText", "text": "hi", "entities": [] as [Any]] as [String: Any]])))
        XCTAssertTrue(stars.openGift(message: try message(["@type": "messageGift", "gift": DemoServer.gift(0), "sell_star_count": 13])))
    }

    /// Stars, gifts and Premium are to look at: their sources name no request but questions.
    func testNothingHerePaysOrChanges() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl")
        let names = Set(schema.names(startingWith: ""))
        let changes = "add apply assign buy can cancel convert craft create delete drop edit gift increase launch open pay place process refund remove reorder reuse sell send set toggle transfer upgrade view".split(separator: " ")
        var questions: Set<String> = []
        for file in ["AlkuLoom/StarsLibrary.swift", "AlkuLoom/GiftsLibrary.swift", "AlkuLoom/ProfileGifts.swift", "AlkuLoom/PremiumLibrary.swift", "AlkuLoom/GiftArt.swift", "AlkuLoom/StarDeal.swift", "alkugram/Stars+Host.swift"] {
            let text = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
            for name in Set((text.components(separatedBy: "TDObject(\"") + text.components(separatedBy: "\"@type\": \"")).compactMap { $0.split(separator: "\"").first.map(String.init) }) where names.contains(name) {
                // (The Mac's own names of refused buttons, like "sendGift", stand elsewhere.)
                let changing = changes.contains { name.hasPrefix($0) && name.dropFirst($0.count).first?.isUppercase == true }
                XCTAssertFalse(changing, "\(file) names \(name)")
                if name.hasPrefix("get") { questions.insert(name) }
            }
        }
        XCTAssertTrue(questions.isSuperset(of: ["getStarTransactions", "getReceivedGifts", "getAvailableGifts", "getPremiumFeatures"]))
    }
}

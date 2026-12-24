@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
@testable import TDClient
import XCTest

/// Gifts: sending, upgrading, transferring, selling and buying. What costs something goes over the card, once and with the
/// price on it; what is free goes once.
final class GiftActionTests: PaymentTestCase {
    var actions: StarActions!
    var price = 50, upgradePrice = 25
    var reloads = 0

    override func setUp() async throws {
        try await super.setUp()
        actions = StarActions(desk: desk)
        actions.invoices = Invoices(desk: desk)
        actions.onGifts = { [unowned self] in reloads += 1 }
        stars.actions = actions
        server.on("getAvailableGifts") { [unowned self] _ in TDObject("availableGifts", ["gifts": [item.fields]]) }
    }

    private var item: TDObject { TDObject("availableGift", ["gift": gift, "resale_count": 0, "min_resale_star_count": 0, "title": ""]) }
    private var gift: [String: Any] { ["@type": "gift", "id": "77", "star_count": price, "upgrade_star_count": upgradePrice, "default_sell_star_count": 40, "publisher_chat_id": 0] }

    private func held(_ fields: [String: Any] = [:], unique: Bool = false, gift other: [String: Any] = [:]) -> HeldGift {
        let gift: [String: Any] = unique ? ["@type": "upgradedGift", "id": "900", "name": "Loom-7", "title": "Loom", "number": 7, "regular_gift_id": "77", "owner_id": Account.sender(1000)].merging(other) { $1 } : gift
        return HeldGift(raw: TDObject("receivedGift", ["received_gift_id": "g1"].merging(fields) { $1 }), gift: TDObject(gift), owner: 1000)
    }
    private func sent(_ type: String) -> [TDObject] { server.requests(type) }

    // MARK: Sending

    func testAGiftIsSentOnceWithItsWords() async throws {
        server.on("sendGift", TDObject("ok"))
        let page = StarActions.Preview(.gift(item), 2001)
        actions.pay(page, isPrivate: true, upgrade: true, text: FormattedText("For you"))
        XCTAssertEqual(card("label"), "Send a Gift for 75 Stars")
        XCTAssertEqual(card("recipient"), stars.name(2001))
        XCTAssertEqual(sent("sendGift").count, 0)
        press(); desk.open?.press()
        await wait("sent") { reloads == 1 }
        await pause()
        XCTAssertEqual(sent("sendGift").count, 1)
        let request = try XCTUnwrap(sent("sendGift").first)
        XCTAssertEqual(request.string("gift_id"), "77")
        XCTAssertEqual(request.object("owner_id")?.int("user_id"), 2001)
        XCTAssertEqual(request.object("text")?.string("text"), "For you")
        XCTAssertTrue(request.bool("is_private") && request.bool("pay_for_upgrade"))
    }

    /// TDLib would take its own list's price: another than the card's is never paid.
    func testAnotherPriceOfAGiftIsAskedAgain() async {
        server.on("sendGift", TDObject("ok"))
        actions.pay(StarActions.Preview(.gift(item), 2001), isPrivate: false, upgrade: false, text: FormattedText(""))
        XCTAssertEqual(card("number"), "50")
        price = 60
        press()
        await wait("the new price") { card("number") == "60" }
        XCTAssertEqual(sent("sendGift").count, 0)
        XCTAssertFalse(card("note").isEmpty)
        press()
        await wait("sent") { reloads == 1 }
        XCTAssertEqual(sent("sendGift").count, 1)
    }

    func testAPersonWhoChargesGetsNoWords() async {
        server.on("sendGift", TDObject("ok"))
        let page = StarActions.Preview(.gift(item), 2001)
        page.toll = 5
        actions.pay(page, isPrivate: false, upgrade: false, text: FormattedText("Hello"))
        press()
        await wait("sent") { reloads == 1 }
        XCTAssertEqual(sent("sendGift").first?.object("text")?.string("text"), "")
    }

    func testNotEnoughStarsForAGift() async {
        price = 1500
        actions.pay(StarActions.Preview(.gift(item), 2001), isPrivate: false, upgrade: false, text: FormattedText(""))
        press()
        await wait("told") { topUps == [500] }
        XCTAssertEqual(sent("sendGift").count, 0)
    }

    func testAClosedCardSendsNothing() async {
        actions.pay(StarActions.Preview(.gift(item), 2001), isPrivate: false, upgrade: false, text: FormattedText(""))
        let card = desk.open
        stars.modals.closeAll()
        press(card)
        await pause()
        XCTAssertEqual(sent("sendGift").count, 0)
    }

    func testAnAuctionIsNotBoughtHere() {
        actions.send(gift: TDObject("availableGift", ["gift": gift.merging(["auction_info": ["@type": "giftAuction", "id": "x"]]) { $1 }]), to: 2001)
        XCTAssertTrue(stars.modals.stack.isEmpty)
    }

    /// The Mac's page: its button opens the card with what was written.
    func testThePageOpensTheCard() async throws {
        let modal = try XCTUnwrap(actions.openPreview(.gift(item), 2001))
        await wait("ready") { state(modal, "live", "giftStars")?.asInt == 50 && state(modal, "live", "starsBalance")?.asInt == 1000 }
        XCTAssertEqual(state(modal, "live", "peerId")?.asString, "2001")
        modal.view.runtime.handle("primary")
        await wait("the card") { isOpen }
        XCTAssertEqual(card("number"), "50")
        XCTAssertEqual(sent("sendGift").count, 0)
    }

    // MARK: Premium

    func testPremiumForStars() async throws {
        server.on("getPaymentForm") { _ in
            TDObject("paymentForm", ["id": "5", "type": ["@type": "paymentFormTypeStars", "star_count": 1000] as [String: Any], "seller_bot_user_id": 0, "product_info": ["@type": "productInfo", "title": "Premium"] as [String: Any]])
        }
        server.on("sendPaymentForm", TDObject("paymentResult", ["success": true, "verification_url": ""]))
        let option = TDObject("premiumGiftPaymentOption", ["currency": "USD", "amount": 1199, "star_count": 1000, "month_count": 3])
        actions.payPremium(StarActions.Preview(.premium(option), 2001), inStars: true, text: FormattedText("Enjoy"))
        await wait("the card") { isOpen }
        XCTAssertEqual(card("recipient"), stars.name(2001))
        press()
        await wait("paid") { reloads == 1 }
        for type in ["getPaymentForm", "sendPaymentForm"] {
            XCTAssertEqual(sent(type).count, 1)
            let purpose = try XCTUnwrap(sent(type).first?.object("input_invoice")?.object("purpose"))
            XCTAssertEqual(purpose.type, "telegramPaymentPurposePremiumGift")
            XCTAssertEqual(purpose.string("currency"), "XTR")
            XCTAssertEqual([purpose.int("amount"), purpose.int("user_id"), purpose.int("month_count")], [1000, 2001, 3])
            XCTAssertEqual(purpose.object("text")?.string("text"), "Enjoy")
        }
    }

    // MARK: Upgrading

    private func preview(_ count: Int) -> TDObject {
        TDObject("giftUpgradePreview", ["prices": [["@type": "giftUpgradePrice", "date": 1, "star_count": count] as [String: Any], ["@type": "giftUpgradePrice", "date": 4_000_000_000, "star_count": 1] as [String: Any]]])
    }
    private func answerAlert(_ button: String) async {
        await wait("the question") { alert != nil }
        stars.modals.stack.last { $0.document == "alkugram.modal.alert" }?.view.runtime.handle("pick", [.string(button)])
    }

    private var upgradeWindow: Modal? { stars.modals.stack.last { $0.document == "stars.gift.nft" } }
    private func answerUpgrade(_ yes: Bool = true) async {
        await wait("the window") { upgradeWindow != nil }
        if yes { upgradeWindow?.view.runtime.handle("primary", []) } else { upgradeWindow?.finish(nil) }
    }

    /// The window goes through what the gift may become, and is asked for nothing by that.
    func testWhatAGiftMayBecomeChanges() async throws {
        func part(_ type: String, _ i: Int) -> [String: Any] { ["@type": type, "name": "\(i)", "id": i, "colors": ["@type": "upgradedGiftBackdropColors", "center_color": i * 1000, "edge_color": 1, "symbol_color": 2, "text_color": 3] as [String: Any]] }
        let look = TDObject("giftUpgradePreview", ["models": [part("upgradedGiftModel", 0)], "symbols": [Any](), "backdrops": (0..<20).map { part("upgradedGiftBackdrop", $0) }])
        let show = GiftUpgradePreview(look), held = held(["can_be_upgraded": true])
        func record(_ price: Int64) throws -> (state: LoomRecord, header: LoomRecord) {
            guard case let .record(state) = stars.upgradeRecord(show, held, price: price), case let .record(header)? = state["header"] else { throw TDError(code: 0, message: "no record") }
            return (state, header)
        }
        let first = try record(250)
        XCTAssertEqual(first.state["okText"]?.asString, "Pay 250 Stars")
        XCTAssertEqual(first.state["converted"], .bool(false))
        XCTAssertEqual(try record(0).state["okText"]?.asString, "Confirm")
        XCTAssertEqual(first.header["backdropKey"]?.asString?.hasPrefix("giftArt:header:preview-0-0:340:"), true)
        var changes = 0, seen = Set<String>()
        show.start { changes += 1 }
        let start = Date()
        await wait("a turn") { changes == 1 }
        XCTAssertEqual(Date().timeIntervalSince(start), 2.5, accuracy: 0.4)
        show.stop()
        for _ in 0..<40 { show.turn(); seen.insert(try record(250).header["backdropKey"]?.asString ?? "") }
        XCTAssertGreaterThan(seen.count, 5)
        XCTAssertEqual(try record(250).header["modelRev"], .int(41))
    }

    /// Wear shows how one looks with it first; the page's button wears it.
    func testWearingACollectibleIsLookedAtFirst() async throws {
        var worn = false
        var me = try XCTUnwrap(account.store.users[1000]).raw.fields
        me["is_premium"] = true
        me["emoji_status"] = nil
        account.store.apply(TDObject("updateUser", ["user": me]))
        server.on("setEmojiStatus") { [unowned self] request in
            worn = true
            me["emoji_status"] = request.object("emoji_status")?.fields
            account.store.apply(TDObject("updateUser", ["user": me]))
            return TDObject("ok")
        }
        let gift = held(unique: true)
        stars.openCollectible(gift.gift, owner: 1000, sender: nil, text: nil, saved: true, held: gift)
        let window = try XCTUnwrap(upgradeWindow)
        func mode() -> String? { state(window, "data", "mode")?.asString }
        func header(_ name: String) -> Value? { if case let .record(header)? = state(window, "data", "header") { return header[name] } else { return nil } }
        await wait("the gift") { mode() == "quickLook" }
        window.view.runtime.handle("headerMenu", [.string("wear")])
        await wait("the page") { mode() == "previewWear" }
        XCTAssertEqual(header("wearTooltip"), .string("Loom #7"))
        XCTAssertNotEqual(header("avatarKey"), .string(""))
        XCTAssertEqual(state(window, "data", "okText")?.asString, "Start Wearing")
        XCTAssertEqual(sent("setEmojiStatus").count, 0)
        window.view.runtime.handle("primary", [])
        await wait("worn") { worn && mode() == "quickLook" }
        XCTAssertEqual(sent("setEmojiStatus").count, 1)
    }

    /// Every trait of a gift: the user's own stands first and is chosen, and the document's order is the pictures'.
    func testAGiftsTraitsAreTriedOn() async throws {
        func part(_ type: String, _ i: Int, _ more: [String: Any] = [:]) -> [String: Any] { ["@type": type, "name": "\(type.suffix(5))\(i)", "rarity": ["@type": "upgradedGiftAttributeRarityPerMille", "per_mille": i] as [String: Any]].merging(more) { $1 } }
        func backdrop(_ i: Int) -> [String: Any] { part("upgradedGiftBackdrop", i, ["id": i, "colors": ["@type": "upgradedGiftBackdropColors", "center_color": i, "edge_color": 1, "symbol_color": 2, "text_color": 3] as [String: Any]]) }
        server.on("getUpgradedGiftVariants") { _ in
            TDObject("giftUpgradeVariants", ["models": (0..<5).map { part("upgradedGiftModel", $0) }, "symbols": (0..<4).map { part("upgradedGiftSymbol", $0) }, "backdrops": (0..<6).map(backdrop)])
        }
        let own = held(unique: true, gift: ["model": part("upgradedGiftModel", 3), "symbol": part("upgradedGiftSymbol", 2), "backdrop": backdrop(4)])
        stars.openCollectible(own.gift, owner: 1000, sender: nil, text: nil, saved: true, held: own)
        let window = try XCTUnwrap(upgradeWindow)
        await wait("the gift") { state(window, "data", "mode")?.asString == "quickLook" }
        stars.openTraits(regular: 77, title: "Loom", unique: own.gift, section: .backdrops)
        let list = try XCTUnwrap(stars.modals.stack.last)
        XCTAssertEqual(list.document, "stars.gift_model_builder")
        await wait("the lists") { list.view.runtime.value(of: "initialized") == .bool(true) }
        XCTAssertEqual(sent("getUpgradedGiftVariants").map { $0.int("regular_gift_id") }, [77])
        XCTAssertEqual(["mode", "section", "selectedModel", "selectedBackdrop", "selectedSymbol"].map { list.view.runtime.value(of: $0)?.text }, ["custom", "1", "0", "0", "0"])
        list.view.runtime.handle("toggleMode", [])
        XCTAssertEqual(list.view.runtime.value(of: "mode"), .string("random"))
    }

    func testTraitsStandInTheDocumentsOrder() {
        let traits = GiftTraits(title: "", unique: nil, section: .models, onlyCrafted: false)
        func named(_ type: String, _ names: [String]) -> [Any] { names.map { ["@type": type, "name": $0, "id": Int($0) ?? 0] as [String: Any] } }
        traits.load(TDObject("giftUpgradeVariants", ["models": named("upgradedGiftModel", ["a", "b"]), "symbols": named("upgradedGiftSymbol", ["s", "t"]), "backdrops": named("upgradedGiftBackdrop", ["1", "2"])]))
        func at(_ index: Int) -> Value { .record(["assetIndex": .int(index)]) }
        var asked = 0
        traits.waiting = [{ asked += 1; return asked == 2 }]
        traits.order([.list([at(1), at(0)]), .list([at(3), at(2)]), .list([at(4), at(5)])])
        XCTAssertEqual(traits.models.map { $0.string("name") }, ["b", "a"])
        XCTAssertEqual(traits.look(0, 1)?.object("backdrop")?.string("name"), "2")
        XCTAssertEqual(traits.look(0, 1)?.object("symbol")?.string("name"), "t")
        XCTAssertNil(traits.look(2, 0))
        XCTAssertEqual(traits.waiting.count, 1)
        traits.arrived()
        XCTAssertEqual(traits.waiting.count, 0)
    }

    func testAnUpgradeCostsWhatItCostsNow() async throws {
        server.on("getGiftUpgradePreview") { [unowned self] _ in preview(sent("upgradeGift").isEmpty ? 250 : 240) }
        server.on("upgradeGift") { [unowned self] _ in
            sent("upgradeGift").count == 1 ? TDObject("error", ["code": 400, "message": "Wrong upgrade price specified"]) : TDObject("upgradeGiftResult", ["gift": held(unique: true).gift.fields, "received_gift_id": "g1", "is_saved": true])
        }
        actions.upgrade(held(["can_be_upgraded": true]))
        await answerUpgrade()
        await wait("the card") { isOpen }
        XCTAssertEqual(card("number"), "250", "the price of now, not a later one")
        press()
        await wait("asked anew") { card("number") == "240" }
        press()
        await wait("upgraded") { reloads == 1 }
        XCTAssertEqual(sent("upgradeGift").map { $0.int("star_count") }, [250, 240])
        XCTAssertEqual(sent("upgradeGift").last?.bool("keep_original_details"), true)
    }

    func testAPrepaidUpgradeIsFree() async {
        server.on("getGiftUpgradePreview") { [unowned self] _ in preview(250) }
        server.on("upgradeGift", TDObject("upgradeGiftResult", ["gift": held(unique: true).gift.fields, "received_gift_id": "g1"]))
        actions.upgrade(held(["can_be_upgraded": true, "prepaid_upgrade_star_count": 25]))
        await answerUpgrade()
        await wait("upgraded") { reloads == 1 }
        XCTAssertEqual(sent("upgradeGift").map { $0.int("star_count") }, [0])
        XCTAssertNil(desk.open)
    }

    func testAnUpgradeGivenUp() async {
        server.on("getGiftUpgradePreview") { [unowned self] _ in preview(250) }
        actions.upgrade(held(["can_be_upgraded": true]))
        await answerUpgrade(false)
        await pause()
        XCTAssertFalse(isOpen)
        XCTAssertEqual(sent("upgradeGift").count, 0)
    }

    func testAnUpgradeForSomebodyElse() async {
        server.on("buyGiftUpgrade", TDObject("ok"))
        actions.buyUpgrade(HeldGift(raw: TDObject("messageGift", ["prepaid_upgrade_hash": "h"]), gift: TDObject(gift), owner: 2001))
        press()
        await wait("paid") { reloads == 1 }
        XCTAssertEqual(sent("buyGiftUpgrade").map { [$0.string("prepaid_upgrade_hash") ?? "", "\($0.int("star_count") ?? 0)", "\($0.object("owner_id")?.int("user_id") ?? 0)"] }, [["h", "25", "2001"]])
    }

    // MARK: Transferring

    func testATransferForAFee() async {
        server.on("transferGift", TDObject("ok"))
        actions.transfer(held(["transfer_star_count": 25], unique: true), to: 2001)
        await wait("the card") { isOpen }
        XCTAssertEqual(card("text"), "Do you want to transfer ownership of Loom #7 to \(stars.name(2001)) for 25 Stars?")
        press()
        await wait("done") { reloads == 1 }
        XCTAssertEqual(sent("transferGift").map { [$0.string("received_gift_id") ?? "", "\($0.object("new_owner_id")?.int("user_id") ?? 0)", "\($0.int("star_count") ?? 0)"] }, [["g1", "2001", "25"]])
    }

    func testAFreeTransferIsAsked() async {
        server.on("transferGift", TDObject("ok"))
        actions.transfer(held(unique: true), to: 2001)
        await wait("the question") { alert != nil }
        XCTAssertEqual(sent("transferGift").count, 0)
        await answerAlert("ok")
        await wait("done") { reloads == 1 }
        XCTAssertEqual(sent("transferGift").map { $0.int("star_count") }, [0])
    }

    func testTooEarlyToTransferOrSell() async {
        actions.transfer(held(["next_transfer_date": 4_000_000_000], unique: true), to: 2001)
        actions.sell(held(["next_resale_date": 4_000_000_000], unique: true))
        await pause()
        XCTAssertFalse(isOpen || stars.modals.stack.contains { $0.document == "stars.gift.sell" })
        XCTAssertEqual(stars.modals.stack.count, 2)
    }

    /// The unknown stays unknown: nothing is sent a second time by itself.
    func testNoAnswerToATransfer() async {
        server.hold("transferGift")
        desk.patience = 0.05
        actions.transfer(held(["transfer_star_count": 25], unique: true), to: 2001)
        await wait("the card") { isOpen }
        press()
        await wait("told") { alert != nil }
        await pause()
        XCTAssertEqual(sent("transferGift").count, 1)
        XCTAssertEqual(reloads, 0)
    }

    func testTheDescriptionIsRemovedForAFee() async {
        server.on("dropGiftOriginalDetails", TDObject("ok"))
        actions.dropDetails(held(["drop_original_details_star_count": 50], unique: true))
        XCTAssertEqual(card("label"), "Remove for 50 Stars")
        press()
        await wait("done") { reloads == 1 }
        XCTAssertEqual(sent("dropGiftOriginalDetails").map { $0.json() }, [#"{"@type":"dropGiftOriginalDetails","received_gift_id":"g1","star_count":50}"#])
    }

    // MARK: On sale

    private func onSale(_ count: Int) -> TDObject {
        held(unique: true, gift: ["owner_id": Account.sender(2002), "resale_parameters": ["@type": "giftResaleParameters", "star_count": count, "gram_cent_count": 0, "gram_only": false] as [String: Any]]).gift
    }

    func testBuyingWhenThePriceWentUp() async throws {
        server.on("sendResoldGift") { request in
            request.object("price")?.int("star_count") == 320 ? TDObject("giftResaleResultPriceIncreased", ["price": ["@type": "giftResalePriceStar", "star_count": 350] as [String: Any]]) : TDObject("giftResaleResultOk", ["received_gift_id": "n"])
        }
        actions.buy(onSale(320))
        XCTAssertEqual(card("label"), "Buy for 320 Stars")
        press()
        await wait("the new price") { card("number") == "350" }
        XCTAssertTrue(card("text").contains("350"), card("text"))
        XCTAssertEqual(reloads, 0)
        await pause()
        XCTAssertEqual(sent("sendResoldGift").count, 1, "the new price waits for its own click")
        press()
        await wait("bought") { reloads == 1 }
        XCTAssertEqual(sent("sendResoldGift").map { $0.object("price")?.int("star_count") }, [320, 350])
        XCTAssertEqual(sent("sendResoldGift").last?.object("owner_id")?.int("user_id"), account.store.myId)
    }

    func testAPriceIsSetAndTakenAway() async throws {
        server.on("setGiftResalePrice", TDObject("ok"))
        actions.setPrice(held(unique: true), .stars(500), words: "")
        await wait("set") { reloads == 1 }
        actions.unlist(held(unique: true))
        await wait("taken away") { reloads == 2 }
        XCTAssertEqual(sent("setGiftResalePrice").map { $0.object("price")?.int("star_count") }, [500, nil])
    }

    func testTheSellPageCounts() {
        XCTAssertEqual(StarActions.gramInput("1,234.567x"), "1.23")
        XCTAssertEqual(StarActions.cents("1.5"), 150)
        XCTAssertNil(StarActions.cents(""))
        guard case .record(let few) = actions.quote("5", "stars"), case .record(let fine) = actions.quote("1000", "stars") else { return XCTFail("no quote") }
        XCTAssertNil(few["amount"]?.asInt)
        XCTAssertEqual(fine["amount"]?.asInt, 1000)
        XCTAssertEqual(fine["proceeds"]?.asString, "800 Stars")
    }

    // MARK: Free

    func testWhatIsFreeGoesOnce() async {
        for type in ["sellGift", "deleteGift", "toggleGiftIsSaved"] { server.on(type, TDObject("ok")) }
        var converted = 0
        actions.convert(held()) { _ in converted += 1 }
        actions.convert(held()) { _ in converted += 1 }
        await wait("sold") { converted == 1 }
        actions.toggleSaved(held(["is_saved": true]))
        await wait("hidden") { reloads == 2 }
        actions.delete(held())
        await answerAlert("ok")
        await wait("deleted") { reloads == 3 }
        XCTAssertEqual(sent("sellGift").count, 1)
        XCTAssertEqual(sent("toggleGiftIsSaved").map { $0.bool("is_saved") }, [false])
        XCTAssertEqual(sent("deleteGift").map { $0.string("received_gift_id") }, ["g1"])
    }

    func testAtMostSixArePinned() async {
        server.on("setPinnedGifts", TDObject("ok"))
        let six = (0..<6).map { TDObject("receivedGift", ["received_gift_id": "p\($0)", "is_pinned": true]) }
        actions.togglePinned(held(), among: six)
        await wait("pinned") { reloads == 1 }
        XCTAssertEqual(sent("setPinnedGifts").first?["received_gift_ids"] as? [String], ["g1", "p0", "p1", "p2", "p3", "p4"])
    }

    func testTheMarketAsksForItsGift() async throws {
        server.on("searchGiftsForResale") { _ in TDObject("giftsForResale", ["total_count": 1, "gifts": [["@type": "giftForResale", "gift": self.onSale(320).fields] as [String: Any]], "next_offset": ""]) }
        actions.openMarket(regular: 77, title: "Loom", for: 2001)
        let modal = try XCTUnwrap(stars.modals.stack.last)
        await wait("loaded") { state(modal, "data", "gifts")?.asList?.count == 1 }
        XCTAssertEqual(sent("searchGiftsForResale").first?["gift_ids"] as? [String], ["77"])
        modal.view.runtime.handle("gift", [.string("u900")])
        await wait("its window") { stars.modals.stack.last?.document == "stars.gift.nft" }
        stars.modals.stack.last?.view.runtime.handle("primary")
        await wait("the card") { isOpen }
        XCTAssertEqual(card("recipient"), stars.name(2001), "bought for whom the market was opened")
    }
}

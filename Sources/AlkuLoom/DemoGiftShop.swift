import AlkuCore
import Foundation
import TDClient

/// Demo mode's gifts: sending, upgrading, transferring and selling the invented ones.
extension DemoPayments {
    /// What happened to the gifts of the demo's profile, by received_gift_id.
    final class Gifts {
        var gone: Set<String> = [], changed: [String: [String: Any]] = [:]
        var sent = 0
    }

    func installGifts() {
        let server = demo.server, gifts = gifts
        func ok(_ price: Int64, _ request: TDObject, _ then: () -> TDObject = { TDObject("ok") }) -> TDObject {
            refusal(price, key: request.type + (request.string("received_gift_id") ?? request.string("gift_name") ?? request.string("gift_id") ?? ""), type: request.type) ?? then()
        }
        func id(_ request: TDObject) -> String { request.string("received_gift_id") ?? "" }

        let list = server.answer("getReceivedGifts")
        server.on("getReceivedGifts") { request in
            guard var result = list?(request) else { return TDObject("error", ["code": 404, "message": "Not Found"]) }
            result["gifts"] = result.objects("gifts").filter { !gifts.gone.contains(id($0)) }.map { gift in
                // Everything a gift can cost here.
                gift.fields.merging(["can_be_deleted": true, "transfer_star_count": 25, "drop_original_details_star_count": 50]) { old, _ in old }.merging(gifts.changed[id(gift)] ?? [:]) { $1 }
            }
            return result
        }
        server.on("getGiftUpgradePreview") { [weak self] _ in
            let extra = self?.answer == .changed && gifts.sent > 0 ? 10 : 0
            gifts.sent += 1
            func look(_ part: String) -> [Any] { (0..<4).compactMap { DemoServer.collectible($0)[part] } }
            return TDObject("giftUpgradePreview", ["models": look("model"), "symbols": look("symbol"), "backdrops": look("backdrop"), "next_prices": [Any](),
                                                   "prices": [["@type": "giftUpgradePrice", "date": 1_700_000_000, "star_count": 250 + extra] as [String: Any]]])
        }
        server.on("getUpgradedGiftVariants") { _ in
            // 24 of each, of the four looks; every fifth model comes of a craft.
            func looks(_ part: String) -> [Any] {
                (0..<24).compactMap { i in
                    guard var trait = DemoServer.collectible(i)[part] as? [String: Any] else { return nil }
                    if i > 3 { trait["name"] = "\(trait["name"] ?? "") \(i / 4 + 1)" }
                    if part == "backdrop" { trait["id"] = i }
                    if part == "model" { trait["is_crafted"] = i % 5 == 4 }
                    return trait
                }
            }
            return TDObject("giftUpgradeVariants", ["models": looks("model"), "symbols": looks("symbol"), "backdrops": looks("backdrop")])
        }
        server.on("canSendGift") { _ in TDObject("canSendGiftResultOk") }
        server.on("sendGift") { [weak self] request in
            let gift = (0..<8).map { DemoServer.gift($0) }.first { $0["id"] as? String == request.string("gift_id") }
            let price = (gift?["star_count"] as? Int64 ?? 0) + (request.bool("pay_for_upgrade") ? 25 : 0)
            return ok(price, request) { self?.bought(price, ["@type": "starTransactionTypeGiftPurchase", "owner_id": request.object("owner_id")?.fields ?? [:], "gift": gift ?? [:]]); return TDObject("ok") }
        }
        server.on("upgradeGift") { request in
            ok(request.int("star_count") ?? 0, request) {
                gifts.changed[id(request)] = ["can_be_upgraded": false, "can_be_transferred": true, "sell_star_count": 0, "gift": ["@type": "sentGiftUpgraded", "gift": DemoServer.collectible(3)] as [String: Any]]
                return TDObject("upgradeGiftResult", ["gift": DemoServer.collectible(3), "received_gift_id": id(request), "is_saved": true, "can_be_transferred": true, "transfer_star_count": 25, "drop_original_details_star_count": 50,
                                                      "next_transfer_date": 0, "next_resale_date": 0, "mint_date": 0])
            }
        }
        server.on("transferGift") { request in ok(request.int("star_count") ?? 0, request) { gifts.gone.insert(id(request)); return TDObject("ok") } }
        server.on("dropGiftOriginalDetails") { request in ok(request.int("star_count") ?? 0, request) }
        server.on("buyGiftUpgrade") { request in ok(request.int("star_count") ?? 0, request) }
        server.on("sendGiftPurchaseOffer") { request in ok(request.object("price")?.int("star_count") ?? 0, request) }
        server.on("sendResoldGift") { [weak self] request in
            guard let self, let price = request.object("price") else { return TDObject("ok") }
            let count = price.int("star_count") ?? 0, name = request.string("gift_name") ?? ""
            if self.answer == .changed, gifts.changed[name] == nil {
                gifts.changed[name] = [:]
                return TDObject("giftResaleResultPriceIncreased", ["price": ["@type": "giftResalePriceStar", "star_count": count + 150] as [String: Any]])
            }
            self.answer == .changed ? (self.answer = .paid) : ()
            return ok(count, request) { TDObject("giftResaleResultOk", ["received_gift_id": "bought"]) }
        }
        for type in ["sellGift", "deleteGift"] { server.on(type) { request in gifts.gone.insert(id(request)); return TDObject("ok") } }
        server.on("toggleGiftIsSaved") { request in gifts.changed[id(request), default: [:]]["is_saved"] = request.bool("is_saved"); return TDObject("ok") }
        server.on("setPinnedGifts") { request in
            let pinned = Set((request["received_gift_ids"] as? [String]) ?? [])
            for i in 0..<10 { gifts.changed["gift\(i)", default: [:]]["is_pinned"] = pinned.contains("gift\(i)") }
            return TDObject("ok")
        }
        server.on("setGiftResalePrice") { _ in TDObject("ok") }
        server.on("searchGiftsForResale") { request in
            let list = (0..<4).map { i -> [String: Any] in
                var gift = DemoServer.collectible(i, owner: 2002)
                gift["resale_parameters"] = ["@type": "giftResaleParameters", "star_count": 900 + i * 350, "gram_cent_count": request.bool("for_grams") ? 450 : 0, "gram_only": request.bool("for_grams")] as [String: Any]
                return ["@type": "giftForResale", "gift": gift, "received_gift_id": ""]
            }
            return TDObject("giftsForResale", ["total_count": 4, "gifts": list, "models": [Any](), "backdrops": [Any](), "symbols": [Any](), "next_offset": ""])
        }
    }
}

extension StarActions {
    /// `--pay gift` and the like: the page of one of the demo's gifts.
    public func demo(_ what: String, _ gifts: [TDObject], to friend: Int64, me: Int64) {
        func held(_ index: Int) -> HeldGift? { gifts.indices.contains(index) ? gifts[index].object("gift")?.object("gift").map { HeldGift(raw: gifts[index], gift: $0, owner: me) } : nil }
        switch what {
        case "premium-gift": send(premium: TDObject("premiumGiftPaymentOption", ["currency": "USD", "amount": 1199, "star_count": 1000, "month_count": 3, "sticker": DemoStickers.sample(2) ?? [:]]), to: friend)
        case "market": openMarket(regular: 5_170_000_000_000_000_006, title: "Silver Needle", for: friend)
        case "upgrade": held(4).map { upgrade($0) }
        case "transfer": held(0).map { transfer($0, to: friend) }
        case "sell": held(0).map { sell($0) }
        case "traits": if let gift = held(2)?.gift { stars.openTraits(regular: gift.int("regular_gift_id") ?? 0, title: gift.string("title") ?? "", unique: gift) }
        case "collectible": if gifts.count > 2 { stars.openReceived(gifts[2], owner: me) }
        default:
            let index = what.split(separator: ":").dropFirst().first.flatMap { Int($0) } ?? 1
            send(gift: TDObject("availableGift", ["gift": DemoServer.gift(index), "resale_count": 0, "min_resale_star_count": 0, "title": ""]), to: friend)
        }
    }
}

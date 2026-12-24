import AlkuCore
import Foundation
import LoomCore
import TDClient

/// Collectibles of one kind that are on sale (alkugram.gifts.market.loom): to look at; a gift's own window has the button.
final class GiftsOnSale {
    private let stars: StarsLibrary
    private let gift: Int64
    let receiver: Int64?
    private(set) var order = "price"
    /// "", "stars" or "grams".
    private(set) var currency = ""
    private(set) var gifts: [TDObject] = []
    private var total: Int64 = 0
    private var next: String?
    private var loading = false
    private var round = 0

    init(stars: StarsLibrary, gift: Int64, receiver: Int64?) { self.stars = stars; self.gift = gift; self.receiver = receiver }

    func request() -> TDObject {
        let orders = ["price": "giftForResaleOrderPrice", "date": "giftForResaleOrderPriceChangeDate", "number": "giftForResaleOrderNumber"]
        return TDObject("searchGiftsForResale", [
            "gift_ids": [String(gift)], "query": "", "order": ["@type": orders[order] ?? "giftForResaleOrderPrice"], "reverse_order": false, "for_crafting": false, "for_stars": currency == "stars", "for_grams": currency == "grams",
            "for_fragment": false, "attributes": [Any](), "offset": next ?? "", "limit": 30,
        ])
    }

    func load() {
        guard !loading, next != "" else { return }
        loading = true
        let asked = round
        stars.account.client.send(request()) { [weak self] result in
            guard let self, asked == self.round else { return }
            self.loading = false
            guard result.type == "giftsForResale" else {
                self.next = ""
                self.stars.modals.toast(result.string("message") ?? "")
                return self.stars.setNeedsUpdate()
            }
            self.gifts += result.objects("gifts")
            self.total = result.int("total_count") ?? 0
            self.next = result.string("next_offset") ?? ""
            self.stars.setNeedsUpdate()
        }
    }

    func choose(_ id: String) {
        if ["price", "date", "number"].contains(id) { guard order != id else { return }; order = id } else { currency = currency == id ? "" : id }
        round += 1
        gifts = []; next = nil; loading = false
        load()
        stars.setNeedsUpdate()
    }

    func gift(_ key: String) -> TDObject? { gifts.first { "u" + ($0.object("gift")?.string("id") ?? "") == key }?.object("gift") }

    func record() -> Value {
        let tiles = gifts.compactMap { $0.object("gift") }.map { stars.marketCard($0, key: "u" + ($0.string("id") ?? "")) }
        return .record(["ready": .bool(next != nil), "gifts": .list(tiles), "order": .string(order), "currency": .string(currency), "more": .bool(next?.isEmpty == false), "total": .string(total > 0 ? stars.strings.plural("Star.Marketplace.ResaleAvailable", Int(total)) : "")])
    }
}

extension StarActions {
    func openMarket(_ item: TDObject, for peer: Int64?) {
        openMarket(regular: item.object("gift")?.int("id") ?? 0, title: item.string("title")?.nonEmpty ?? strings("Stars.Transaction.GiftSimple"), for: peer)
    }

    func openMarket(regular id: Int64, title: String, for peer: Int64?) {
        guard id != 0 else { return stars.notHere() }
        let market = GiftsOnSale(stars: stars, gift: id, receiver: peer)
        market.load()
        stars.open("alkugram.gifts.market", title: title, width: 400, libraries: ["alkuMarket"]) { [weak self] libraries in
            guard let self else { return }
            self.stars.source(libraries, "alkuMarket.state") { _ in market.record() }
            self.stars.action(libraries, "alkuMarket.choose") { _, args, _ in market.choose(args.first?.asString ?? "") }
            self.stars.action(libraries, "alkuMarket.more") { _, _, _ in market.load() }
            self.stars.action(libraries, "alkuMarket.open") { stars, args, _ in
                guard let gift = market.gift(args.first?.asString ?? "") else { return }
                stars.openCollectible(gift, owner: StarDeal.sender(gift.object("owner_id")), sender: nil, text: nil, saved: nil, receiver: market.receiver)
            }
        }
    }

    /// Whom the gift is for, then the gifts.
    public func sendGift() {
        Task { @MainActor in
            if let peer = await pickReceiver(strings("Gifting.Title"), []) { stars.openCatalogue(for: peer) }
        }
    }
}

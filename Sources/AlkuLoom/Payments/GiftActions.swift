import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// A gift someone has: TDLib's receivedGift, or the message it came with, which has the same fields.
struct HeldGift {
    var raw: TDObject
    var gift: TDObject
    var owner: Int64

    /// Empty unless the user may do something with it.
    var id: String { raw.string("received_gift_id") ?? "" }
    var isOwn: Bool { !id.isEmpty }
    var isUnique: Bool { gift.type == "upgradedGift" }
    var title: String { (gift.string("title") ?? "") + (isUnique ? " #\(gift.int("number") ?? 0)" : "") }
    func count(_ name: String) -> Int64 { raw.int(name) ?? 0 }
}

/// The buttons of a gift's window. Prices are always Telegram's own fields; TDLib asks for the bill again and refuses when it
/// is another ("Wrong … price specified").
extension StarActions {
    private func date(_ at: Int64) -> String { StarsFormat.mediumDate(at) }
    private var now: Int64 { stars.now() }

    /// The gift is another now, or somebody else's.
    private func changed(_ words: String) {
        modals.closeAll()
        if !words.isEmpty { modals.toast(words) }
        onGifts()
        desk.changed()
    }

    // MARK: What costs nothing

    func toggleSaved(_ held: HeldGift) {
        guard held.isOwn else { return }
        let isSaved = !held.raw.bool("is_saved")
        change("gift:" + held.id, TDObject("toggleGiftIsSaved", ["received_gift_id": held.id, "is_saved": isSaved])) { [weak self] _ in
            guard let self else { return }
            self.changed(isSaved ? self.desk.text("Gift.Shown", "The gift is displayed in your profile.") : self.strings("Star.Transaction.StarGift.HideFromMyPage.Alert"))
        }
    }

    /// Puts gifts at the head of the profile, or takes one away; 6 at most, like the Mac.
    func togglePinned(_ held: HeldGift, among gifts: [TDObject]) {
        guard held.isOwn else { return }
        var pinned = gifts.filter { $0.bool("is_pinned") }.compactMap { $0.string("received_gift_id") }
        if pinned.contains(held.id) { pinned.removeAll { $0 == held.id } } else { pinned = Array(([held.id] + pinned).prefix(6)) }
        change("gift:pins", TDObject("setPinnedGifts", ["owner_id": Account.sender(held.owner), "received_gift_ids": pinned])) { [weak self] _ in self?.onGifts() }
    }

    /// The gift back for Stars. The document asked already.
    func convert(_ held: HeldGift, done: @escaping (Bool) -> Void) {
        guard held.isOwn else { return }
        change("gift:" + held.id, TDObject("sellGift", ["business_connection_id": "", "received_gift_id": held.id])) { [weak self] _ in
            done(true)
            self?.onGifts()
            self?.desk.changed()
        }
    }

    func delete(_ held: HeldGift) {
        guard held.isOwn else { return }
        Task { @MainActor in
            guard await modals.confirm(title: strings("Gift.Delete.Title"), text: strings("Gift.Delete.Text"), ok: strings("Modal.Delete", fallback: "Delete"), destructive: true) else { return }
            change("gift:" + held.id, TDObject("deleteGift", ["received_gift_id": held.id])) { [weak self] _ in self?.changed(self?.strings("Gift.Delete.Success") ?? "") }
        }
    }

    /// The collectible beside one's name, or off again.
    func wear(_ held: HeldGift, done: @escaping () -> Void = {}) {
        guard held.isUnique else { return }
        guard stars.isPremium else {
            let words = strings("Gift.Unique.Needs.Premium", fallback: "Subscribe to [Telegram Premium](premium) to wear this collectible.").replacingOccurrences(of: "(premium)", with: "()")
            return modals.toast(words) { [weak self] in self?.stars.openPremium() }
        }
        let id = held.gift.string("id") ?? ""
        let worn = account.store.users[account.store.myId ?? 0]?.raw.object("emoji_status")?.object("type")
        let isOn = worn?.type == "emojiStatusTypeUpgradedGift" && worn?.string("upgraded_gift_id") == id
        let status: Any = isOn ? NSNull() : ["@type": "emojiStatus", "type": ["@type": "emojiStatusTypeUpgradedGift", "upgraded_gift_id": id] as [String: Any], "expiration_date": 0] as [String: Any]
        change("wear", TDObject("setEmojiStatus", ["emoji_status": status])) { [weak self] _ in
            done()
            guard let self, !isOn else { return }
            self.modals.toast(PayText.fill(self.strings("Star.Nft.Tooltip.Worn"), [held.title]))
            Confetti.play?()
        }
    }

    // MARK: On sale

    /// The Mac's stars.gift.sell.loom: a price in Stars or Grams.
    func sell(_ held: HeldGift) {
        guard held.isOwn else { return }
        if held.count("next_resale_date") > now {
            return modals.info(title: strings("Gift.Resale.Unavailable.Title"), text: PayText.fill(strings("Gift.Resale.Unavailable.Text"), [date(held.count("next_resale_date"))]))
        }
        let resale = held.gift.object("resale_parameters"), isGrams = resale?.bool("gram_only") ?? false
        let shown = resale.map { isGrams ? StarsFormat.decimal(($0.int("gram_cent_count") ?? 0) * 10_000_000) : "\($0.int("star_count") ?? 0)" } ?? ""
        let title = resale == nil ? "Gift.Resale.SetSuccess" : "Gift.Resale.PriceUpdate"
        modals.open("stars.gift.sell", state: ["amountText": .string(shown), "currency": .string(isGrams ? "ton" : "stars"), "restrictsTrading": .bool(false), "isUpdating": .bool(resale != nil)], libraries: ["starGiftSell", "text"], implement: { [weak self] libraries in
            guard let self else { return }
            libraries.implementSource("starGiftSell.floorPrice") { [weak self] _, _, emit in
                self?.account.client.send(TDObject("getAvailableGifts")) { result in
                    let kind = result.objects("gifts").first { $0.object("gift")?.string("id") == held.gift.string("regular_gift_id") }
                    if let least = kind?.int("min_resale_star_count"), least > 0 { emit(.int(Int(least))) }
                }
                return {}
            }
            libraries.implement("starGiftSell.filterTonInput") { args in .string(Self.gramInput(args.first?.text ?? "")) }
            libraries.implement("starGiftSell.convert") { [weak self] args in .string(self?.converted(args[0].text, from: args[1].text) ?? "") }
            libraries.implement("starGiftSell.quote") { [weak self] args in self?.quote(args[0].text, args.dropFirst().first?.text ?? "stars") ?? .null }
        }) { [weak self] result in
            guard let self, case .record(let fields)? = result, let amount = fields["amount"]?.asInt else { return }
            let price: PaymentPrice = fields["currency"]?.asString == "ton" ? .grams(Int64(amount)) : .stars(Int64(amount))
            self.setPrice(held, price, words: self.strings(title))
        }?.view.hostedLayers = { [weak stars] element in
            let name = ["starGiftSell:star": "starTx.star", "starGiftSell:ton": "starTx.ton"][element.style.image] ?? ""
            return name.isEmpty ? nil : TopicIcons.Picture(stars?.art.mark(name, side: 40, tint: LoomCGColor(srgbRed: 0.2, green: 0.6, blue: 1, alpha: 1)))
        }
    }

    func unlist(_ held: HeldGift) { setPrice(held, nil, words: "") }

    func setPrice(_ held: HeldGift, _ price: PaymentPrice?, words: String) {
        guard held.isOwn else { return }
        change("gift:" + held.id, TDObject("setGiftResalePrice", ["received_gift_id": held.id, "price": price.map { $0.resale as Any } ?? NSNull()])) { [weak self] _ in self?.changed(words) }
    }

    private func option(_ name: String, _ other: Int64) -> Int64 { (account.store.options[name] as? NSNumber)?.int64Value ?? other }

    static func gramInput(_ text: String) -> String {
        var out = "", hasPoint = false
        for c in text.replacingOccurrences(of: ",", with: ".") {
            if c == "." { if hasPoint { break }; hasPoint = true; out += out.isEmpty ? "0." : "."; continue }
            guard c.isASCII, c.isNumber else { continue }
            if hasPoint, let point = out.firstIndex(of: "."), out.distance(from: point, to: out.endIndex) > 2 { break }
            out.append(c)
        }
        return out
    }

    /// "12.5" as hundredths.
    static func cents(_ text: String) -> Int64? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard let whole = Int64(parts.first ?? ""), whole < 10_000_000 else { return nil }
        let part = parts.count > 1 ? String((parts[1] + "00").prefix(2)) : "00"
        return Int64(part).map { whole * 100 + $0 }
    }

    /// starGiftSell.quote: the price when it may be asked, and what the seller gets of it.
    func quote(_ text: String, _ currency: String) -> Value {
        let isGrams = currency == "ton", value = isGrams ? Self.cents(text) : Int64(text)
        let least = option(isGrams ? "gift_resale_gram_cent_count_min" : "gift_resale_star_count_min", isGrams ? 100 : 125), most = option(isGrams ? "gift_resale_gram_cent_count_max" : "gift_resale_star_count_max", isGrams ? 10_000_000 : 100_000)
        let share = option(isGrams ? "gift_resale_gram_earnings_per_mille" : "gift_resale_star_earnings_per_mille", 800), part = (value ?? 0) * share / 1000
        let isFine = value.map { $0 >= least && $0 <= most } ?? false
        return .record(["amount": isFine ? .int(Int(value ?? 0)) : .null, "usd": .string(""), "proceeds": .string(value == nil ? "\(share / 10)%" : (isGrams ? PaymentPrice.grams(part) : .stars(part)).words(strings))])
    }

    /// Roughly the same in the other currency, by the rates TDLib gives; empty without them.
    private func converted(_ text: String, from currency: String) -> String {
        func rate(_ name: String) -> Double? { ((account.store.options[name] as? NSNumber)?.doubleValue ?? (account.store.options[name] as? String).flatMap(Double.init)).flatMap { $0 > 0 ? $0 : nil } }
        guard let gram = rate("million_gram_to_usd_rate").map({ $0 / 1_000_000 }), let star = rate("thousand_star_to_usd_rate").map({ $0 / 100_000 }) else { return "" }
        if currency == "ton" { return Self.cents(text).map { String(Int64(Double($0) / 100 * gram / star)) } ?? "" }
        return Int64(text).map { Self.gramInput(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double($0) * star / gram)) } ?? ""
    }

    // MARK: What is paid for

    /// Gives a collectible to somebody else: free, or for a fee.
    func transfer(_ held: HeldGift, to receiver: Int64? = nil) {
        guard held.isOwn, held.isUnique else { return }
        if held.count("next_transfer_date") > now {
            return modals.info(title: strings("Gift.Transfer.Unavailable.Title"), text: PayText.fill(strings("Gift.Transfer.Unavailable.Text"), [date(held.count("next_transfer_date"))]))
        }
        Task { @MainActor in
            var target = receiver
            if target == nil { target = await pickReceiver(strings("Gift.TransferController.Title"), [held.owner]) }
            guard let target else { return }
            stars.need([target])
            let fee = held.count("transfer_star_count")
            let request = { (price: PaymentPrice) in
                TDObject("transferGift", ["business_connection_id": "", "received_gift_id": held.id, "new_owner_id": Account.sender(target), "star_count": price.amount])
            }
            guard fee > 0 else {
                let text = PayText.fill(strings("Gift.Transfer.Confirmation.TextFree").replacingOccurrences(of: "**", with: ""), [held.title, stars.name(target)])
                guard await modals.confirm(title: strings("Gift.Transfer.Confirmation.Title"), text: text, ok: strings("Gift.Transfer.Confirmation.TransferFree")) else { return }
                return change("gift:" + held.id, request(.stars(0))) { [weak self] _ in self?.changed(self?.transferred(held, target) ?? "") }
            }
            var order = PaymentOrder(key: "gift:" + held.id, price: .stars(fee), recipient: target, title: strings("Gift.Transfer.Confirmation.Title"), text: strings("Gift.Transfer.Confirmation.Text"),
                                     values: [held.title, stars.name(target), PaymentPrice.stars(fee).words(strings)], button: strings("Gift.Transfer.Confirmation.Transfer") + " %@", done: transferred(held, target), request: request)
            order.art = art(held.gift)
            order.renew = renew(held) { fresh, order in
                order.price = .stars(fresh.count("transfer_star_count"))
                order.values[2] = order.price.words(self.strings)
            }
            order.onPaid = { [weak self] _ in self?.changed("") }
            desk.begin(order)
        }
    }

    private func transferred(_ held: HeldGift, _ target: Int64) -> String { PayText.fill(desk.text("Gift.Transferred", "%1$@ belongs to %2$@ now."), [held.title, stars.name(target)]) }

    func art(_ gift: TDObject) -> PaymentOrder.Art {
        (gift.object("model")?.object("sticker") ?? gift.object("sticker")).map { .sticker($0) } ?? .peer
    }

    /// The gift's own prices, asked for again.
    private func renew(_ held: HeldGift, _ change: @escaping (HeldGift, inout PaymentOrder) -> Void) -> @MainActor (PaymentOrder) async throws -> PaymentOrder {
        { [account] order in
            let raw = try await account.client.request(TDObject("getReceivedGift", ["received_gift_id": held.id]))
            var next = order
            change(HeldGift(raw: raw, gift: raw.object("gift")?.object("gift") ?? held.gift, owner: held.owner), &next)
            guard next.price.amount > 0 else { throw TDError(code: 400, message: "FORM_EXPIRED") }
            return next
        }
    }

    /// Makes a collectible of a gift. The price falls with time, so it is asked for when the button is clicked.
    func upgrade(_ held: HeldGift) {
        guard held.isOwn, !held.isUnique else { return }
        let id = held.gift.string("id") ?? "", isPrepaid = held.count("prepaid_upgrade_star_count") > 0
        guard loading.insert("upgrade").inserted else { return }
        Task { @MainActor in
            defer { loading.remove("upgrade") }
            do {
                let preview = try await account.client.request(TDObject("getGiftUpgradePreview", ["regular_gift_id": id]))
                let price = isPrepaid ? 0 : try self.price(preview)
                stars.openUpgrade(preview, held, price: price) { [weak self] in self?.upgrade(held, price: price, keeps: $0) }
            } catch {
                modals.toast((error as? TDError)?.message ?? strings("UnknownError"))
            }
        }
    }

    /// The button of the upgrade's window.
    private func upgrade(_ held: HeldGift, price: Int64, keeps: Bool) {
        let id = held.gift.string("id") ?? "", title = strings("Gift.Upgrade.Upgrade")
        let request = { (price: PaymentPrice) in
            TDObject("upgradeGift", ["business_connection_id": "", "received_gift_id": held.id, "keep_original_details": keeps, "star_count": price.amount])
        }
        guard price > 0 else { return change("gift:" + held.id, request(.stars(0))) { [weak self] in self?.upgraded($0, held) } }
        let name = strings("Stars.Transaction.GiftSimple")
        var order = PaymentOrder(key: "gift:" + held.id, price: .stars(price), recipient: 0, title: title, text: desk.text("Gift.Upgrade.Ask", "Upgrade **%1$@** to a unique collectible for **%2$@**?"),
                                 values: [name, PaymentPrice.stars(price).words(strings)], button: desk.text("Gift.Upgrade.Button", "Upgrade for %@"), done: desk.text("Gift.Upgraded", "The gift is a collectible now."), request: request)
        order.recipientName = "Telegram"
        order.picture = telegram
        order.art = art(held.gift)
        order.renew = { [weak self] order in
            guard let self else { return order }
            var next = order
            next.price = .stars(try self.price(try await self.account.client.request(TDObject("getGiftUpgradePreview", ["regular_gift_id": id]))))
            next.values[1] = next.price.words(self.strings)
            return next
        }
        order.onPaid = { [weak self] in self?.upgraded($0, held) }
        desk.begin(order)
    }

    /// giftUpgradePreview.prices: the first is the price now.
    private func price(_ preview: TDObject) throws -> Int64 {
        let prices = preview.objects("prices") + preview.objects("next_prices"), now = now
        guard let price = prices.filter({ $0.int("date") ?? 0 <= now }).max(by: { $0.int("date") ?? 0 < $1.int("date") ?? 0 }) ?? prices.first, let count = price.int("star_count"), count > 0 else {
            throw TDError(code: 400, message: strings("UnknownError"))
        }
        return count
    }

    private func upgraded(_ result: TDObject, _ held: HeldGift) {
        changed(desk.text("Gift.Upgraded", "The gift is a collectible now."))
        guard result.type == "upgradeGiftResult", let gift = result.object("gift") else { return }
        stars.openCollectible(gift, owner: held.owner, sender: nil, text: nil, saved: result.bool("is_saved"), held: HeldGift(raw: result, gift: gift, owner: held.owner))
        Confetti.play?()
    }

    /// Pays for the upgrade of a gift somebody else has.
    func buyUpgrade(_ held: HeldGift) {
        let hash = held.raw.string("prepaid_upgrade_hash") ?? "", count = held.gift.int("upgrade_star_count") ?? 0
        guard !hash.isEmpty, count > 0 else { return }
        var order = PaymentOrder(key: "upgrade:" + hash, price: .stars(count), recipient: held.owner, title: strings("Star.Transaction.Button.GiftUpgrade"),
                                 text: desk.text("Gift.BuyUpgrade", "Pay for the upgrade of %1$@'s gift to a unique collectible?"), values: [stars.name(held.owner)],
                                 button: desk.text("Gift.BuyUpgrade.Button", "Gift for %@"), done: desk.text("Gift.BuyUpgrade.Done", "The upgrade is paid for."), request: { price in
            TDObject("buyGiftUpgrade", ["owner_id": Account.sender(held.owner), "prepaid_upgrade_hash": hash, "star_count": price.amount])
        })
        order.art = art(held.gift)
        order.onPaid = { [weak self] _ in self?.changed(""); Confetti.play?() }
        desk.begin(order)
    }

    /// Takes who gave it, to whom and with which words off a collectible, for good.
    func dropDetails(_ held: HeldGift) {
        let count = held.count("drop_original_details_star_count")
        guard held.isOwn, count > 0 else { return }
        var order = PaymentOrder(key: "gift:" + held.id, price: .stars(count), recipient: 0, title: strings("StarGift.RemoveDescriptionTitle"), text: strings("StarGift.RemoveDescriptionInfo"),
                                 button: strings("StarGift.RemoveDescriptionConfirm"), done: desk.text("Gift.Dropped", "The description was removed."), request: { price in
            TDObject("dropGiftOriginalDetails", ["received_gift_id": held.id, "star_count": price.amount])
        })
        order.recipientName = "Telegram"
        order.picture = telegram
        order.art = art(held.gift)
        order.renew = renew(held) { fresh, order in order.price = .stars(fresh.count("drop_original_details_star_count")) }
        order.onPaid = { [weak self] _ in self?.changed("") }
        desk.begin(order)
    }

    /// Buys a collectible that is on sale, for oneself or for `receiver`. A price that went up meanwhile comes back with the
    /// answer and is asked about anew.
    func buy(_ gift: TDObject, for receiver: Int64? = nil) {
        guard let resale = gift.object("resale_parameters"), let me = account.store.myId else { return }
        let receiver = receiver ?? me, name = gift.string("name") ?? "", title = HeldGift(raw: gift, gift: gift, owner: 0).title
        let price: PaymentPrice = resale.bool("gram_only") ? .grams(resale.int("gram_cent_count") ?? 0) : .stars(resale.int("star_count") ?? 0)
        guard price.amount > 0 else { return }
        let seller = StarDeal.sender(gift.object("owner_id"))
        func fill(_ order: inout PaymentOrder) {
            order.values = [title, order.price.words(strings), stars.name(receiver)]
            order.done = PayText.fill(strings(receiver == me ? "Star.Nft.Gift.Buy.Success.Self" : "Star.Nft.Gift.Buy.Success").replacingOccurrences(of: "**", with: ""), order.values)
        }
        var order = PaymentOrder(key: "buy:" + name, price: price, recipient: receiver == me ? seller ?? 0 : receiver, title: strings("Star.Nft.Gift.Confirm.Title"), text: strings(receiver == me ? "Star.Nft.Gift.Buy.Confirm.Self" : "Star.Nft.Gift.Buy.Confirm"),
                                 button: strings("Star.Nft.Gift.Confirm.Ok"), done: "", request: { price in
            TDObject("sendResoldGift", ["gift_name": name, "owner_id": Account.sender(receiver), "price": price.resale, "text": FormattedText("").td, "is_private": false])
        })
        if order.recipient == 0 { order.recipientName = gift.string("owner_name")?.nonEmpty ?? "Telegram"; order.picture = telegram }
        order.art = art(gift)
        fill(&order)
        order.raised = { $0.type == "giftResaleResultPriceIncreased" ? PaymentPrice(resale: $0.object("price")) : nil }
        order.refresh = fill
        order.onPaid = { [weak self] _ in
            self?.changed("")
            if receiver == me { Confetti.playStars?() }
        }
        desk.begin(order)
    }

    /// Offers its owner Stars or Grams for a collectible that is not on sale; they are held until the answer.
    func offer(_ gift: TDObject) {
        guard gift.bool("can_send_purchase_offer"), let owner = StarDeal.sender(gift.object("owner_id")) else { return }
        let title = HeldGift(raw: gift, gift: gift, owner: 0).title, hours = [6, 12, 24, 36, 48, 72]
        Task { @MainActor in
            let form = ModalForm(title: strings("StarGift.Offer.Title"), sections: [
                .init(footer: "", rows: [.choice("currency", options: [("stars", strings("StarGift.Offer.CurrencyStars")), ("ton", strings("StarGift.Offer.CurrencyTon"))], selected: "stars")]),
                .init(footer: PayText.fill(strings("StarGift.Offer.AmountHelp").replacingOccurrences(of: "**", with: ""), [title]), rows: [.text("amount", placeholder: strings("StarGift.Offer.EnterOffer"), limit: 10, allow: "0123456789.")]),
                .init(header: strings("StarGift.Offer.Duration"), rows: [.choice("hours", options: hours.map { ("\($0)", strings.plural("Timer.Hours", $0)) }, selected: "24")]),
            ], ok: desk.text("Continue", "Continue"))
            guard let values = await modals.form(form) else { return }
            let isGrams = values.choice("currency") == "ton", text = values.text("amount")
            guard let count = isGrams ? Self.cents(text) : Int64(text), count > 0, let duration = values.choice("hours").flatMap(Int.init) else { return modals.toast(desk.text("NoAmount", "This is not an amount.")) }
            let toll = await toll(owner)
            let price: PaymentPrice = isGrams ? .grams(count) : .stars(count)
            var order = PaymentOrder(key: "offer:" + (gift.string("name") ?? ""), price: price, recipient: owner, title: strings("StarGift.Offer.ConfirmTitle"), text: strings("StarGift.Offer.ConfirmInfo"),
                                     values: [price.words(strings), stars.name(owner), title], button: strings("StarGift.Offer.SubmitOffer"), done: desk.text("Offer.Done", "Your offer was sent."), request: { price in
                TDObject("sendGiftPurchaseOffer", ["owner_id": Account.sender(owner), "gift_name": gift.string("name") ?? "", "price": price.resale, "duration": duration * 3600, "paid_message_star_count": toll])
            })
            order.art = art(gift)
            order.extraStars = toll
            if toll > 0 { order.terms = strings("StarGift.Offer.MessageFee") + ": " + PaymentPrice.stars(toll).words(strings) }
            order.onPaid = { [weak self] _ in self?.changed("") }
            desk.begin(order)
        }
    }

    var telegram: String { stars.avatars.name(title: "Telegram", accent: 5, photo: nil, size: 80) }
}

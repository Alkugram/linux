import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Sending a gift or Premium: the Mac's stars.gift.preview.loom with the words, the hidden name and the upgrade. Its button
/// names the price and opens the payment card, which has the balance and pays.
extension StarActions {
    /// Someone is chosen first when nobody is (Settings ▸ Send a Gift gives to oneself from here).
    func send(gift item: TDObject, to peer: Int64) {
        guard let gift = item.object("gift") else { return }
        if gift.object("auction_info") != nil { return modals.toast(desk.text("Gift.Auction", "This gift is only sold at an auction, which AlkuGram for Linux has not yet. Bid on your phone.")) }
        if gift.bool("is_premium"), !stars.isPremium { return stars.openPremium() }
        if gift.object("user_limits")?.int("remaining_count") == 0 { return modals.toast(strings("Gift.Options.Gift.BuyLimitReached")) }
        guard (gift.int("next_send_date") ?? 0) > stars.now() else { openPreview(.gift(item), peer); return }
        // Locked for now: Telegram says why, and until when.
        account.client.send(TDObject("canSendGift", ["gift_id": gift.string("id") ?? "0"])) { [weak self] result in
            if result.type == "canSendGiftResultOk" { self?.openPreview(.gift(item), peer) } else { self?.modals.toast(result.object("reason")?.string("text") ?? result.string("message") ?? "") }
        }
    }

    func send(premium option: TDObject, to peer: Int64) {
        guard peer > 0, peer != account.store.myId else { return }
        openPreview(.premium(option), peer)
    }

    enum Present { case gift(TDObject), premium(TDObject) }

    @discardableResult
    func openPreview(_ present: Present, _ peer: Int64) -> Modal? {
        let page = Preview(present, peer)
        let me = account.store.myId ?? 0
        stars.need([peer, me])
        desk.loadBalance(.stars(0))
        let sticker: TDObject?
        switch present {
        case .gift(let item): sticker = item.object("gift")?.object("sticker")
        case .premium(let option): sticker = option.object("sticker")
        }
        stars.emoji.register("giftPreview:sticker", sticker, play: .once, isGift: true)
        Task { @MainActor in
            page.toll = await toll(peer)
            stars.setNeedsUpdate()
        }
        let modal = stars.open("stars.gift.preview", state: ["recipientIsAccount": .bool(peer == me)], libraries: ["giftPreview"]) { [weak self] in self?.install($0, page) }
        page.modal = modal
        let layers = modal?.view.hostedLayers
        modal?.view.hostedLayers = { [weak self] element in
            switch element.style.image {
            case "giftPreview:wallpaper": return self.map { GiftWallpaper($0.stars) }
            case "giftPreview:buttonStars": return GiftButtonTwinkles()
            default: return layers?(element)
            }
        }
        return modal
    }

    final class Preview {
        var present: Present
        let peer: Int64
        /// The receiver takes Stars for messages, so a gift goes without words.
        var toll: Int64 = 0
        weak var modal: Modal?
        init(_ present: Present, _ peer: Int64) { self.present = present; self.peer = peer }
    }

    private func install(_ libraries: LoomLibraries, _ page: Preview) {
        stars.source(libraries, "giftPreview.state") { [weak self] _ in self?.record(page) ?? .null }
        libraries.implement("giftPreview.filterMessage") { args in
            // No empty lines at the head, two at most between the words.
            let text = args.first?.text ?? "", list = args.dropFirst().first ?? .list([])
            return text.contains("\n\n\n") || text.hasPrefix("\n") ? .record(["text": .string(Self.trimmed(text)), "entities": .list([])]) : .record(["text": .string(text), "entities": list])
        }
        libraries.implement("giftPreview.isEmojiFileId") { args in .bool(Int64(args.first?.text ?? "").map { $0 != 0 } ?? false) }
        libraries.implement("giftPreview.wishPreview") { [weak self] args in self?.wish(args) ?? .null }
        libraries.implement("giftPreview.premiumDraftSpans") { args in
            let text = RichFields.text(args[0].text, args[1])
            return .list(CustomEmoji.spans(text.text, text.entities).map { Self.colored($0, args[2].text) })
        }
        func info(_ name: String) {
            libraries.implement("giftPreview." + name) { args in
                .list(StarsFormat.markdown(args.first?.text ?? "", weight: "regular").map { span in
                    guard case .record(var fields) = span else { return span }
                    fields["color"] = .string(fields["link"] == nil ? "secondary" : "accent")
                    if let text = fields["text"]?.asString { fields["text"] = .string(text.replacingOccurrences(of: Self.upgradeMark, with: args.dropFirst().first?.text ?? "").replacingOccurrences(of: "🤡", with: "★")) }
                    return .record(fields)
                })
            }
        }
        for name in ["upgradeInfoSpans", "auctionDroppedSpans", "balanceSpans"] { info(name) }
        libraries.implement("giftPreview.captions") { args in
            func caption(_ text: String, _ color: String, size: Double = 13, padding: Double) -> Value {
                .record(["width": .double(Double(ChatPaneLibrary.width(text, .systemFont(ofSize: size, weight: .medium))) + padding), "height": .double((size * 1.24).rounded(.up)),
                         "spans": .list([.record(["text": .string(text), "size": .double(size), "weight": .string("medium"), "color": .string(color)])])])
            }
            func text(_ i: Int) -> String { args.indices.contains(i) ? args[i].asString ?? "" : "" }
            var fields = ["view": caption(text(0), "white", padding: 38), "upgrade": caption(text(1), "white", padding: 38)]
            if !text(3).isEmpty {
                fields["badge"] = caption(text(3), "underSelectedColor", size: 16, padding: 32)
                fields["labels"] = .record(["left": caption(text(2), "white", padding: 0), "right": caption(text(4), "white", padding: 0)])
            }
            return .record(fields)
        }
        libraries.implement("giftPreview.badgeShape") { args in Self.badge(args[0].asDouble ?? 0, args[1].asDouble ?? 0) }
        let action = { (name: String, body: @escaping (StarActions, [Value]) -> Void) in
            self.stars.action(libraries, "giftPreview." + name) { me, args, _ in me.act { body($0, args) } }
        }
        action("openMarketplace") { me, _ in if case .gift(let item) = page.present { me.openMarket(item, for: page.peer) } }
        action("previewUpgrade") { me, _ in me.modals.toast(me.desk.text("Gift.Upgrade.Text", "The gift becomes a unique collectible with a model, a backdrop and a symbol of its own, which can be transferred and sold. It can't be turned into Stars after that.")) }
        action("showAuctionInfo") { me, _ in me.stars.notHere() }
        action("openAuctionBid") { me, _ in me.stars.notHere() }
        libraries.implementAction("giftPreview.pickEmoji") { [weak self, weak page] args, call in
            defer { call.reply() }
            guard args.count > 1, let view = page?.modal?.view else { return }
            self?.stars.pickEmoji?(view, args[1].text) { text, custom in call.send(args[0].text, [.string(text), custom.map { .string("\($0)") } ?? .null]) }
        }
        action("openAuthorMenu") { me, _ in if case .gift(let item) = page.present, let author = item.object("gift")?.int("publisher_chat_id"), author != 0 { me.stars.openChat(author) } }
        action("buyStars") { me, args in
            let needed = Int64(args.first?.asInt ?? 0)
            me.desk.topUp(.stars(needed), max(0, needed - (me.desk.balance(.stars(0)) ?? 0)))
        }
        action("sendStarGift") { me, args in
            guard args.count >= 6 else { return }
            me.pay(page, isPrivate: args[1].isTruthy, upgrade: args[2].isTruthy, text: RichFields.text(args[4].text, args[5]))
        }
        action("buyPremiumWithStars") { me, args in me.payPremium(page, inStars: true, text: args.count > 2 ? RichFields.text(args[1].text, args[2]) : FormattedText("")) }
        action("buyPremium") { me, args in me.payPremium(page, inStars: false, text: args.count > 2 ? RichFields.text(args[1].text, args[2]) : FormattedText("")) }
    }

    static let upgradeMark = "\u{1}up\u{1}"

    static func trimmed(_ text: String) -> String {
        var text = String(text.drop { $0 == "\n" })
        while text.contains("\n\n\n") { text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return text
    }

    private static func colored(_ span: Value, _ color: String) -> Value {
        guard case .record(var fields) = span else { return span }
        fields["color"] = .string(color)
        fields["size"] = .double(13)
        return .record(fields)
    }

    /// A rounded bar with a tail at `tail` of its width.
    static func badge(_ width: Double, _ tail: Double) -> Value {
        let r = 15.0, tip = min(width, max(0, width * min(1, max(0, tail)))), left = max(0, tip - 10), right = min(width, tip + 10)
        // At an end the tail takes the corner's place.
        let start = left < r ? "L 0 15" : "", d = "M \(r) 0 L \(width - r) 0 C \(width - 6.7) 0 \(width) 6.7 \(width) 15 "
            + (right > width - r ? "L \(right) 30 " : "C \(width) 23.3 \(width - 6.7) 30 \(width - r) 30 L \(right) 30 ")
            + "L \(tip) 38 L \(left) 30 " + (left < r ? start : "L \(r) 30 C 6.7 30 0 23.3 0 15") + " C 0 6.7 6.7 0 \(r) 0 Z"
        return .record(["d": .string(d), "width": .double(width), "height": .double(38), "x": .double(0), "y": .double(0)])
    }

    private func wish(_ args: [Value]) -> Value {
        guard args.count >= 4 else { return .null }
        let isEmpty = args[0].text.isEmpty, text = isEmpty ? FormattedText(args[2].text) : RichFields.text(args[0].text, args[1])
        let size = stars.measure.shape("w", [TextPiece(text.text, .systemFont(ofSize: 13), .black)], maxWidth: 180 - 26).size
        let width = Double(size.width).rounded(.up), height = Double(size.height).rounded(.up)
        return .record(["spans": .list(CustomEmoji.spans(text.text, text.entities).map { Self.colored($0, isEmpty ? args[3].text + "@0.6" : args[3].text) }), "textWidth": .double(width + 1), "textHeight": .double(height),
                        "bubbleWidth": .double(max(42, width + 26)), "bubbleHeight": .double(max(36, height + 20)), "accessibility": .string(isEmpty ? "" : text.text)])
    }

    /// giftPreview.state.
    func record(_ page: Preview) -> Value {
        let me = account.store.myId ?? 0, isDark = stars.palette().isDark, name = stars.name(page.peer)
        func first(_ id: Int64) -> String { account.store.users[id]?.raw.string("first_name")?.nonEmpty ?? stars.name(id) }
        var fields: [String: Value] = [
            "peerId": .string(String(page.peer)), "myPeerId": .string(String(me)), "isChannel": .bool(stars.isChannel(page.peer)), "peerTitle": .string(name), "peerCompactTitle": .string(first(page.peer)), "myName": .string(first(me)),
            "starsBalance": desk.balance(.stars(0)).map { .int(Int($0)) } ?? .null, "balanceTotal": desk.balance(.stars(0)).map { .double(Double($0)) } ?? .null, "paidMessageStars": page.toll > 0 ? .int(Int(page.toll)) : .null,
            "messageLimit": (account.store.options["gift_text_length_max"] as? NSNumber).map { .int($0.intValue) } ?? .null, "liteAnimations": .bool(!PowerSaving.allows("animations")), "reduceMotion": .bool(!PowerSaving.allows("animations")), "isDark": .bool(isDark), "serviceTextColor": .string("#ffffff"),
            "serviceBlurTint": .string("#00000059"), "barTrackColor": .string("grayForeground"), "appearanceRev": .null, "timeDifference": .int(0), "auction": .record([:]), "auctionDropSize": .int(0), "isAuction": .bool(false), "ribbonGlass": .bool(false),
            "upgradeMarker": .string(Self.upgradeMark), "decimalSeparator": .string("."),
        ]
        switch page.present {
        case .gift(let item):
            let gift = item.object("gift") ?? TDObject("gift"), limits = gift.object("overall_limits"), upgrade = gift.int("upgrade_star_count") ?? 0
            fields["kind"] = .string("starGift")
            fields["giftStars"] = .int(Int(gift.int("star_count") ?? 0))
            fields["convertStars"] = .int(Int(gift.int("default_sell_star_count") ?? 0))
            fields["upgradeStars"] = upgrade > 0 ? .int(Int(upgrade)) : .null
            fields["disallowsUnique"] = .bool(false)
            // The Mac's "2x … 10x" sends as many gifts one after another; here every gift is a payment with its own click.
            fields["requiresPremium"] = .bool(true)
            fields["perUserRemains"] = .number(gift.object("user_limits")?.int("remaining_count"))
            let author = gift.int("publisher_chat_id") ?? 0
            fields["authorUsername"] = author == 0 ? .null : .string(stars.name(author))
            if let limits {
                fields["availability"] = .record(["remains": .int(Int(limits.int("remaining_count") ?? 0)), "total": .int(Int(limits.int("total_count") ?? 0)),
                                                  "minResaleStars": (item.int("resale_count") ?? 0) > 0 ? .number(item.int("min_resale_star_count")) : .null, "resale": .int(Int(item.int("resale_count") ?? 0))])
            }
        case .premium(let option):
            let count = option.int("star_count") ?? 0
            fields["kind"] = .string("premium")
            fields["premiumMonths"] = .int(Int(option.int("month_count") ?? 0))
            fields["premiumPrice"] = .string(ServiceText.money(option.int("amount") ?? 0, option.string("currency") ?? "USD"))
            fields["premiumStarAmount"] = count > 0 ? .int(Int(count)) : .null
            fields["premiumStarOptionAmount"] = count > 0 ? .int(Int(count)) : .null
        }
        return .record(fields)
    }

    // MARK: - Paying

    private func sent(_ page: Preview) {
        modals.closeAll()
        desk.changed()
        onGifts()
        if page.peer != account.store.myId { stars.openChat(page.peer) }
        if case .gift = page.present { Confetti.playStars?() } else { Confetti.play?() }
    }

    func pay(_ page: Preview, isPrivate: Bool, upgrade: Bool, text: FormattedText) {
        guard case .gift(let item) = page.present, let gift = item.object("gift") else { return }
        let id = gift.string("id") ?? "0", me = account.store.myId ?? 0, isSelf = page.peer == me
        let words = page.toll > 0 ? FormattedText("") : text
        func price(_ gift: TDObject) -> Int64 { (gift.int("star_count") ?? 0) + (upgrade ? gift.int("upgrade_star_count") ?? 0 : 0) }
        let count = PaymentPrice.stars(price(gift))
        func fill(_ order: inout PaymentOrder) { order.values = isSelf ? [order.price.words(strings)] : [stars.name(page.peer), order.price.words(strings)] }
        let request = TDObject("sendGift", ["gift_id": id, "owner_id": Account.sender(page.peer), "text": words.td, "is_private": isPrivate, "pay_for_upgrade": upgrade])
        var order = PaymentOrder(key: "gift:\(id):\(page.peer)", price: count, recipient: page.peer, title: strings(isSelf ? "StarGift.Preview.Title.Buy" : "StarGift.Preview.Title"),
                                 text: isSelf ? desk.text("Gift.AskSelf", "Buy this gift for yourself for **%1$@**?") : desk.text("Gift.Ask", "Send this gift to **%1$@** for **%2$@**?"),
                                 button: strings(isSelf ? "Stars.GiftPreview.Buy" : "Stars.GiftPreview.Send"), done: isSelf ? desk.text("Gift.Bought", "The gift is yours.") : desk.text("Gift.Sent", "The gift was sent."), request: { _ in request })
        fill(&order)
        order.art = art(gift)
        let client = account.client
        func fresh(_ then: @escaping (TDObject?, TDObject) -> Void) {
            client.send(TDObject("getAvailableGifts")) { result in then(result.objects("gifts").first { $0.object("gift")?.string("id") == id }, result) }
        }
        // sendGift has no price of its own: TDLib pays what its list says. So the list is asked for first, and another price
        // than the card's is not paid.
        order.perform = { asked, answer in
            fresh { item, result in
                guard result.type != "error" else { return answer(TDObject("error", ["code": 400, "message": result.string("message") ?? ""])) }
                guard let gift = item?.object("gift") else { return answer(TDObject("error", ["code": 400, "message": "STARGIFT_USAGE_LIMITED"])) }
                guard price(gift) == asked.amount else { return answer(TDObject("error", ["code": 400, "message": "PRICE_CHANGED"])) }
                client.pay(request, completion: answer)
            }
        }
        order.renew = { [account] old in
            let result = try await account.client.request(TDObject("getAvailableGifts"))
            guard let gift = result.objects("gifts").first(where: { $0.object("gift")?.string("id") == id })?.object("gift") else { throw TDError(code: 400, message: self.strings("Gift.SoldOut.Error")) }
            var next = old
            next.price = .stars(price(gift))
            fill(&next)
            return next
        }
        order.onPaid = { [weak self] _ in self?.sent(page) }
        desk.begin(order)
    }

    /// Premium as a gift, for Stars or for money (then by the checkout).
    func payPremium(_ page: Preview, inStars: Bool, text: FormattedText) {
        guard case .premium(let option) = page.present else { return }
        let months = option.int("month_count") ?? 0
        let amount = inStars ? option.int("star_count") ?? 0 : option.int("amount") ?? 0
        guard amount > 0 else { return }
        let purpose: [String: Any] = ["@type": "telegramPaymentPurposePremiumGift", "currency": inStars ? "XTR" : option.string("currency") ?? "USD", "amount": amount, "user_id": page.peer, "month_count": months, "text": text.td]
        let name = stars.name(page.peer), time = strings.plural("Timer.Months", Int(months))
        invoices?.open(["@type": "inputInvoiceTelegram", "purpose": purpose], message: nil, adjust: { [weak self] order in
            guard let self else { return }
            order.key = "premium:\(page.peer):\(months)"
            order.recipient = page.peer
            order.recipientName = nil
            order.title = self.strings("Gifting.PremWithStars.Confirm.Title")
            order.text = self.desk.text("Premium.Ask", "Give **%1$@** Telegram Premium for %2$@ for **%3$@**?")
            order.values = [name, time, order.price.words(self.strings)]
            order.done = self.desk.text("Premium.Sent", "Telegram Premium was given.")
            if let sticker = option.object("sticker") { order.art = .sticker(sticker) }
        }) { [weak self] status in if status == .paid { self?.sent(page) } }
    }
}

/// The chat's wallpaper behind the gift.
final class GiftWallpaper: LoomHostedLayer {
    let layer = LoomCALayer()
    private weak var stars: StarsLibrary?
    private var size = CGSize.zero

    init(_ stars: StarsLibrary) {
        self.stars = stars
        layer.contentsGravity = .resizeAspectFill
        layer.masksToBounds = true
    }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        guard let stars, size != self.size, size.width > 1, size.height > 1 else { return }
        self.size = size
        layer.contents = Wallpaper(palette: stars.palette(), scale: Double(scale)).image(size: size)
    }
}

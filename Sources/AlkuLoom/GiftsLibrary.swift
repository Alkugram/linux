import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// The gifts: their tiles, a received gift's windows (a regular one's is the transaction's document, as on the Mac; a
/// collectible has its own), a collectible's value and the catalogue. What its buttons do is in Payments/ (StarActions).
public extension StarsLibrary {
    // MARK: - Tiles

    static let blue = "blue"

    /// The prelude's GiftCard. `catalog`: the catalogue's tile; else the profile's.
    internal func card(key: String, gift: TDObject?, unique: TDObject? = nil, sticker: TDObject?, catalog: Bool, ribbon: (String, [RGBA])? = nil, price: Value = .null, badge: Value = .null,
                       from: Int64? = nil, invisible: Bool = false, pinned: Bool = false, border: String = "", paid: Bool = false, width: Double = 114, height: Double) -> [String: Value] {
        let palette = palette(), look = GiftArt.Look(unique)
        let media = "giftSticker:" + key
        // The Mac's cards stand still; a paid gift's (GiftCardsLoomLibrary) at the end of its animation.
        if let sticker { emoji.register(media, sticker, play: paid && sticker.object("format")?.type == "stickerFormatTgs" ? .last : .first, isGift: true) }
        let side = catalog ? 88.0 : 80.0
        let center = (catalog ? 16 : ((height - side) / 2).rounded(.down)) + side / 2 - 1
        return [
            "avatar": .string(from.map { "giftAvatar:" + avatar($0, 20) } ?? ""), "backdrop": .string(look == nil ? "" : art.backdrop(unique, .item, width: width, height: height - 2, centerY: center, radius: 16)),
            "clip": .bool(ribbon == nil), "dark": .bool(palette.isDark), "giftId": .string((unique ?? gift)?.string("id") ?? key), "glass": .bool(false), "height": .double(height), "id": .string("gift." + key),
            "invisible": .bool(invisible), "key": .string(key), "label": .string(unique.map(title) ?? strings("Stars.Transaction.GiftSimple", fallback: "Gift")), "locked": .bool(false), "market": .bool(false), "patternOnly": .bool(false), "payment": .bool(false),
            "pinned": .bool(pinned), "premiumBorder": .string(border), "price": price, "priceBadge": badge, "ribbon": ribbon.map { GiftArt.ribbon($0.0, $0.1) } ?? .null, "starsLine": .null,
            "sticker": .string(sticker == nil ? "" : media), "surface": .string("background"), "text": .null, "tint": .string(""), "toggle": .null, "ton": .null, "value": .string(""),
        ]
    }

    internal func title(_ unique: TDObject) -> String { "\(unique.string("title") ?? "") #\(unique.int("number") ?? 0)" }

    /// The price at a catalogue tile's foot.
    internal func pill(stars count: Int64, key: String) -> Value {
        let text = StarsFormat.number(count), gold = "#FFAC04"
        let width = ChatPaneLibrary.width(text, .systemFont(ofSize: 11, weight: .semibold)) + 15
        return .record([
            "dark": .bool(palette().isDark), "effect": .string("giftEffect:" + key), "fill": .string(palette().isDark ? "#FFC83D1A" : "#FFC83D33"), "glass": .bool(false), "height": .double(30), "ink": .string(gold), "relief": .bool(false),
            "spans": .list([.record(["text": .string("★"), "emoji": .string("starTx.star"), "size": .double(13)]), .record(["text": .string(" " + text), "size": .double(11), "weight": .string("semibold"), "color": .string(gold)])]),
            "textWidth": .null, "textHeight": .null, "tint": .null, "width": .double(width + 18),
        ])
    }

    /// The price in money of a Premium gift.
    internal func pill(_ text: String) -> Value {
        let width = ChatPaneLibrary.width(text, .systemFont(ofSize: 11, weight: .semibold))
        return .record([
            "dark": .bool(palette().isDark), "effect": .string(""), "fill": .string("accent@0.2"), "glass": .bool(false), "height": .double(30), "ink": .string("accent"), "relief": .bool(false),
            "spans": .list([.record(["text": .string(text), "size": .double(11), "weight": .string("semibold"), "color": .string("accent")])]), "textWidth": .null, "textHeight": .null, "tint": .null, "width": .double(width + 16),
        ])
    }

    /// A tile of the profile's Gifts tab for a receivedGift.
    internal func profileCard(_ received: TDObject, key: String, own: Bool, width: Double) -> Value {
        let sent = received.object("gift"), dark = palette().isDark
        let unique = sent?.type == "sentGiftUpgraded" ? sent?.object("gift") : nil, gift = unique == nil ? sent?.object("gift") : nil
        var ribbon: (String, [RGBA])?, badge = Value.null
        if let unique {
            if let resale = unique.object("resale_parameters") {
                ribbon = (strings("Gift.Sale", fallback: "on sale"), GiftArt.ribbonColors("green", dark: dark))
                badge = .record(["glass": .bool(false), "textWidth": .null, "textHeight": .null, "spans": .list([
                    .record(["text": .string("★"), "emoji": .string("starTx.star"), "size": .double(13)]), .record(["text": .string(" " + StarsFormat.number(resale.int("star_count") ?? 0)), "size": .double(13), "color": .string("white")]),
                ])])
            } else {
                ribbon = ("#\(unique.int("number") ?? 0)", GiftArt.Look(unique).map { GiftArt.ribbonColors(edge: $0.edge) } ?? GiftArt.ribbonColors(Self.blue, dark: dark))
            }
        } else if let total = gift?.object("overall_limits")?.int("total_count"), total > 0 {
            let short = Numbers.short(Int(total))
            ribbon = (StarsFormat.fill(strings("Star.Transaction.Availability.Of", fallback: "%1$d of %2$@"), "1", short), GiftArt.ribbonColors(Self.blue, dark: dark))
        }
        let pinned = received.bool("is_pinned")
        var fields = card(key: key, gift: gift, unique: unique, sticker: unique?.object("model")?.object("sticker") ?? gift?.object("sticker"), catalog: false, ribbon: ribbon, badge: badge,
                          from: pinned ? nil : StarDeal.sender(received.object("sender_id")), invisible: !received.bool("is_saved"), pinned: pinned, width: width, height: 130)
        fields["hasReference"] = .bool(own && received.string("received_gift_id")?.isEmpty == false)
        fields["isUnique"] = .bool(unique != nil)
        fields["collectionIds"] = .list(((received["collection_ids"] as? [Any]) ?? []).compactMap { ($0 as? NSNumber).map { .int($0.intValue) } })
        return .record(fields)
    }

    /// A tile of the market: what a collectible on sale costs.
    internal func marketCard(_ gift: TDObject, key: String) -> Value {
        let resale = gift.object("resale_parameters"), isGrams = resale?.bool("gram_only") == true
        let price = isGrams ? pill(PaymentPrice.grams(resale?.int("gram_cent_count") ?? 0).words(strings)) : pill(stars: resale?.int("star_count") ?? 0, key: key)
        let ribbon = ("#\(gift.int("number") ?? 0)", GiftArt.Look(gift).map { GiftArt.ribbonColors(edge: $0.edge) } ?? GiftArt.ribbonColors(Self.blue, dark: palette().isDark))
        return .record(card(key: key, gift: nil, unique: gift, sticker: gift.object("model")?.object("sticker"), catalog: true, ribbon: ribbon, price: price, width: 116, height: 154))
    }

    // MARK: - A received gift

    /// The window of a gift from someone's profile.
    func openReceived(_ received: TDObject, owner: Int64) {
        guard let sent = received.object("gift"), let gift = sent.object("gift") else { return }
        let sender = StarDeal.sender(received.object("sender_id")), text = received.object("text")
        need([owner, sender].compactMap { $0 })
        if sent.type == "sentGiftUpgraded" {
            openCollectible(gift, owner: owner, sender: sender, text: text, saved: received.bool("is_saved"), held: HeldGift(raw: received, gift: gift, owner: owner))
            return
        }
        var deal = StarDeal(gift: gift, from: sender, to: owner, date: received.int("date") ?? 0, paid: owner != account.store.myId)
        deal.isGift = true
        openDetails("starGift", deal, details(of: received, gift: gift, sender: sender, receiver: owner, profile: true, date: deal.date))
    }

    private func details(of object: TDObject, gift: TDObject, sender: Int64?, receiver: Int64?, profile: Bool, date: Int64) -> GiftDetails {
        var details = GiftDetails()
        details.held = receiver.map { HeldGift(raw: object, gift: gift, owner: $0) }
        details.hash = object.string("prepaid_upgrade_hash").flatMap { $0.isEmpty ? nil : $0 }
        details.deadline = date + ((account.store.options["gift_sell_period"] as? NSNumber)?.int64Value ?? 90 * 86400)
        let sell = object.int("sell_star_count") ?? 0
        details.convert = sell > 0 ? sell : nil
        details.upgrade = (object.int("prepaid_upgrade_star_count") ?? 0) > 0 ? object.int("prepaid_upgrade_star_count") : nil
        details.text = object.object("text")
        details.hidden = object.bool("is_private")
        details.saved = object.bool("is_saved")
        details.converted = object.bool("was_converted")
        details.upgraded = object.bool("was_upgraded")
        details.refunded = object.bool("was_refunded")
        details.canUpgrade = object.bool("can_be_upgraded")
        details.fromProfile = profile
        details.sender = sender
        details.receiver = receiver
        details.number = (object.int("unique_gift_number") ?? 0) > 0 ? object.int("unique_gift_number") : nil
        return details
    }

    /// The gift of a chat's message; false when it is not one.
    @discardableResult
    func openGift(message: HistoryMessage) -> Bool {
        if message.contentType == "messagePremiumGiftCode", let code = message.content?.string("code") {
            openGiftCode(code, sender: StarDeal.sender(message.content?.object("creator_id")) ?? (message.isOutgoing ? account.store.myId : message.chatId))
            return true
        }
        guard let content = message.content, let gift = content.object("gift") else { return false }
        let outgoing = message.isOutgoing, chat = message.chatId, date = Int64(message.date), me = account.store.myId ?? 0
        let sender = StarDeal.sender(content.object("sender_id")) ?? (outgoing ? me : chat)
        let receiver = StarDeal.sender(content.object("receiver_id")) ?? (outgoing ? chat : me)
        need([sender, receiver])
        switch content.type {
        case "messageGift":
            var deal = StarDeal(gift: gift, from: sender, to: receiver, date: date, paid: receiver != me)
            deal.isGift = true
            openDetails("starGift", deal, details(of: content, gift: gift, sender: sender, receiver: receiver, profile: false, date: date))
        case "messageUpgradedGift":
            openCollectible(gift, owner: StarDeal.sender(gift.object("owner_id")) ?? receiver, sender: sender, text: content.object("text"), saved: content.bool("is_saved"), held: HeldGift(raw: content, gift: gift, owner: StarDeal.sender(gift.object("owner_id")) ?? receiver))
        case "messageRefundedUpgradedGift":
            var deal = StarDeal(gift: gift, from: sender, to: receiver, date: date, paid: receiver != me)
            deal.refund = true
            openDetails("starGift", deal, details(of: content, gift: gift, sender: sender, receiver: receiver, profile: false, date: date))
        default: return false
        }
        return true
    }

    // MARK: - A collectible

    /// t.me/nft/<name>.
    func openCollectible(name: String) {
        account.client.send(TDObject("getUpgradedGift", ["name": name])) { [weak self] gift in
            guard let self else { return }
            guard gift.type == "upgradedGift" else { return self.modals.toast(self.strings("Alert.ButtonError.UnknownError", fallback: self.strings("UnknownError", fallback: "Not found"))) }
            self.openCollectible(gift, owner: StarDeal.sender(gift.object("owner_id")), sender: nil, text: nil, saved: nil)
        }
    }

    /// `held`: what the owner may do with it; `receiver`: who gets it when it is bought (the market opened for a gift).
    internal func openCollectible(_ gift: TDObject, owner: Int64?, sender: Int64?, text: TDObject?, saved: Bool?, held: HeldGift? = nil, receiver: Int64? = nil) {
        let original = gift.object("original_details")
        need([owner, sender, StarDeal.sender(gift.object("owner_id")), StarDeal.sender(original?.object("sender_id")), StarDeal.sender(original?.object("receiver_id"))].compactMap { $0 })
        emoji.register("starGiftNft:model", gift.object("model")?.object("sticker"), isGift: true)
        let modal = open("stars.gift.nft", libraries: ["starGiftNft", "giftCrafting"]) { [weak self] in self?.installCollectible($0, gift, owner: owner, sender: sender, text: text, saved: saved, held: held, receiver: receiver) }
        market?.look(at: gift, wanted: { [weak modal] in modal != nil }) { [weak self] in self?.setNeedsUpdate() }
    }

    internal func installCollectible(_ libraries: LoomLibraries, _ gift: TDObject, owner: Int64?, sender: Int64?, text: TDObject?, saved: Bool?, held: HeldGift? = nil, receiver: Int64? = nil) {
        let wearing = GiftWearing()
        source(libraries, "starGiftNft.state") { [weak self] _ in
            guard let self else { return .null }
            let state = self.collectible(gift, owner: owner, sender: sender, text: text, saved: saved, held: held)
            return wearing.isShown ? self.wearRecord(gift, over: state) : state
        }
        // The craft's own screen is never shown; its state only has to be there.
        libraries.implementSource("giftCrafting.state") { _, _, _ in {} }
        libraries.implement("starGiftNft.originalDetails") { _ in .null }
        action(libraries, "starGiftNft.trackMode") { _, _, _ in }
        action(libraries, "starGiftNft.dismiss") { me, args, call in
            if wearing.isShown { wearing.isShown = false; return me.setNeedsUpdate() }
            if let event = args.first?.asString { call.send(event, []) }
        }
        action(libraries, "starGiftNft.primary") { me, args, call in
            if wearing.isShown { return me.wear(held ?? HeldGift(raw: gift, gift: gift, owner: owner ?? 0), wearing) }
            if me.isBuyable(gift) { return me.act { $0.buy(gift, for: receiver) } }
            if let event = args.first?.asString { call.send(event, []) } }
        action(libraries, "starGiftNft.action") { me, args, _ in
            let id = args.first?.asString ?? ""
            if id == "makeOffer" { return me.act { $0.offer(gift) } }
            if id == "wear" {
                if me.isWorn(gift) { return me.wear(held ?? HeldGift(raw: gift, gift: gift, owner: owner ?? 0), wearing) }
                wearing.isShown = true
                return me.setNeedsUpdate()
            }
            if let held, held.isOwn {
                switch id {
                case "transfer": return me.act { $0.transfer(held) }
                case "sell", "editPrice": return me.act { $0.sell(held) }
                case "unlist": return me.act { $0.unlist(held) }
                case "toggleVisibility": return me.act { $0.toggleSaved(held) }
                default: break
                }
            }
            guard ["copyLink", "share"].contains(id), let link = me.link(gift) else { return me.notHere() }
            me.copy(link)
            me.modals.toast(me.strings("Context.Alert.Copied", fallback: "Copied"))
        }
        action(libraries, "starGiftNft.showModels") { me, args, _ in
            me.openTraits(regular: gift.int("regular_gift_id") ?? 0, title: gift.string("title") ?? "", unique: gift, section: ["symbols": .symbols, "backdrops": .backdrops][args.first?.asString ?? ""] ?? .models)
        }
        action(libraries, "starGiftNft.openValue") { me, _, _ in me.openValue(gift) }
        action(libraries, "starGiftNft.openSender") { me, _, _ in if let sender { DispatchQueue.main.async { me.openChat(sender) } } }
        action(libraries, "starGiftNft.openAuthorMenu") { me, _, _ in if let author = gift.int("publisher_chat_id"), author != 0 { DispatchQueue.main.async { me.openChat(author) } } }
        action(libraries, "starGiftNft.openTablePeer") { me, args, _ in
            let target = args.first?.asString ?? "", id = target == "owner" ? owner : Int64(target.dropFirst(5))
            if let id { DispatchQueue.main.async { me.openChat(id) } }
        }
        action(libraries, "starGiftNft.toggleProfileVisibility") { me, _, _ in if let held { me.act { $0.toggleSaved(held) } } }
        action(libraries, "starGiftNft.deleteOriginalInfo") { me, _, _ in if let held { me.act { $0.dropDetails(held) } } }
        action(libraries, "starGiftNft.openOnSale") { me, _, _ in
            if me.isBuyable(gift) { me.act { $0.buy(gift, for: receiver) } } else if let held { me.act { $0.sell(held) } }
        }
        refuse(libraries, "starGiftNft", ["toggleName", "openCraftAbout", "startCrafting"])
        refuse(libraries, "giftCrafting", ["dismiss", "info", "models", "chance", "craft"])
    }

    /// starGiftNft.state of a collectible someone looks at (the Mac's `quickLook`).
    internal func collectible(_ gift: TDObject, owner shown: Int64?, sender: Int64?, text: TDObject?, saved: Bool?, held: HeldGift? = nil) -> Value {
        let width = 340.0, look = GiftArt.Look(gift)
        let me = account.store.myId ?? 0, holder = StarDeal.sender(gift.object("owner_id")), owner = holder ?? (gift.string("owner_name")?.isEmpty == false || gift.string("owner_address")?.isEmpty == false ? nil : shown)
        let managed = held?.isOwn == true, listed = gift.object("resale_parameters") != nil
        let worn = isWorn(gift)
        let dark = (look?.center.lightness ?? 0) > 0.8
        let ink = dark ? "black" : "white"

        // The title, the line under it and what its giver wrote.
        let title = gift.string("title") ?? "", number = " #\(gift.int("number") ?? 0)"
        let titleSpans: [Value] = [.record(["text": .string(title), "size": .double(18), "weight": .string("medium"), "color": .string("white")]),
                                   .record(["text": .string(number), "size": .double((gift.int("number") ?? 0) < 1000 ? 20 : 18), "weight": .string("medium"), "color": .string("white@0.8")])]
        let titleSize = measure.shape("t", [TextPiece(title + number, .systemFont(ofSize: 18, weight: .medium), .black)], maxWidth: width - 40).size
        let crafted = gift.object("model")?.bool("is_crafted") == true
        let author = gift.int("publisher_chat_id").flatMap { $0 == 0 ? nil : $0 }
        var info = gift.object("model")?.string("name") ?? ""
        if let author { info = name(author) } else if crafted { info += strings("StarGift.Craft.Crafted", fallback: "") }
        var infoSpans = Value.null, message = Value.null, messageHeight = 0.0
        let words = text?.string("text") ?? ""
        if !words.isEmpty {
            if let sender {
                let name = name(sender), line = StarsFormat.fill(strings("Chat.Service.StarGift.From", fallback: "Gift from %@"), name)
                let head = line.range(of: name, options: .backwards).map { String(line[..<$0.lowerBound]) } ?? line
                infoSpans = .list([.record(["text": .string(head), "size": .double(13), "color": .string("white@0.8")]), .record(["text": .string(name), "size": .double(13), "weight": .string("medium"), "color": .string("white")])])
            }
            let size = measure.shape("g", [TextPiece(words, .systemFont(ofSize: 13), .black)], maxWidth: width - 80 - 26 - 26).size
            let bubble = (width: Double(size.width).rounded(.up) + 26, height: max(20, Double(size.height).rounded(.up) + 10))
            messageHeight = 4 + bubble.height + 10
            message = .record([
                "avatar": .string(sender.map { avatar($0, 20) } ?? ""), "spans": .list(CustomEmoji.spans(words, text?.objects("entities") ?? []).map(Self.white)), "textWidth": .double(Double(size.width).rounded(.up) + 1),
                "textHeight": .double(Double(size.height).rounded(.up)), "bubbleWidth": .double(bubble.width), "bubbleHeight": .double(bubble.height), "accessibility": .string(words),
            ])
        }

        // The owner's buttons.
        var actions: [Value] = []
        if owner == me || managed {
            let buttons = [("transfer", "Star.Nft.Transfer", "transfer")] + (owner == me ? [("wear", worn ? "Star.Nft.TakeOff" : "Star.Nft.Wear", "wear")] : []) + [listed ? ("unlist", "Star.Nft.Unlist", "unlist") : ("sell", "Star.Nft.Sell", "sell")]
            for (id, title, icon) in buttons where managed || id == "wear" {
                let title = strings(title, fallback: id)
                actions.append(.record(["id": .string(id), "icon": .string("starGiftNftIcon:\(icon):\(dark ? "dark" : "light")"), "label": .string(title), "useGlass": .bool(false), "fill": .string(ink + "@0.2"),
                                        "titleSpans": .list([.record(["text": .string(title), "size": .double(13), "color": .string(ink + "@0.8")])])]))
            }
        }
        var onSale = Value.null
        if let resale = gift.object("resale_parameters") {
            let star = "⭐️", price = resale.bool("gram_only") ? StarsFormat.decimal((resale.int("gram_cent_count") ?? 0) * 10_000_000) : StarsFormat.number(resale.int("star_count") ?? 0)
            let text = StarsFormat.fill(strings("Star.Nft.OnSaleFor", fallback: "On sale for %@"), star + price)
            let parts = text.components(separatedBy: star)
            func span(_ text: String) -> Value { .record(["text": .string(text), "size": .double(11), "color": .string("white")]) }
            let mark = Value.record(["text": .string("★"), "emoji": .string(resale.bool("gram_only") ? "starTx.ton" : "starTx.star"), "size": .double(13), "color": .string("white")])
            onSale = .record(["spans": .list([span(parts.first ?? ""), mark, span(parts.dropFirst().joined())]), "width": .double(ChatPaneLibrary.width(parts.joined(), .systemFont(ofSize: 11)) + 18), "height": .double(16), "top": .double(2),
                              "label": .string(text), "icon": .null])
        }
        let hasSale = gift.object("resale_parameters") != nil, stacks = hasSale && infoSpans.isTruthy
        let height = 30 + 100 + 20 + Double(titleSize.height).rounded(.up) + 5 + 20 + 10 + messageHeight + (stacks ? 26 : 0) + (actions.isEmpty ? 0 : 70)
        func item(_ id: String, _ key: String, _ icon: String) -> Value { .record(["id": .string(id), "title": .string(strings(key, fallback: id)), "icon": .string(icon)]) }
        let menu = [item("copyLink", "Modal.CopyLink", "menu_copy_link"), item("share", "Story.MyInput.Share", "menu_share")] + (managed ? [
            item("toggleVisibility", saved == true ? "Gift.View.Context.HideFromProfile" : "Gift.View.Context.ShowOnProfile", saved == true ? "menu_eye_slash" : "menu_eye"),
            item("transfer", "Gift.Transfer.Confirmation.TransferFree", "menu_replace")] + (listed ? [item("editPrice", "Star.Nft.Price.Edit", "menu_edit")] : []) : [])
            + (gift.bool("can_send_purchase_offer") && !managed ? [item("makeOffer", "StarGift.Nft.OfferToBuy", "menu_paid")] : [])

        let header: [String: Value] = [
            "height": .double(height), "titleSpans": .list(titleSpans), "titleHostSpans": .list([]), "titleWidth": .double(Double(titleSize.width)), "titleHeight": .double(Double(titleSize.height)), "infoText": .string(infoSpans.isTruthy ? "" : info),
            "infoSpans": infoSpans, "hasInfoLink": .bool(infoSpans.isTruthy), "hasAuthorMenu": .bool(author != nil && !infoSpans.isTruthy), "authorPillColor": .string(""), "hasVariants": .bool(false), "variantsSpans": .list([]), "hasOnSale": .bool(hasSale),
            "onSaleCaption": onSale, "onSalePillHeight": .double(20), "stacksOnSaleAboveInfo": .bool(stacks), "giftMessage": message, "giftMessageHeight": .double(messageHeight),
            "backdropKey": .string(art.backdrop(gift, .header, width: width, height: height, centerY: 96)), "modelKey": .string(gift.object("model")?.object("sticker") == nil ? "" : "starGiftNft:model"), "modelRev": .int(0), "avatarKey": .string(""),
            "wearTooltip": .string(""), "glassTint": .string(look?.center.hex ?? ""), "craftGlassTint": .string(look?.edge.hex ?? ""), "darkIcon": .bool(dark), "showCraftButton": .bool(false), "actions": .list(actions), "menuItems": .list(menu),
        ]
        return .record([
            "ready": .bool(true), "mode": .string("quickLook"), "converted": .bool(true), "acceptsOnchainGift": .bool(false), "isConfirmingOnchainSale": .bool(false), "fromManualShow": .bool(false), "nameEnabled": .bool(true),
            "hasToggle": .bool(false), "toggleHasComment": .bool(false), "analytics": .string("gifts.unique"), "okText": .string(isBuyable(gift) ? StarsFormat.fill(strings("Star.Nft.BuyFor", fallback: "Buy for %@"), resalePrice(gift)) : strings("Modal.OK", fallback: "OK")), "okHidden": .bool(false), "hasUniqueGift": .bool(true), "header": .record(header),
            "explorerLink": .string(TonExplorer.page(gift.string("gift_address") ?? "")), "showTopBlockchainInfo": .bool(false), "showBottomBlockchainInfo": .bool(gift.string("gift_address")?.isEmpty == false),
            "showProfileVisibility": .bool(managed && saved != nil), "profileSaved": .bool(saved ?? false), "table": attributes(gift, owner: owner, text: infoSpans.isTruthy || message.isTruthy ? nil : text, canDrop: managed && (held?.count("drop_original_details_star_count") ?? 0) > 0),
        ])
    }

    /// On sale here, and not by the user.
    private func isBuyable(_ gift: TDObject) -> Bool {
        guard let resale = gift.object("resale_parameters"), !resale.bool("is_fixed_on_chain"), StarDeal.sender(gift.object("owner_id")) != account.store.myId else { return false }
        return !resale.bool("can_be_managed")
    }
    private func resalePrice(_ gift: TDObject) -> String {
        let resale = gift.object("resale_parameters")
        return (resale?.bool("gram_only") == true ? PaymentPrice.grams(resale?.int("gram_cent_count") ?? 0) : .stars(resale?.int("star_count") ?? 0)).words(strings)
    }

    private static func white(_ span: Value) -> Value {
        guard case var .record(fields) = span else { return span }
        fields["color"] = .string("white")
        fields["size"] = .double(13)
        return .record(fields)
    }

    /// The collectible's table: owner, model, backdrop, symbol, availability, value and how it was first given.
    private func attributes(_ gift: TDObject, owner: Int64?, text: TDObject?, canDrop: Bool) -> Value {
        var rows: [Value] = [], labels: [String] = []
        func row(_ id: String, _ left: String, value: String = "", color: String = "text", spans: [Value]? = nil, lines: Int = 0, avatar: String = "", badge: Value = .null, canDelete: Bool = false) {
            if !left.isEmpty { labels.append(left) }
            rows.append(.record(["id": .string(id), "left": .string(left), "value": .string(value), "valueColor": .string(color), "spans": spans.map(Value.list) ?? .null, "maxLines": .int(lines), "leftAvatar": .string(avatar),
                                 "rightStatus": .string(""), "rightStatusWidth": .int(0), "badge": badge, "canDelete": .bool(canDelete), "minHeight": .int(40)]))
        }
        func link(_ text: String, _ target: String) -> Value { .record(["text": .string(text), "size": .double(13), "weight": .string("medium"), "color": .string("accent"), "link": .string(target)]) }
        func badge(_ text: String, _ color: RGBA?, _ action: String) -> Value {
            .record(["text": .string(text), "color": .string(color?.hex ?? "accent"), "bg": .string(color?.withAlpha(0.2).hex ?? "accent@0.2"), "action": .string(action)])
        }
        func short(_ address: String) -> String { address.count > 20 ? address.prefix(10) + "…" + address.suffix(10) : address }

        let ownerLabel = strings("Gift.Unique.Owner", fallback: "Owner")
        if let owner {
            row("owner", ownerLabel, spans: [link(name(owner), "owner")], lines: 1, avatar: avatar(owner, 20))
        } else if let address = gift.string("owner_address"), !address.isEmpty {
            let real = market?.owner(of: gift), shown = real?.address ?? address
            row("owner", ownerLabel, spans: [link(short(shown), TonExplorer.page(shown))] + (real.map { [$0.note] } ?? []), lines: 3)
        } else {
            let name = gift.string("owner_name") ?? ""
            row("owner", ownerLabel, value: name.isEmpty ? "—" : name, color: name.isEmpty ? "secondary" : "text", lines: 1)
        }
        for (part, label, action) in [("model", "Gift.Unique.Model", "models"), ("backdrop", "Gift.Unique.Backdrop", "backdrops"), ("symbol", "Gift.Unique.Symbol", "symbols")] {
            guard let attribute = gift.object(part) else { continue }
            let rarity = GiftRarity(attribute.object("rarity"))
            row(part, strings(label, fallback: part), value: attribute.string("name") ?? "", spans: market?.floor(part, of: gift), badge: badge(rarity.text(strings), rarity.color, action))
        }
        row("availability", strings("Star.Transaction.Availability", fallback: "Availability"), value: StarsFormat.fill(strings("Star.Transaction.GiftUpgrade.Issued", fallback: "%1$@/%2$@ issued"),
                                                                                                                        StarsFormat.number(gift.int("total_upgraded_count") ?? 0), StarsFormat.number(gift.int("max_upgraded_count") ?? 0)))
        // As on the Mac, the markets' estimate takes the place of Telegram's.
        let prices = market?.rows(for: gift) ?? []
        for price in prices { row(price.id, price.left, spans: price.spans) }
        if !prices.contains(where: { $0.id == "alkuMarketValue" }), let amount = gift.int("value_amount"), amount > 0 {
            row("value", strings("StarGift.Value.Row.Label", fallback: "Value"), value: "~" + ServiceText.money(amount, gift.string("value_currency") ?? "USD"), badge: badge(strings("StarGift.Value.Row.Badge", fallback: "learn more"), nil, "value"))
        }
        if let original = gift.object("original_details") {
            let sender = StarDeal.sender(original.object("sender_id")), receiver = StarDeal.sender(original.object("receiver_id"))
            let comment = original.object("text")?.string("text") ?? "", date = StarsFormat.mediumDate(original.int("date") ?? 0)
            let format = strings("Gift.Unique.OriginalInfo" + (sender == nil ? "" : "Sender") + (comment.isEmpty ? "" : "WithText"), fallback: "%1$@ %2$@")
            // The names and the comment go in by their marks, so that they become links and keep their emoji.
            let line = StarsFormat.fill(format, values: (sender == nil ? [] : ["\u{1}s\u{1}"]) + ["\u{1}r\u{1}", date] + (comment.isEmpty ? [] : ["\u{1}t\u{1}"]))
            let spans = line.components(separatedBy: "\u{1}").flatMap { part -> [Value] in
                switch part {
                case "": return []
                case "s": return [link(name(sender), "peer:\(sender ?? 0)")]
                case "r": return [link(name(receiver), "peer:\(receiver ?? 0)")]
                case "t": return CustomEmoji.spans(comment, original.object("text")?.objects("entities") ?? [])
                default: return [.record(["text": .string(part), "size": .double(13)])]
                }
            }
            row("originalInfo", "", spans: spans, canDelete: canDrop)
        }
        if let text, let words = text.string("text"), !words.isEmpty { row("giftText", "", spans: CustomEmoji.spans(words, text.objects("entities"))) }
        let left = labels.map { ChatPaneLibrary.width($0, .systemFont(ofSize: 13)) }.max() ?? 60
        return .record(["leftWidth": .double(min(left.rounded(.up) + 20, 340 / 1.5 - 40)), "rows": .list(rows)])
    }

    // MARK: Its value

    internal func openValue(_ gift: TDObject) {
        account.client.send(TDObject("getUpgradedGiftValueInfo", ["name": gift.string("name") ?? ""])) { [weak self] info in
            guard let self else { return }
            guard info.type == "upgradedGiftValueInfo" else { return self.modals.toast(info.string("message") ?? "") }
            self.open("stars.nft_value", libraries: ["starGiftNftValue"]) { [weak self] in self?.installValue($0, gift, info) }
        }
    }

    internal func installValue(_ libraries: LoomLibraries, _ gift: TDObject, _ info: TDObject) {
        func date(_ name: String) -> Value { (info.int(name) ?? 0) > 0 ? .string(StarsFormat.mediumDate(info.int(name) ?? 0)) : .null }
        func amount(_ name: String) -> Value { (info.int(name) ?? 0) > 0 ? .number(info.int(name)) : .null }
        func count(_ name: String) -> Value { (info.int(name) ?? 0) > 0 ? .number(info.int(name)) : .null }
        let sticker = gift.object("model")?.object("sticker")
        source(libraries, "starGiftNftValue.state") { _ in
            .record([
                "ready": .bool(true), "title": .string(gift.string("title") ?? ""), "number": .number(gift.int("number")), "valueIsAverage": .bool(info.bool("is_value_average")), "isLastSaleOnFragment": .bool(info.bool("is_last_sale_on_fragment")),
                "value": .number(info.int("value") ?? 0), "currency": .string(info.string("currency") ?? "USD"), "initialSaleDate": .string(StarsFormat.mediumDate(info.int("initial_sale_date") ?? 0)), "initialSaleStars": .number(info.int("initial_sale_star_count") ?? 0),
                "initialSalePrice": .number(info.int("initial_sale_price") ?? 0), "lastSaleDate": date("last_sale_date"), "lastSalePrice": amount("last_sale_price"), "floorPrice": amount("min_price"), "averagePrice": amount("average_sale_price"),
                "listedCount": count("telegram_listed_gift_count"), "fragmentListedCount": count("fragment_listed_gift_count"), "fragmentListedUrl": .text(info.string("fragment_url").flatMap { $0.isEmpty ? nil : $0 }),
                "baseSticker": .string("starGiftNft:model"), "modelSticker": sticker == nil ? .null : .string("starGiftNft:model"), "restrictGiftResaleToStars": .bool(false),
            ])
        }
        libraries.implement("starGiftNftValue.measureLabel") { args in .double(ChatPaneLibrary.width(args.first?.text ?? "", .systemFont(ofSize: 13))) }
        action(libraries, "starGiftNftValue.openMarketplace") { me, _, _ in me.act { $0.openMarket(regular: gift.int("regular_gift_id") ?? 0, title: gift.string("title") ?? "", for: nil) } }
    }

    // MARK: - The catalogue

    /// The gifts one can give, to look at: for oneself (Settings) or for someone.
    func openCatalogue(for peer: Int64? = nil) {
        let peer = peer ?? account.store.myId ?? 0
        need([peer])
        if catalogue == nil, !catalogueLoading {
            catalogueLoading = true
            account.client.send(TDObject("getAvailableGifts")) { [weak self] result in
                self?.catalogueLoading = false
                self?.catalogue = result.objects("gifts")
                self?.setNeedsUpdate()
            }
            account.client.send(TDObject("getPremiumGiftPaymentOptions")) { [weak self] result in
                self?.premiumGifts = result.objects("options")
                self?.setNeedsUpdate()
            }
        }
        open("stars.gifting", state: ["selfGift": .bool(peer == account.store.myId)], width: 400, libraries: ["gifting", "account"]) { [weak self] in self?.installCatalogue($0, peer) }
    }

    internal func installCatalogue(_ libraries: LoomLibraries, _ peer: Int64) {
        source(libraries, "gifting.catalog") { [weak self] _ in self?.catalogueRecord(peer) ?? .null }
        source(libraries, "account.isPremium") { [weak self] _ in .bool(self?.isPremium ?? false) }
        libraries.implement("gifting.intro") { args in
            .list(StarsFormat.markdown((args.first?.asString ?? "").replacingOccurrences(of: Self.nameMarker, with: args.dropFirst().first?.asString ?? ""), weight: "regular"))
        }
        action(libraries, "gifting.checkLock") { me, args, call in
            guard let id = args.first?.asString else { return }
            let locked = (me.catalogueGift(id)?.object("gift")?.int("next_send_date") ?? 0) > me.now()
            call.send("lockChecked", [.string(id), .string(locked ? "locked" : "available")])
        }
        action(libraries, "gifting.open") { me, args, _ in
            let kind = args.first?.asString ?? "", id = args.dropFirst().first?.asString ?? ""
            if kind == "stars" { me.openPage(); return }
            if kind == "premiumGift" {
                if let option = me.premiumGifts.first(where: { "p\($0.int("month_count") ?? 0)" == id }) { me.act { $0.send(premium: option, to: peer) } }
                return
            }
            guard let item = me.catalogueGift(id), let gift = item.object("gift") else { return }
            switch kind {
            case "marketplace": return me.act { $0.openMarket(item, for: peer) }
            case "preview", "locked": return me.act { $0.send(gift: item, to: peer) }
            case "limitedPremium": return me.openPremium()
            case "unavailable": break // the Mac's page of a gift that is sold out
            default: return me.notHere()
            }
            me.openDetails("unavailableGift", StarDeal(gift: gift, from: nil, to: nil, date: gift.int("last_send_date") ?? 0, paid: true))
        }
        refuse(libraries, "gifting", ["lookupAuction", "continueAuction", "transfer", "confirmTransfer", "confirmRecipient"])
        installAccount(libraries)
    }

    /// `account`, of which these pages only ask whether there is Premium.
    internal func installAccount(_ libraries: LoomLibraries) {
        for name in ["logout", "add", "setPersonalChannel"] { action(libraries, "account." + name) { _, _, _ in } }
    }

    internal var isPremium: Bool { account.store.options["is_premium"] as? Bool ?? account.store.users[account.store.myId ?? 0]?.raw.bool("is_premium") ?? false }

    private func catalogueGift(_ key: String) -> TDObject? { catalogue?.first { "g" + ($0.object("gift")?.string("id") ?? "") == key } }

    internal func catalogueRecord(_ peer: Int64) -> Value {
        guard let catalogue else { return .record(["ready": .bool(false)]) }
        let dark = palette().isDark
        let tiles = catalogue.map { item -> (record: Value, resale: Bool) in
            let gift = item.object("gift") ?? TDObject("gift"), limits = gift.object("overall_limits"), own = gift.object("user_limits")
            let soldOut = limits != nil && limits?.int("remaining_count") == 0, resale = soldOut && (item.int("resale_count") ?? 0) > 0
            let auction = gift.object("auction_info") != nil && !soldOut, premium = gift.bool("is_premium") && !soldOut
            var ribbon: (String, [RGBA])?
            let orange = GiftArt.ribbonColors("orange", dark: dark)
            if auction { ribbon = (strings("StarGift.Badge.Auction", fallback: "auction"), orange) }
            else if premium { ribbon = (own.flatMap { $0.int("remaining_count") }.map { StarsFormat.fill(strings("Gifting.StarGift.Badge.Remaining_other", fallback: "%d left"), "\($0)") } ?? strings("Premium.Limit.Premium", fallback: "premium"), orange) }
            else if resale { ribbon = (strings("Gift.Resale", fallback: "resale"), GiftArt.ribbonColors("green", dark: dark)) }
            else if soldOut { ribbon = (strings("Gift.SoldOut", fallback: "sold out"), GiftArt.ribbonColors("red", dark: dark)) }
            else if limits != nil { ribbon = (strings("Star.Gift.Limited", fallback: "limited"), GiftArt.ribbonColors(Self.blue, dark: dark)) }
            let key = "g" + (gift.string("id") ?? "")
            var fields = card(key: key, gift: gift, sticker: gift.object("sticker"), catalog: true, ribbon: ribbon, price: pill(stars: resale ? item.int("min_resale_star_count") ?? 0 : gift.int("star_count") ?? 0, key: key),
                              border: auction || premium ? orange[0].hex : "", height: 154)
            fields.merge(["limited": .bool(limits != nil), "resale": .bool(resale), "unavailable": .bool(soldOut), "premiumOnly": .bool(premium), "auction": .bool(auction), "limitReached": .bool(own?.int("remaining_count") == 0),
                          "limit": .number(own?.int("total_count") ?? 0), "locked": .bool((gift.int("next_send_date") ?? 0) > now())]) { $1 }
            return (.record(fields), resale)
        }
        return .record([
            "ready": .bool(true), "peerName": .string(name(peer)), "avatar": .string(avatar(peer, 100)), "markdownName": .string(name(peer)), "user": .bool(peer > 0), "channel": .bool(isChannel(peer)), "rejectsAll": .bool(false),
            "noPremium": .bool(peer == account.store.myId), "noUnique": .bool(true), "balance": stars.nanos.map { .int(Int($0 / 1_000_000_000)) } ?? .null, "gifts": .list(tiles.map(\.record)), "resale": .list(tiles.filter(\.resale).map(\.record)),
            "collectibles": .list([]), "products": .list(premiumGifts.sorted { ($0.int("month_count") ?? 0) < ($1.int("month_count") ?? 0) }.map(premiumCard)), "introMarker": .string(Self.nameMarker),
        ])
    }

    /// Premium for some months as a gift.
    private func premiumCard(_ option: TDObject) -> Value {
        let months = option.int("month_count") ?? 0, stars = option.int("star_count") ?? 0, discount = option.int("discount_percentage") ?? 0
        var fields = card(key: "p\(months)", gift: nil, sticker: option.object("sticker"), catalog: true, ribbon: discount > 0 ? ("-\(discount)%", GiftArt.ribbonColors("purple", dark: palette().isDark)) : nil,
                          price: pill(ServiceText.money(option.int("amount") ?? 0, option.string("currency") ?? "USD")), paid: true, height: stars > 0 ? 201 : 178)
        fields["payment"] = .bool(true)
        fields["text"] = .list([.record(["text": .string(strings.plural("Timer.Months", Int(months))), "size": .double(13), "weight": .string("medium")]),
                                .record(["text": .string("\n" + strings("Gifting.Premium.Label", fallback: "Premium")), "size": .double(11)])])
        if stars > 0 {
            let gold = "#FFAC04", parts = StarsFormat.fill(strings("Gift.Premium.PayOrStars", fallback: "or %@"), "★ " + StarsFormat.number(stars)).components(separatedBy: "★")
            func span(_ text: String) -> Value { .record(["text": .string(text), "size": .double(11), "color": .string(gold)]) }
            fields["starsLine"] = .list([span(parts.first ?? ""), .record(["text": .string("★"), "emoji": .string("starTx.star"), "size": .double(12)]), span(parts.dropFirst().joined())])
        }
        return .record(fields)
    }
}

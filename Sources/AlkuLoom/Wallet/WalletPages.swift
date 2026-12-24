import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// The wallet's windows over its home page: a transaction, an NFT, the stake, the address to receive at, what a Gram is.
extension WalletLibrary {
    /// Opens a document with the wallet's pictures behind its Media.
    @discardableResult
    private func page(_ document: String, state: [String: Value] = [:], libraries: [String], meta: [String: Value] = [:], width: CGFloat? = nil, _ implement: @escaping (LoomLibraries) -> Void) -> Modal? {
        let modal = stars.open(document, state: state, width: width, libraries: libraries, meta: meta, implement: implement)
        let layers = modal?.view.hostedLayers
        modal?.view.hostedLayers = { [weak self] element in self?.layer(element.style.image) ?? layers?(element) }
        _ = modal?.view.handle("willAppear")
        modal?.view.onScroll = nil
        return modal
    }

    /// `wallet`: links and the facts about a Gram.
    func installWallet(_ libraries: LoomLibraries) {
        action(libraries, "wallet.openUrl") { me, args, _ in if let url = args.first?.asString, !url.isEmpty { me.stars.openURL(TonExplorer.replaced(url)) } }
        stars.source(libraries, "wallet.infoFacts") { [weak self] _ in
            guard let self else { return .null }
            let price = self.rate.map { WalletMoney.fiat($0, "") } ?? ""
            return .record(["unitsPerGram": self.rate == nil ? .null : .int(1), "formattedAmount": .string(price), "currencySymbol": .string(WalletMoney.symbol(self.currency)), "freeTransfers": .int(self.freeTransfers)])
        }
    }

    func installStaking(_ libraries: LoomLibraries) {
        stars.source(libraries, "walletStaking.state") { [weak self] _ in self?.stakingState() ?? .null }
        action(libraries, "walletStaking.refresh") { me, _, _ in me.loadStake() }
        func nanos(_ value: Value?) -> Int64? { value.flatMap { $0.isNull ? nil : $0.asInt.map(Int64.init) ?? $0.asDouble.flatMap { Int64(exactly: $0.rounded()) } } }
        libraries.implement("walletStaking.formatAmount") { args in
            nanos(args.first).map { .string(WalletMoney.text($0, digits: args.count > 1 ? args[1].asInt : 2)) } ?? .string("")
        }
        func fiat(_ args: [Value], _ format: (Int64, Decimal, String) -> String) -> Value {
            guard args.count > 2, let amount = nanos(args[0]), let rate = args[1].asString.flatMap({ Decimal(string: $0) }) else { return .null }
            return .string(format(amount, rate, args[2].text))
        }
        libraries.implement("walletStaking.formatFiat") { fiat($0) { WalletMoney.fiat($0, $1, $2) } }
        libraries.implement("walletStaking.formatFeeFiat") { fiat($0) { WalletMoney.fine($0, $1, $2) } }
    }

    /// For shots: a window by its name, a transaction by its id, the n-th NFT.
    public func show(page: String?, deal: String?, nft: Int?) {
        if let deal { openDeal(deal) }
        if let nft, nfts.indices.contains(nft) { openNft(nfts[nft].address) }
        switch page {
        case "receive": openReceive()
        case "staking": openStaking(mode: "position", amount: .null, closes: .null)
        case "info": openInfo()
        default: break
        }
    }

    // MARK: - What a Gram is

    func openInfo(gram: Bool = false) {
        page("wallet.info", state: ["mode": .string(gram ? "gram" : "wallet")], libraries: ["wallet"]) { [weak self] in self?.installWallet($0) }
    }

    // MARK: - Receiving

    @discardableResult
    func openReceive() -> Modal? {
        guard !address.isEmpty else { return nil }
        return page("wallet.receive", state: ["address": .string(address), "isOwnWallet": .bool(true)], libraries: ["walletReceive"]) { [weak self] libraries in
            // The names say what to draw; the code and the ring are made from the address in them.
            libraries.implement("walletReceive.registerArtwork") { $0.first ?? .null }
            self?.action(libraries, "walletReceive.copy") { me, args, _ in me.stars.copy(args.first?.asString ?? "") }
        }.map { modal in
            let layers = modal.view.hostedLayers
            modal.view.hostedLayers = { [weak self] element in
                let name = element.style.image
                if name.hasPrefix("walletReceive:ring:") { return self?.art.layer { [weak self] _, _, scale in self?.art.ring(String(name.dropFirst(19)), scale) } }
                // The code has its Gram in the picture.
                if name.hasPrefix("walletReceive:") { return TopicIcons.Picture(nil) }
                return layers?(element)
            }
            return modal
        }
    }

    // MARK: - The stake

    @discardableResult
    func openStaking(mode: String, amount: Value, closes: Value) -> Modal? {
        guard stake != nil else { return nil }
        return page("wallet.staking", state: ["mode": .string(mode), "amount": amount, "closesAt": closes], libraries: ["time", "walletAmount", "walletDetails", "walletStaking"]) { [weak self] in
            self?.installStaking($0)
            self?.installMeasures($0)
        }
    }

    // MARK: - A transaction

    @discardableResult
    func openDeal(_ id: String) -> Modal? {
        guard let deal = deal(id) else { return nil }
        let wide = deal.nft != nil
        heroes += 1
        let hero = heroes
        if let nft = deal.nft {
            art.hero(hero, nft)
            stars.emoji.register("walletHero.model", nft.gift?.object("model")?.object("sticker"), isGift: true)
        }
        let meta: [String: Value] = wide ? ["header": .bool(false), "modalBackground": .string("background")] : [:]
        return page("wallet.transaction", libraries: ["time", "wallet", "walletAmount", "walletDetails", "walletHero", "walletIntro", "walletTransaction", "walletStaking"], meta: meta, width: wide ? 400 : 360) { [weak self] libraries in
            guard let self else { return }
            self.installWallet(libraries)
            self.installStaking(libraries)
            self.installMeasures(libraries)
            self.stars.source(libraries, "walletTransaction.state") { [weak self] _ in self?.dealRecord(self?.deal(id) ?? deal) ?? .null }
            self.stars.source(libraries, "walletHero.artwork") { [weak self] _ in self?.heroArt(deal.nft, hero) ?? .null }
            self.installHero(libraries)
            // The Mac rolls the digits in; here the window is still.
            libraries.implementSource("walletIntro.state") { _, _, emit in emit(.record(["phase": .string(""), "at": .int(0), "pace": .int(1)])); return {} }
            for name in ["walletIntro.begin", "walletHero.replay", "walletTransaction.onAppear"] { libraries.implementAction(name) { _, call in call.reply() } }
            self.action(libraries, "walletTransaction.copyAddress") { me, args, _ in me.copyAddress(args.first?.asString ?? "") }
            self.action(libraries, "walletTransaction.openChat") { me, args, _ in if let id = StarsLibrary.id(args.first) { me.later { $0.stars.openChat(id) } } }
            self.action(libraries, "walletTransaction.showWhatsGram") { me, _, _ in me.later { $0.openInfo(gram: true) } }
            self.action(libraries, "walletTransaction.showFeeInfo") { me, _, _ in me.later { $0.showFee(deal) } }
            // It takes the wallet's key, which is not here.
            self.action(libraries, "walletTransaction.decryptComment") { me, _, _ in
                me.stars.modals.toast(alkuL("Комментарий зашифрован ключом кошелька. Прочитать его можно в AlkuGram на другом устройстве.", "The comment is encrypted with the wallet’s key. Read it in AlkuGram on another device."))
            }
        }
    }

    private func copyAddress(_ address: String) {
        guard !address.isEmpty else { return }
        stars.copy(address)
        stars.modals.toast(strings("Wallet.Format.AddressCopied"))
    }

    private func showFee(_ deal: WalletDeal) {
        let key = "Wallet.TransactionController."
        let fee = deal.fee > 0 ? " (" + WalletMoney.text(deal.fee, digits: 5) + " GRAM)" : ""
        let limit = freeTransfers > 0 ? strings(key + "NetworkFeeGasless_other").replacingOccurrences(of: "%1$d", with: String(freeTransfers)).replacingOccurrences(of: "%d", with: String(freeTransfers)) : "."
        stars.modals.info(title: strings(key + "NetworkFeesTitle"), text: strings(key + "NetworkFeeInfo") + fee + limit)
    }

    /// The page of a transaction; a failed one has none.
    private func explorer(_ hash: String) -> String {
        guard !hash.isEmpty else { return "" }
        return "https://gram.org/tx/" + (hash.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
    }

    /// giftOperationTitle's record.
    private func operation(_ action: WalletDeal.Action) -> Value {
        var fields: [String: Value] = [:]
        switch action {
        case .bought: fields["kind"] = .string("purchased")
        case .sold: fields["kind"] = .string("sold")
        case .delisted: fields["kind"] = .string("delisted")
        case let .priced(old, new): fields = ["kind": .string("price"), "old": .text(old.map { WalletMoney.text($0, digits: nil) }), "new": .string(WalletMoney.text(new, digits: nil))]
        case .offerSent: fields["kind"] = .string("offerSent")
        case .offerAccepted: fields["kind"] = .string("offerAccepted")
        case .offerCancelled: fields["kind"] = .string("offerCancelled")
        case .offerDeclined: fields["kind"] = .string("offerDeclined")
        case .offerExpired: fields["kind"] = .string("offerExpired")
        }
        return .record(fields)
    }

    /// WalletTransactionLoomLibrary.record.
    func dealRecord(_ deal: WalletDeal) -> Value {
        let nft = deal.nft, action = deal.action, isTrade = action == .bought || action == .sold
        let showsAmount = !deal.isKeyChange && deal.staking != .request && (deal.offer != nil || (action == nil ? nft == nil : isTrade && deal.amount != 0))
        let way = deal.action != nil && deal.amount == 0 ? WalletDeal.Way.unknown : deal.way
        let wayName = way == .incoming ? "incoming" : way == .outgoing ? "outgoing" : "unknown"

        var hero = Value.null
        if !deal.isKeyChange, let nft {
            let page = nft.collectionPage
            hero = .record([
                "name": .string(nft.name), "appearanceRevision": .int(0), "gift": .bool(nft.gift != nil), "collectionName": .string(nft.kind == .other ? nft.collection : ""),
                "operation": deal.isTelegramGift && deal.ownProfile ? .record(["kind": .string(deal.way == .incoming ? "fromProfile" : "toProfile")]) : action.map(operation) ?? .null,
                "description": .string(nft.about), "pill": .bool(false), "close": .bool(true), "subtitleTap": .bool(!page.isEmpty), "collectionUrl": .string(page),
            ])
        }
        let hasComment = !deal.comment.isEmpty || deal.isEncrypted
        return .record([
            "ready": .bool(true), "isPreview": .bool(false), "isTerminal": .bool(false), "usesGiftReceipt": .bool(false), "usesCollectibleModalHeader": .bool(nft != nil), "isKeyChange": .bool(deal.isKeyChange),
            "headerOperation": nft == nil ? action.map(operation) ?? .null : .null, "modalBackground": .string(nft != nil ? "background" : "card"), "contentWidth": .int(nft != nil ? 400 : 360),
            "showsTopGap": .bool(nft == nil), "topGapHeight": .int(showsAmount ? 8 : 20), "heroCollectible": hero, "showsAmount": .bool(showsAmount),
            "amount": showsAmount ? .record(["fields": .record(["amount": .string(String(deal.amount.magnitude)), "direction": .string(wayName), "currency": .string("ton"), "fiat": .text(fiat(deal.amount)), "appearanceRevision": .int(0),
                                                              "pending": .bool(false), "failed": .bool(deal.isFailed), "showsHero": .bool(true)])]) : .null,
            "commentBubble": hasComment && !deal.isTelegramGift ? .record(["text": .string(deal.isEncrypted ? "" : deal.comment), "incoming": .bool(way == .incoming), "isSpoiler": .bool(deal.isEncrypted), "isDecrypting": .bool(false), "longLayout": .null]) : .null,
            "detailsGapHeight": .int(isTrade ? 4 : 16), "detailsRows": .list(details(deal, way)), "showsCommentInput": .bool(false), "hasCollectible": .bool(nft != nil), "comment": .string(""), "encryptComment": .bool(false), "lockEnabled": .bool(false),
            "footerGapHeight": .int(3), "showsWhatsGramLink": .bool(true), "explorerUrl": .string(explorer(deal.hash)), "showsWhatIsGramMenu": .bool(nft == nil), "previewAmount": .null, "primaryButtonEnabled": .bool(true), "openWalletOnFinish": .bool(false),
            "stakingAction": deal.staking == .deposit || deal.staking == .withdrawal ? .int(deal.staking!.rawValue) : .null, "stakingAmount": .string(String(deal.amount.magnitude)), "stakingFee": .int(Int(deal.fee)),
            "stakingFiatRate": .text(rate.map { "\($0)" }), "stakingFiatCurrency": .string(WalletMoney.symbol(currency)),
        ])
    }

    private func details(_ deal: WalletDeal, _ way: WalletDeal.Way) -> [Value] {
        var rows: [Value] = []
        func add(_ id: String, role: String = "", kind: String = "", _ value: String, address: Bool = false, icon: Bool = false, secondary: String = "", chat: Int64? = nil, action: String = "") {
            rows.append(.record([
                "id": .string(id), "role": .string(role), "valueKind": .string(kind), "value": .string(value), "address": .bool(address), "tap": .bool(address || chat != nil), "icon": .string(icon ? "icon.walletTransactionGram" : ""),
                "secondary": .string(secondary), "valueColor": .string(chat != nil ? "accent" : "text"), "clickKind": .string(address ? "copy" : chat != nil ? "chat" : ""), "clickArg": .string(address ? value : chat.map(String.init) ?? ""),
                "action": .string(action), "actionKind": .string(action.isEmpty ? "" : "feeInfo"), "actionPeerId": .string(""), "actionAddress": .string(""), "loading": .bool(false),
            ]))
        }
        func full(_ nanos: Int64) -> String { WalletMoney.text(nanos, digits: nil) }
        func friendly(_ address: String) -> String { TonAddress.friendly(address) ?? address }
        let peer = friendly(deal.address)
        if let offer = deal.offer {
            for (id, amount) in [("offer_price", offer.price), ("offer_funded", offer.funded), ("offer_service_fee", offer.fee), ("offer_refund", offer.refund), ("offer_fine", offer.fine)] { if let amount { add(id, full(amount), icon: true) } }
            if let expires = offer.expires { add("offer_expires", StarsFormat.fullDate(expires)) }
            let role: String = { if case let .offerAccepted(buyer) = deal.action { return buyer ? "seller" : "buyer" } else { return deal.action == .offerSent ? "recipient" : "seller" } }()
            if !offer.counterparty.isEmpty { add("offer_counterparty", role: role, friendly(offer.counterparty), address: true) }
            if !offer.address.isEmpty { add("offer_address", friendly(offer.address), address: true) }
        } else if case let .priced(old, new) = deal.action {
            if let old { add("old_price", full(old), icon: true) }
            add("new_price", role: old == nil ? "price" : "newPrice", full(new), icon: true)
        } else if deal.action == nil, !deal.isKeyChange {
            let role = way == .incoming ? "sender" : "recipient"
            if let user = deal.user { add("counterparty", role: role, stars.name(user).nonEmpty ?? text("TelegramUser"), chat: user) } else if deal.isTelegramGift, deal.ownProfile, let me = account.store.myId {
                add("counterparty", role: role, stars.name(me), chat: me)
            } else if deal.isTelegramGift { add("counterparty", role: role, kind: "telegram", "") } else if let name = (deal.provider ?? deal.domain).nonEmpty { add("counterparty", role: role, name) } else if !peer.isEmpty {
                add("counterparty", role: role, peer, address: true)
            } else { add("counterparty", role: role, kind: "unknown", "") }
            if deal.user != nil || deal.provider != nil || !deal.domain.isEmpty, !peer.isEmpty { add("address", role: "address", peer, address: true) }
        }
        let feeRole = deal.action != nil ? "networkFee" : "fee"
        if deal.gasless { add("fee", role: feeRole, kind: "free", "", icon: true, action: "?") } else if deal.fee > 0 {
            add("fee", role: feeRole, WalletMoney.text(deal.fee, digits: deal.action != nil ? nil : 5), icon: true, secondary: rate.map { "~ " + WalletMoney.fine(deal.fee, $0, WalletMoney.symbol(currency)) } ?? "")
        }
        if deal.action != nil, deal.offer == nil {
            if peer.isEmpty { add("gift_counterparty", role: deal.action == .sold ? "buyer" : "seller", "—") } else { add("gift_counterparty", role: deal.action == .sold ? "buyer" : "seller", peer, address: true) }
        }
        add("date", StarsFormat.fullDate(deal.date))
        return rows
    }

    // MARK: - The NFT at the top

    private func heroArt(_ nft: WalletNft?, _ number: Int) -> Value {
        guard let nft else { return .null }
        let gift = nft.gift != nil, sticker = nft.gift?.object("model")?.object("sticker") != nil, look = GiftArt.Look(nft.gift), here = art.has(nft)
        return .record([
            // A number for every state of the pictures: the images are kept by their names.
            "rev": .int(number), "gift": .bool(gift), "styled": .bool(look != nil), "hasArt": .bool(gift && !sticker && here), "hasModel": .bool(sticker), "hasPhoto": .bool(!gift && here), "hasLottie": .bool(false),
            "tint": .text(look?.edge.hex), "pill": .text(look?.edge.hex), "actionTint": .text(look?.edge.hex),
        ])
    }

    /// "Loom Shuttle #2048" → the name and " #2048".
    static func serial(_ name: String) -> (prefix: String, suffix: String, number: Int?) {
        let digits = name.reversed().prefix { $0.isASCII && $0.isNumber }.count
        guard digits > 0, digits < 12, let hash = name.dropLast(digits).last, hash == "#" else { return (name, "", nil) }
        let suffix = String(name.suffix(digits + 1)), prefix = String(name.dropLast(digits + 1))
        return prefix.hasSuffix(" ") ? (String(prefix.dropLast()), " " + suffix, Int(name.suffix(digits))) : (prefix, suffix, Int(name.suffix(digits)))
    }

    private func size(_ text: String, _ size: CGFloat, _ weight: LoomShapedFont.Weight = .regular, width: Double) -> (width: Double, height: Double) {
        guard !text.isEmpty else { return (0, 0) }
        let shaped = stars.measure.shape("wallet", [TextPiece(text, .systemFont(ofSize: size, weight: weight), .black)], maxWidth: CGFloat(max(20, width)))
        return (Double(shaped.size.width.rounded(.up)), Double(shaped.size.height.rounded(.up)))
    }

    private func installHero(_ libraries: LoomLibraries) {
        libraries.implement("walletHero.titleParts") { args in
            let parts = Self.serial(args.first?.asString ?? "")
            return .record(["prefix": .string(parts.prefix), "suffix": .string(parts.suffix), "number": .number(parts.number.map(Int64.init))])
        }
        libraries.implement("walletHero.textMetrics") { [weak self] args in
            guard let self, case let .record(words)? = args.first, args.count > 1, let width = args[1].asDouble else { return .null }
            let subtitle = words["subtitle"]?.asString ?? "", points = words["subtitleSize"]?.asDouble ?? 13
            let title = self.size(words["name"]?.asString ?? "", 20, .medium, width: width), under = self.size(subtitle, CGFloat(points), width: width)
            let next = self.stars.art.image("icon.walletCollectible.generalNext")
            return .record([
                "scale": .int(1), "titleHeight": .double(title.height), "subtitleTextHeight": .double(under.height), "descriptionHeight": .double(self.size(words["description"]?.asString ?? "", 13, width: width).height),
                "subtitleWidth": subtitle.isEmpty ? .null : .double(min(under.width + 1, width)), "chevronWidth": .double(next.map { Double($0.width) } ?? 7), "chevronHeight": .double(next.map { Double($0.height) } ?? 11),
            ])
        }
    }

    // MARK: - walletAmount and walletDetails

    /// The measures the Mac takes with its own text system.
    func installMeasures(_ libraries: LoomLibraries) {
        libraries.implement("walletAmount.hero") { [weak self] in self?.amountHero($0) ?? .null }
        libraries.implement("walletDetails.table") { [weak self] in self?.table($0) ?? .null }
        libraries.implement("walletDetails.scrambleIntro") { _ in .record(["phase": .string(""), "tick": .int(0), "reveal": .int(0)]) }
        libraries.implement("walletDetails.scramble") { $0.first ?? .null }
    }

    /// WalletAmountHeroLoom.hero.
    func amountHero(_ args: [Value]) -> Value {
        guard args.count > 1, case let .record(fields) = args[0], let width = args[1].asDouble else { return .null }
        let labels = args.count > 2 ? (args[2].asList ?? []).map(\.text) : []
        let nanos = Int64((fields["amount"]?.text ?? "0").filter(\.isNumber)) ?? 0
        let way = fields["direction"]?.text ?? "unknown", failed = fields["failed"]?.isTruthy == true, hero = fields["showsHero"]?.isTruthy ?? true
        let fiat = fields["fiat"].flatMap { $0.isNull ? nil : $0.text } ?? ""
        let amount = (way == "incoming" ? "+" : way == "outgoing" ? "–" : "") + WalletMoney.text(nanos, digits: fields["gramDigits"]?.asInt), parts = WalletMoney.parts(amount), unit = " " + (labels.first ?? "GRAM")
        func measured(_ big: Double, _ small: Double) -> Double {
            func one(_ text: String, _ size: Double) -> Double { Double(ChatPaneLibrary.width(text, .systemFont(ofSize: CGFloat(size), weight: .bold))) }
            return one(parts.whole, big) + one(parts.fraction, small) + one(unit, small)
        }
        let available = max(80, width - 60)
        var big = 48.0, small = 32.0
        let natural = measured(big, small)
        if natural > available { big = max(22, floor(48 * available / natural)); small = max(15, floor(32 * available / natural)) }
        func span(_ text: String, _ size: Double, _ color: String) -> Value { .record(["text": .string(text), "size": .double(size), "weight": .string("bold"), "rounded": .bool(true), "color": .string(color)]) }
        let color = way == "incoming" ? "green" : "text", font = LoomShapedFont.systemFont(ofSize: CGFloat(big), weight: .bold)
        let top = hero ? 74.0 : 16, tall = Double((font.ascent + font.descent).rounded(.up)), status = failed && labels.count > 3 ? labels[3] : ""
        return .record([
            "hero": .string(hero ? "diamond" : ""), "pending": .bool(false), "amount": .list([span(parts.whole, big, color)] + (parts.fraction.isEmpty ? [] : [span(parts.fraction, small, color)]) + [span(unit, small, "#0088ff|#30A1F5")]),
            "amountFontSize": .double(big), "amountMax": .double(available), "amountY": .double(top), "fiat": .string(fiat), "hasFiatLine": .bool(!fiat.isEmpty || !status.isEmpty), "fiatY": .double(top + tall + 1),
            "status": .string(status), "statusColor": .string(failed ? "red" : "accent"), "height": .double(top + tall + (fiat.isEmpty && status.isEmpty ? 0 : 20) + 8),
            "label": .string(amount + unit), "value": .string([fiat, status].filter { !$0.isEmpty }.joined(separator: ", ")),
        ])
    }

    /// WalletDetailsLoomLibrary.table.
    func table(_ args: [Value]) -> Value {
        guard args.count > 1, let rows = args[0].asList, let width = args[1].asDouble else { return .null }
        let vertical = args.count > 2 && args[2].isTruthy ? 9.0 : 11
        let records = rows.compactMap { row -> LoomRecord? in if case let .record(fields) = row { return fields } else { return nil } }
        let labels = records.map { Double(ChatPaneLibrary.width($0["label"]?.text ?? "", .systemFont(ofSize: 13))) }
        let column = min(160, (labels.max() ?? 0) + 25)
        return .record(["column": .double(column), "rows": .list(records.map { fields in
            var out = fields
            func word(_ key: String) -> String { fields[key].flatMap { $0.isNull ? nil : $0.text } ?? "" }
            var room = width - column - 24, content = 0.0
            let value = word("value"), icon = word("icon"), badge = word("badge"), action = word("action"), secondary = word("secondary")
            if !icon.isEmpty { room -= 21; content = 16 }
            var badgeHeight = 0.0
            if !badge.isEmpty {
                let measured = size(badge, 11, width: room)
                badgeHeight = measured.height + 4
                out["badgeMax"] = .double(max(0, room))
                room -= measured.width + 16
            }
            let actionWidth = max(18, size(action, 11, width: room).width + 12)
            if !action.isEmpty {
                out["actionMax"] = .double(max(0, room)); out["actionWidth"] = .double(actionWidth)
                room -= actionWidth + 6
            }
            if !secondary.isEmpty {
                out["secondaryMax"] = .double(max(0, room))
                room -= size(secondary, 13, width: room).width + 6
            }
            let isAddress = fields["address"]?.isTruthy == true
            var height: Double
            if isAddress {
                let groups = WalletArt.groups(value)
                out["spans"] = .list(groups.enumerated().flatMap { i, group -> [Value] in
                    let text: [String: Value] = (i / 4 + i % 4) % 2 == 0 ? ["text": .string(group)] : ["text": .string(group), "color": .string("secondary")]
                    return (i == 0 ? [] : [.record(["text": .string(i % 4 == 0 ? "\n" : " ")])]) + [.record(text)]
                })
                let lines = Double((groups.count + 3) / 4), one = LoomShapedFont.monospacedSystemFont(ofSize: 13, weight: .medium)
                height = (lines * Double(one.ascent + one.descent) * 1.12).rounded(.up)
            } else { height = size(value, 13, width: room).height }
            if height == 0 { height = 16 }
            let line = min(height, 22)
            for (key, text) in [("icon", icon), ("badge", badge), ("action", action), ("secondary", secondary)] { out[key] = .string(text) }
            out["badgeColor"] = .string(word("badgeColor").nonEmpty ?? "accent"); out["valueColor"] = .string(word("valueColor").nonEmpty ?? "text")
            out["address"] = .bool(isAddress); out["loading"] = .bool(false); out["tap"] = .bool(fields["tap"]?.isTruthy == true); out["showAction"] = .bool(!action.isEmpty)
            out["valueMax"] = .double(max(0, room)); out["iconY"] = .double(((line - 16) / 2).rounded(.down)); out["badgeY"] = .double(((line - badgeHeight) / 2).rounded(.down))
            out["actionY"] = .double(((line - 18) / 2).rounded(.down)); out["secondaryY"] = .double(0)
            content = max(content, height, badgeHeight, action.isEmpty ? 0 : 18, 16)
            out["height"] = .double(content + vertical * 2); out["placeholderY"] = .double(vertical)
            return .record(out)
        })])
    }

    // MARK: - An NFT

    /// A gift opens the window every collectible has, without what Telegram's market would offer to do with it; another NFT the wallet's own.
    @discardableResult
    func openNft(_ address: String) -> Modal? {
        guard let first = nfts.first(where: { $0.address == address }) else { return nil }
        if let gift = first.gift {
            var fields = gift.fields
            fields["resale_parameters"] = nil
            stars.openCollectible(TDObject(fields), owner: nil, sender: nil, text: nil, saved: nil)
            return stars.modals.top
        }
        var shown = first
        return page("wallet.collectible", libraries: ["wallet", "walletCollectible"], width: 400) { [weak self] libraries in
            guard let self else { return }
            self.installWallet(libraries)
            self.stars.source(libraries, "walletCollectible.state") { [weak self] _ in self?.nftRecord(shown) ?? .null }
            for (name, step) in [("previous", -1), ("next", 1)] {
                self.action(libraries, "walletCollectible." + name) { me, _, _ in
                    let plain = me.nfts.filter { $0.gift == nil }
                    guard let at = plain.firstIndex(where: { $0.address == shown.address }), plain.indices.contains(at + step) else { return }
                    shown = plain[at + step]
                    me.changed()
                }
            }
            self.action(libraries, "walletCollectible.copy") { me, args, _ in me.stars.copy(args.first?.asString ?? "") }
            for name in ["openTrait", "openValue", "shareLink"] { self.action(libraries, "walletCollectible." + name) { _, _, _ in } }
            libraries.implement("walletCollectible.headerText") { [weak self] args in
                guard let self, args.count > 2, let runs = args[0].asList, let width = args[2].asDouble else { return .null }
                let title = runs.map { run -> String in if case let .record(fields) = run { return fields["text"]?.asString ?? "" } else { return "" } }.joined()
                return .record(["title": .list(runs), "height": .double(self.size(title, 20, .medium, width: width).height), "description": .list([])])
            }
            libraries.implement("walletCollectible.caption") { [weak self] args in
                guard let self, let text = args.first?.asString, args.count > 3, let width = args[3].asDouble else { return .null }
                return .record(["text": .string(text), "spans": .list([]), "spoken": .string(text), "height": .double(self.size(text, 13, width: width).height)])
            }
            libraries.implement("walletCollectible.table") { [weak self] args in
                guard let self, case let .record(table) = self.table([args.first ?? .list([]), .int(360)]), let column = table["column"]?.asDouble, let rows = table["rows"]?.asList else { return .null }
                return .record(["column": .double(column), "rows": .list(rows.map { row in
                    guard case var .record(fields) = row else { return row }
                    let isAddress = fields["isAddress"]?.isTruthy == true, value = fields["value"]?.text ?? "", room = 360 - column - 24
                    fields["valueWidth"] = .double(room)
                    let lines = isAddress ? Double((WalletArt.groups(value).count + 3) / 4) * 17 : max(16, self.size(value, 13, width: room).height)
                    fields["height"] = .double(lines + 22)
                    for key in ["badgeText", "actionTitle", "tapKind", "tapArg"] where fields[key]?.isNull != false { fields[key] = .string("") }
                    return .record(fields)
                })])
            }
        }.map { modal in
            let layers = modal.view.hostedLayers
            modal.view.hostedLayers = { [weak self] element in
                // walletCollectible:artwork:<address>:0:164:<revision>; a raw address has a colon of its own.
                guard element.style.image.hasPrefix("walletCollectible:artwork:") else { return layers?(element) }
                let address = element.style.image.dropFirst(26).split(separator: ":").dropLast(3).joined(separator: ":")
                return self?.art.layer { [weak self] w, _, scale in self?.art.nft(address, side: w, scale) }
            }
            return modal
        }
    }

    private func nftRecord(_ nft: WalletNft) -> Value {
        _ = art.has(nft)
        let parts = Self.serial(nft.name), address = TonAddress.friendly(nft.address) ?? nft.address
        let owner = nft.raw.string("owner_address")?.nonEmpty
        return .record([
            "ready": .bool(true), "kind": .string(nft.kind.rawValue == "gift" ? "other" : nft.kind.rawValue), "name": .string(nft.name), "walletAddress": .string(self.address),
            "serial": parts.number == nil ? .null : .record(["prefix": .string(parts.prefix), "suffix": .string(parts.suffix), "number": .int(parts.number ?? 0), "tail": .string("")]),
            "address": .string(nft.address), "displayAddress": .string(address), "walletOwner": .text(owner.map { TonAddress.friendly($0) ?? $0 }), "nftOwner": .null, "collectionName": .string(nft.collection), "collectionUrl": .string(nft.collectionPage),
            "description": .string(nft.about), "attributes": .list(nft.attributes.map { .record(["key": .string($0.key.lowercased()), "label": .string($0.key), "value": .string($0.value)]) }), "giftTraits": .record([:]), "availability": .null,
            "explorerUrl": .string("https://gram.org/address/" + address), "scale": .int(1), "themeRevision": .int(0), "backdropRevision": .int(0), "headerTint": .string(""), "hasListing": .bool(false), "ownListing": .bool(false), "isMySale": .bool(false),
            "giftSlug": .null, "giftValue": .null, "salePrice": .null, "saleAmount": .string(""), "hasNftGift": .bool(false), "displayedOnProfile": .null, "tradingRestricted": .bool(true),
        ])
    }
}

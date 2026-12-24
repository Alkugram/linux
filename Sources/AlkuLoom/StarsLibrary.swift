import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// Stars, gifts and Premium, to look at: the Mac's stars.*.loom and premium.*.loom over TDLib's reading requests.
///
/// Nothing here spends, buys, sends, converts, transfers, sells, upgrades, hides or pins anything, and nothing cancels a
/// subscription: those requests are not written here. The buttons go to `actions` (Payments/StarActions.swift), which pays
/// over the payment desk; where the Mac has a button that is not there yet, `notHere()` says so.
///
/// This file has what the pages share and the Stars page with its transactions and subscriptions; the gifts' windows and
/// the catalogue are in GiftsLibrary.swift, Premium in PremiumLibrary.swift.
public final class StarsLibrary {
    let account: Account
    let strings: Strings
    let modals: ModalHost
    let avatars: Avatars
    let emoji: CustomEmoji
    public let art: GiftArt
    let palette: () -> Palette
    public var openChat: (Int64) -> Void = { _ in }
    public var openURL: (String) -> Void = { _ in }
    public var copy: (String) -> Void = { _ in }
    /// Opens the emoji over a button of a window: its view, the button's id, and what takes the emoji (a custom one with its id).
    public var pickEmoji: ((LoomView, String, @escaping (String, Int64?) -> Void) -> Void)?
    public var now: () -> Int64 = { Int64(Date().timeIntervalSince1970) }
    /// The balances came or changed (the Settings rows).
    public var onBalance: () -> Void = {}
    /// A picture was drawn anew (the chat's gift cards).
    public var onArt: () -> Void = {}

    /// Stars or TON: the balance and what was loaded of its history.
    final class Ledger {
        var ton = false
        var nanos: Int64?
        var deals: [StarDeal] = []
        /// nil: not asked yet; "": the end.
        var next: String?
        var loading = false
    }

    let stars = Ledger(), ton = Ledger()
    var plans: [StarPlan] = []
    var plansNext: String?
    var plansLoading = false

    var emitters: [Int: () -> Void] = [:]
    private var count = 0
    private var scheduled = false
    /// Measures wrapped text for the documents' tables.
    let measure = HostTexts()
    /// The transaction whose window is open: `media:paid` and `media:webPhoto` are its pictures.
    private var shown: StarDeal?
    private var photos: [Int64: LoomCGImage] = [:]
    // GiftsLibrary and PremiumLibrary.
    var catalogue: [TDObject]?
    var catalogueLoading = false
    var premiumGifts: [TDObject] = []
    var premium: TDObject?
    var premiumTerms: TDObject?, businessTerms: TDObject?
    weak var shownFeatures: Modal?
    /// The period chosen on the Premium page.
    var shownMonths = 0
    /// Settings ▸ Telegram Business: a row was clicked (mac8-biz).
    public var onBusiness: (String) -> Void = { _ in }
    var showsAds = true, asksBusiness = false
    /// Shares a gift link; opens a message in its chat.
    public var share: ((String) -> Void)?, openMessage: ((_ chat: Int64, _ message: Int64) -> Void)?
    /// The affiliate programs of the account.
    public var openAffiliate: (() -> Void)?
    /// The buttons that pay or change something (mac10-pay).
    public var actions: StarActions?
    /// Prices and owners from outside Telegram (docs/market.md).
    public var market: MarketDesk?

    public init(account: Account, strings: Strings, modals: ModalHost, avatars: Avatars, emoji: CustomEmoji, art: GiftArt, palette: @escaping () -> Palette) {
        self.account = account
        self.strings = strings
        self.modals = modals
        self.avatars = avatars
        self.emoji = emoji
        self.art = art
        self.palette = palette
        ton.ton = true
        art.onChange = { [weak self] in self?.setNeedsUpdate(); self?.onArt() }
        for name in Self.mediaNames { LoomImageNames.watch(name) }
    }

    // MARK: - Shared

    /// What a button that spends or changes something says.
    public static let notHereKey = "AlkuGram.Stars.NotHere"
    public func notHere() {
        modals.toast(strings(Self.notHereKey, fallback: "This is not available in AlkuGram for Linux yet. Use Telegram on your phone or your Mac."))
    }

    /// The open pages draw again, once per turn.
    public func setNeedsUpdate() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.emitters.values.forEach { $0() }
        }
    }

    func source(_ libraries: LoomLibraries, _ name: String, _ value: @escaping (_ args: [Value]) -> Value) {
        libraries.implementSource(name) { [weak self] args, _, emit in
            guard let self else { return {} }
            self.count += 1
            let key = self.count
            self.emitters[key] = { emit(value(args)) }
            emit(value(args))
            return { [weak self] in self?.emitters[key] = nil }
        }
    }

    func action(_ libraries: LoomLibraries, _ name: String, _ body: @escaping (StarsLibrary, [Value], LoomCall) -> Void) {
        libraries.implementAction(name) { [weak self] args, call in
            if let self { body(self, args, call) }
            call.reply()
        }
    }

    /// A button that pays or changes something, once the click is over.
    public func act(_ body: @escaping (StarActions) -> Void) {
        guard let actions else { return notHere() }
        DispatchQueue.main.async { body(actions) }
    }

    /// The Mac's buttons that are not here yet.
    func refuse(_ libraries: LoomLibraries, _ library: String, _ names: [String]) {
        for name in names { action(libraries, library + "." + name) { me, _, _ in me.notHere() } }
    }

    func installNavigate(_ libraries: LoomLibraries) {
        action(libraries, "navigate.link") { me, args, _ in if let url = args.first?.asString { me.openURL(url) } }
        action(libraries, "navigate.chat") { me, args, _ in if let id = Self.id(args.first) { DispatchQueue.main.async { me.openChat(id) } } }
        action(libraries, "navigate.premium") { me, _, _ in me.openPremium() }
        for name in ["passcode", "storage", "changePhone", "support", "faq", "back", "aiChat", "createChannel", "aiAgentAccess"] {
            libraries.implementAction("navigate." + name) { _, call in call.reply() }
        }
    }

    static func id(_ value: Value?) -> Int64? { value.flatMap { Int64($0.text) } }

    /// Opens one of the documents with this app's pictures behind its Media and images.
    @discardableResult
    func open(_ document: String, title: String? = nil, state: [String: Value] = [:], width: CGFloat? = nil, libraries names: [String], meta: [String: Value] = [:], implement: @escaping (LoomLibraries) -> Void,
              done: @escaping () -> Void = {}, result: @escaping (Value?) -> Void = { _ in }) -> Modal? {
        let modal = modals.open(document, title: title, state: state, width: width, meta: meta, libraries: names + ["navigate"], implement: { [weak self] in
            self?.installNavigate($0)
            implement($0)
        }, done: { done(); result($0) })
        let layers = modal?.view.hostedLayers
        modal?.view.hostedLayers = { [weak self] element in self?.layer(element.style.image) ?? layers?(element) ?? AuthAnimationLayer.make(element.style.image) }
        return modal
    }

    /// The pictures behind the documents' `Media` names.
    public func layer(_ name: String) -> LoomHostedLayer? {
        switch name {
        case "giftLink:scene": return TopicIcons.Picture(art.image("starArt:premium"))
        case "starSubscription:scene", "gifting:scene", "starTx:scene": return TopicIcons.Picture(art.image("starArt:sparks"))
        case "affiliate:coin": return TopicIcons.Picture(art.image("starArt:star"))
        case "starsList:scene:star": return TopicIcons.Picture(art.image("starArt:star"))
        case "starsList:scene:ton": return TopicIcons.Picture(art.image("starArt:ton"))
        case "starsList:scene:gift": return TopicIcons.Picture(nil)
        case "reactionBadge": return StarBadge()
        case "reactionSparkles", "reactionSliderSparkles", "reactionLiveSparkles": return TopicIcons.Picture(nil)
        case "premiumBoarding:scene:star": return TopicIcons.Picture(art.image("starArt:premium"))
        case "premiumBoarding:scene:coin": return TopicIcons.Picture(art.image("starArt:business"))
        default: break
        }
        if name.hasPrefix("premiumFeatures:slide:") { return featureLayer(name) }
        if name.hasPrefix("giftEffect:") { return GiftPriceSparkles() }
        if name.hasPrefix("giftAvatar:") { return TopicIcons.Picture(avatars.image(String(name.dropFirst(11)))) }
        return nil
    }

    // MARK: People

    /// Loads people and chats the pages name, then draws again.
    func need(_ ids: [Int64]) {
        let store = account.store
        let missing = Set(ids).filter { $0 != 0 && ($0 > 0 ? store.users[$0] == nil : store.chats[$0] == nil) }
        guard !missing.isEmpty else { return }
        Task { @MainActor [weak self] in
            await self?.account.loadUsers(missing.filter { $0 > 0 })
            await self?.account.loadChats(missing.filter { $0 < 0 })
            self?.setNeedsUpdate()
        }
    }

    func name(_ id: Int64?) -> String {
        guard let id else { return "" }
        return account.store.users[id]?.name ?? account.store.chats[id]?.title ?? ""
    }

    func avatar(_ id: Int64, _ size: Int) -> String {
        if id > 0 { return avatars.name(forUser: account.store.users[id], id: id, size: size) }
        if let chat = account.store.chats[id] { return avatars.name(for: chat, size: size) }
        return avatars.name(letters: "?", size: size)
    }

    /// `starTxPeer:<id>:<size>`, as the transaction's document names photos.
    public func peerImageName(_ name: String) -> String? {
        let parts = name.split(separator: ":")
        guard parts.count == 3, let id = Int64(parts[1]), let size = Int(parts[2]) else { return nil }
        return avatar(id, size)
    }

    func isChannel(_ id: Int64) -> Bool { account.store.chats[id]?.raw.object("type")?.bool("is_channel") == true }

    /// starTransaction.details' record of a person or a chat.
    func peer(_ id: Int64?) -> Value {
        guard let id else { return .null }
        let store = account.store, user = store.users[id]
        let group = store.chats[id]?.raw.object("type")?.int("supergroup_id").flatMap { store.supergroups[$0] }
        let address = (user?.raw ?? group)?.object("usernames")?["active_usernames"] as? [String]
        let creator = group?.object("status")?.type == "chatMemberStatusCreator"
        return .record([
            "id": .string(String(id)), "internalId": .string(String(id < -1_000_000_000_000 ? -id - 1_000_000_000_000 : abs(id))),
            "name": .string(name(id)), "compact": .string(name(id)), "address": .text(address?.first), "user": .bool(id > 0),
            "channel": .bool(isChannel(id)), "creator": .bool(creator), "channelCreator": .bool(creator && isChannel(id)), "manageGifts": .bool(isChannel(id) && (creator || group?.object("status")?.object("rights")?.bool("can_post_messages") == true)),
        ])
    }

    // MARK: Photos

    /// The name of a photo or a video's cover once its file is here; "" until then.
    func photo(_ photo: TDObject?) -> String {
        let file = photo?.objects("sizes").min { abs(($0.int("width") ?? 0) - 320) < abs(($1.int("width") ?? 0) - 320) }?.object("photo") ?? photo?.object("file")
        guard let file, let id = file.int("id") else { return "" }
        if photos[id] != nil { return "starPhoto:\(id)" }
        guard let path = emoji.path(file, then: { [weak self] in self?.setNeedsUpdate() }), let data = FileManager.default.contents(atPath: path),
              let (pixels, w, h) = StickerPixels.decode([UInt8](data)) else { return "" }
        let (small, sw, sh) = StickerPixels.fit(pixels, w, h, into: (320, 320))
        photos[id] = LoomCGImage.bgra(small, width: sw, height: sh)
        LoomImageNames.invalidate(Self.mediaNames)
        return photos[id] == nil ? "" : "starPhoto:\(id)"
    }

    /// A photo for the payment pages: {image, width, height}; null until its file is here.
    func photoRecord(_ photo: TDObject?) -> Value {
        let name = self.photo(photo)
        guard let id = Int64(name.dropFirst(10)), let image = photos[id] else { return .null }
        return .record(["image": .string(name), "width": .double(Double(image.width)), "height": .double(Double(image.height))])
    }

    /// `starPhoto:<file id>`.
    public func photoImage(_ name: String) -> LoomCGImage? { Int64(name.dropFirst(10)).flatMap { photos[$0] } }

    func photo(media: TDObject?) -> String {
        photo(media?.object("photo") ?? media?.object("cover") ?? media?.object("video")?.object("thumbnail"))
    }

    // MARK: - Balances

    /// The balances by themselves, for the Settings rows; `updateOwnedStarCount` keeps them after that.
    public func start() { loadDeals(stars); loadDeals(ton) }

    public func apply(_ update: TDObject) {
        switch update.type {
        case "updateOwnedStarCount": stars.nanos = StarsFormat.nanos(update.object("star_amount"))
        case "updateOwnedGramCount": ton.nanos = update.int("gram_amount")
        default: return
        }
        onBalance()
        setNeedsUpdate()
    }

    /// What settings.root.loom needs for its Premium rows.
    public var settingsFields: [String: Value] {
        var fields: [String: Value] = ["showsPremium": .bool(true)]
        if let nanos = stars.nanos { fields["stars"] = .record(["units": .int(Int(nanos / 1_000_000_000)), "nanos": .int(Int(nanos % 1_000_000_000))]) }
        if let nanos = ton.nanos, nanos > 0 || !ton.deals.isEmpty { fields["nanotons"] = .int(Int(nanos)) }
        return fields
    }

    // MARK: - The Stars page

    /// The next page of the history (the first one when nothing was asked yet).
    func loadDeals(_ ledger: Ledger) {
        guard !ledger.loading, ledger.next != "", let me = account.store.myId else { return }
        ledger.loading = true
        let request = ledger.ton
            ? TDObject("getTonTransactions", ["direction": NSNull(), "offset": ledger.next ?? "", "limit": 50])
            : TDObject("getStarTransactions", ["owner_id": Account.sender(me), "subscription_id": "", "direction": NSNull(), "offset": ledger.next ?? "", "limit": 50])
        account.client.send(request) { [weak self] result in
            guard let self else { return }
            ledger.loading = false
            if result.type == "starTransactions" || result.type == "tonTransactions" {
                let deals = result.objects("transactions").map { ledger.ton ? StarDeal(ton: $0) : StarDeal(stars: $0) }
                let known = Set(ledger.deals.map(\.key))
                ledger.deals += deals.filter { !known.contains($0.key) }
                ledger.next = result.string("next_offset") ?? ""
                ledger.nanos = ledger.ton ? result.int("gram_amount") : StarsFormat.nanos(result.object("star_amount"))
                self.need(deals.flatMap(\.peers))
            } else {
                ledger.next = ""
            }
            self.onBalance()
            self.setNeedsUpdate()
        }
    }

    func loadPlans(then: (() -> Void)? = nil) {
        guard !plansLoading, plansNext != "" else { return }
        plansLoading = true
        account.client.send(TDObject("getStarSubscriptions", ["only_expiring": false, "offset": plansNext ?? ""])) { [weak self] result in
            guard let self else { return }
            self.plansLoading = false
            self.plansNext = result.type == "starSubscriptions" ? result.string("next_offset") ?? "" : ""
            let known = Set(self.plans.map(\.key)), plans = result.objects("subscriptions").map { StarPlan(raw: $0) }
            self.plans += plans.filter { !known.contains($0.key) }
            self.need(plans.map(\.chat))
            self.setNeedsUpdate()
            then?()
        }
    }

    /// Settings ▸ Stars, or ▸ TON.
    @discardableResult
    public func openPage(ton isTon: Bool = false) -> Modal? {
        let ledger = isTon ? ton : stars
        ledger.deals = []; ledger.next = nil
        loadDeals(ledger)
        if !isTon {
            plans = []; plansNext = nil
            loadPlans()
        }
        return open("stars.list", libraries: ["starsList"]) { [weak self] in self?.installPage($0, ledger) }
    }

    func installPage(_ libraries: LoomLibraries, _ ledger: Ledger) {
        source(libraries, "starsList.data") { [weak self] _ in self?.pageRecord(ledger) ?? .null }
        libraries.implementSource("starsList.scrolled") { _, _, emit in emit(.bool(false)); return {} }
        action(libraries, "starsList.buyMore") { me, _, _ in me.act { $0.shop.open() } }
        action(libraries, "starsList.giftStars") { me, _, _ in me.act { $0.shop.gift() } }
        refuse(libraries, "starsList", ["buy", "openStatsOrWithdraw", "withdrawTo", "openRecommendedApps"])
        action(libraries, "starsList.openAffiliate") { me, _, _ in me.modals.closeAll(); me.openAffiliate?() }
        action(libraries, "starsList.openTransaction") { me, args, _ in
            if let key = args.first?.asString, let deal = ledger.deals.first(where: { $0.key == key }) { me.open(deal) }
        }
        action(libraries, "starsList.openSubscription") { me, args, _ in
            if let key = args.first?.asString, let plan = me.plans.first(where: { $0.key == key }) { me.open(plan) }
        }
        action(libraries, "starsList.loadMoreTransactions") { me, _, _ in me.loadDeals(ledger); me.setNeedsUpdate() }
        action(libraries, "starsList.loadMoreSubscriptions") { me, _, _ in me.loadPlans(); me.setNeedsUpdate() }
    }

    func pageRecord(_ ledger: Ledger) -> Value {
        let now = now()
        var fields: [String: Value] = [
            "blurEnabled": .bool(false), "currency": .string(ledger.ton ? "ton" : "stars"), "source": .string("account"), "suffix": .string(""), "requested": .null,
            "peerTitle": .string(""), "giftAvatar": .string(""), "balance": ledger.nanos.map { .int(Int($0 / 1_000_000_000)) } ?? .null, "largeBalanceText": .null,
            "tonBalance": .null, "tonBalanceUsd": .null, "tonTopUpAvailable": .bool(ledger.ton), "canWithdraw": .bool(false), "walletWithdrawalAvailable": .bool(false),
            "withdrawalAmount": .null, "affiliateEnabled": .bool(!ledger.ton), "overviewAvailable": .null, "overviewTotal": .null, "options": .null,
            "subscriptions": .list(ledger.ton ? [] : plans.filter { !AlkuGramSwitch.hideExpiredSubscriptions.isOn || $0.state(now: now) != .expired }.map { planRecord($0, now: now) }), "transactions": .list(ledger.deals.map(dealRecord)),
            "isLoading": .bool(ledger.loading && !ledger.deals.isEmpty), "canLoadMoreSubscriptions": .bool(!ledger.ton && plansNext?.isEmpty == false),
            "canLoadMoreTransactions": .bool(ledger.next?.isEmpty == false),
        ]
        if ledger.ton, let nanos = ledger.nanos {
            fields["tonBalance"] = .string(StarsFormat.decimal(nanos))
            // appConfiguration's "ton_usd_rate"; TDLib gives it as an option, the Mac's own default else.
            let rate = (account.store.options["million_gram_to_usd_rate"] as? String).flatMap(Double.init).map { $0 / 1_000_000 }
                ?? (account.store.options["ton_usd_rate"] as? String).flatMap(Double.init) ?? 3
            fields["tonBalanceUsd"] = .string(String(format: "%.2f", Double(nanos) / 1_000_000_000 * rate))
        } else if !ledger.ton, let nanos = ledger.nanos, nanos % 1_000_000_000 != 0 {
            fields["largeBalanceText"] = .string(StarsFormat.number(nanos / 1_000_000_000) + StarsFormat.decimal(abs(nanos % 1_000_000_000)).dropFirst())
        }
        return .record(fields)
    }

    private func planRecord(_ plan: StarPlan, now: Int64) -> Value {
        .record([
            "key": .string(plan.key), "avatar": .string(avatar(plan.chat, 40)), "title": .string(name(plan.chat)), "productTitle": .string(plan.type?.string("title") ?? ""),
            "productPhoto": .string(photo(plan.type?.object("photo"))), "status": .string(plan.state(now: now).rawValue), "amount": .string("\(plan.stars)"),
            "renewDate": .string(StarsFormat.mediumDate(plan.renews)),
        ])
    }

    func dealRecord(_ deal: StarDeal) -> Value {
        var kind = "icon", thumb = "", preview = Value.null
        if let first = deal.media.first, deal.message != nil {
            thumb = photo(media: first)
            kind = thumb.isEmpty ? "icon" : "media"
        } else if let product = deal.photo {
            thumb = photo(product)
            kind = thumb.isEmpty ? "icon" : "photo"
        }
        if thumb.isEmpty, let peer = deal.peer { kind = "avatar"; thumb = avatar(peer, 44) }
        if let sticker = deal.preview, let file = sticker.object("sticker")?.int("id") {
            emoji.register("starsList:txPreview:\(file)", sticker, play: .once, isGift: true)
            preview = .string("\(file)")
        }
        return .record([
            "key": .string(deal.key), "amount": .double(deal.rest == 0 ? Double(deal.units) : Double(deal.nanos) / 1_000_000_000), "nanos": .int(Int(deal.rest)),
            "currency": .string(deal.ton ? "ton" : "stars"), "source": .string(deal.source), "peerTitle": deal.peer.map { .string(name($0)) } ?? .null, "title": .text(deal.title),
            "date": .string(StarsFormat.fullDate(deal.date)), "failed": .bool(deal.failed), "pending": .bool(deal.pending), "refund": .bool(deal.refund), "resale": .bool(deal.resale),
            "auction": .bool(deal.auction), "paidMessages": .number(deal.messages), "premiumMonths": .number(deal.months), "commissionPermille": deal.resale ? .null : .number(deal.commission),
            "hasMedia": .bool(!deal.media.isEmpty), "giveaway": .bool(deal.giveaway != nil), "starGift": .bool(deal.gift != nil || deal.unique != nil),
            "broadcastCount": .number(deal.broadcasts), "gift": .bool(deal.isGift), "reaction": .bool(deal.reaction), "subscriptionPeriod": .number(deal.period),
            "description": .text(deal.text), "amountText": .string(deal.amount), "thumbKind": .string(kind), "thumb": .string(thumb), "previewFile": preview,
        ])
    }

    /// One of the loaded transactions or subscriptions by its place (shots).
    public func openDeal(_ index: Int) { if stars.deals.indices.contains(index) { open(stars.deals[index]) } }
    public func openPlan(_ index: Int) { if plansNext == nil { return loadPlans { self.openPlan(index) } }; if plans.indices.contains(index) { open(plans[index]) } }

    // MARK: - A subscription

    @discardableResult
    func open(_ plan: StarPlan) -> Modal? {
        open("stars.subscription", state: ["heroImage": .string(avatar(plan.chat, 80)), "heroPhoto": .bool(false)], libraries: ["stars"]) { [weak self] in self?.installPlan($0, plan) }
    }

    func installPlan(_ libraries: LoomLibraries, _ plan: StarPlan) {
        source(libraries, "stars.subscription") { [weak self] _ in
            guard let self else { return .null }
            let plan = self.plans.first { $0.key == plan.key } ?? plan
            let hash = plan.type?.string("invite_link") ?? plan.type?.string("invoice_link") ?? ""
            return .record([
                "peerTitle": .string(self.name(plan.chat)), "bot": .bool(plan.bot), "avatar": .string(self.avatar(plan.chat, 20)), "title": .text(plan.bot ? plan.type?.string("title") : nil),
                "amount": .int(Int(plan.stars)), "amountNanos": .int(0), "date": .int(Int(plan.renews - plan.period)), "renewDate": .int(Int(plan.renews)),
                "status": .string(plan.state(now: self.now()).rawValue), "refulfil": .bool(plan.type?.bool("can_reuse") ?? false), "inviteHash": .string(hash), "layoutRevision": .int(0),
            ])
        }
        libraries.implementSource("stars.auctionInfo") { _, _, emit in emit(.null); return {} }
        libraries.implementSource("stars.recommendedApps") { _, _, emit in emit(.null); return {} }
        libraries.implement("stars.subscriptionDate") { args in
            let date = args.first?.asDouble.map { Int64($0) } ?? 0
            return .string(args.dropFirst().first?.isTruthy == true ? StarsFormat.mediumDate(date) : StarsFormat.fullDate(date))
        }
        libraries.implement("stars.subscriptionTable") { [weak self] args in
            guard let self else { return .null }
            let rows = args.first?.asList ?? [], width = args.dropFirst().first?.asDouble ?? 340
            let labels = rows.map { ChatPaneLibrary.width(Self.field($0, "label"), .systemFont(ofSize: 13)) }
            let column = min((labels.max() ?? 0).rounded(.up) + 20, width / 2)
            return .record(["column": .double(column), "rows": .list(rows.map { row in
                let lines = Self.field(row, "id") == "peer" ? 1 : self.lines(Self.field(row, "value"), width: width - 40 - column - 20)
                return .record(["labelHeight": .double(16), "valueHeight": .double(Double(lines) * 16), "labelSpans": .null, "valueSpans": .null])
            })])
        }
        libraries.implement("stars.promoAppParts") { _ in .null }
        refuse(libraries, "stars", ["openRecommendedApp", "openAppExamples"])
        action(libraries, "stars.setSubscriptionCancelled") { me, args, _ in me.act { $0.cancel(plan, args.first?.isTruthy ?? true) } }
        action(libraries, "stars.fulfilSubscription") { me, _, _ in me.act { $0.fulfil(plan) } }
        action(libraries, "stars.renewSubscription") { me, _, _ in me.act { $0.renew(plan) } }
        action(libraries, "stars.openSubscriptionChat") { me, _, _ in DispatchQueue.main.async { me.openChat(plan.chat) } }
    }

    static func field(_ value: Value, _ name: String) -> String {
        guard case let .record(fields) = value else { return "" }
        return fields[name]?.text ?? ""
    }

    /// The lines a text takes at this width, 13 points.
    func lines(_ text: String, width: Double, weight: LoomShapedFont.Weight = .regular) -> Int {
        guard !text.isEmpty else { return 1 }
        return max(1, measure.shape("m", [TextPiece(text, .systemFont(ofSize: 13, weight: weight), .black)], maxWidth: max(20, width)).lines)
    }

    // MARK: - A transaction

    /// The window of a transaction of someone else's Stars (a channel's).
    public func openTransaction(_ transaction: TDObject) { open(StarDeal(stars: transaction)) }

    @discardableResult
    func open(_ deal: StarDeal) -> Modal? {
        need(deal.peers)
        return openDetails("payment", deal)
    }

    /// The fields of a gift window that a transaction has not (Star_TransactionPurpose.starGift).
    struct GiftDetails {
        var convert: Int64?, upgrade: Int64?
        var text: TDObject?
        var hidden = false, saved = false, converted = false, fromProfile = false, upgraded = false, canUpgrade = false, refunded = false
        var sender: Int64?
        var receiver: Int64?
        var number: Int64?
        var deadline: Int64?
        var hash: String?
        var held: HeldGift?
    }

    @discardableResult
    func openDetails(_ purpose: String, _ deal: StarDeal, _ gift: GiftDetails? = nil) -> Modal? {
        if let sticker = deal.sticker ?? deal.gift?.object("sticker") ?? deal.unique?.object("model")?.object("sticker") { emoji.register("starTx:giftSticker", sticker, play: .once, isGift: true) } else { emoji.register("starTx:giftSticker", nil) }
        shown = deal
        return open("stars.transaction", libraries: ["starTransaction"]) { [weak self] in self?.installDetails($0, purpose, deal, gift) }
    }

    func installDetails(_ libraries: LoomLibraries, _ purpose: String, _ deal: StarDeal, _ gift: GiftDetails?) {
        source(libraries, "starTransaction.details") { [weak self] _ in self?.details(purpose, deal, gift) ?? .null }
        libraries.implement("starTransaction.groupedNumber") { args in .string(StarsFormat.number(args.first?.asDouble.map { Int64($0) } ?? 0)) }
        libraries.implement("starTransaction.speechPart") { args in .string((args.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) }
        libraries.implement("starTransaction.convertQuote") { [weak self] _ in
            guard let self, let gift, let deadline = gift.deadline else { return .null }
            return .record(["deadline": .int(Int(deadline)), "now": .int(Int(self.now())), "peerTitle": .string(self.name(gift.sender)), "stars": .int(Int(gift.convert ?? 0)), "until": .string(StarsFormat.mediumDate(deadline))])
        }
        libraries.implement("starTransaction.layoutTable") { [weak self] args in self?.table(args.first?.asList ?? [], gift?.text) ?? .null }
        libraries.implement("starTransaction.descriptionText") { args in
            func text(_ i: Int) -> String { args.indices.contains(i) ? args[i].asString ?? "" : "" }
            var spans = StarsFormat.markdown(text(0).replacingOccurrences(of: Self.nameMarker, with: text(1)))
            if !text(3).isEmpty {
                spans.append(.record(["text": .string("\n\n"), "size": .double(13)]))
                spans.append(.record(["text": .string(text(3)), "color": .string("secondary"), "size": .double(13)]))
            }
            return .record(["spans": .list(spans), "speech": .string(StarsFormat.plain(spans))])
        }
        action(libraries, "starTransaction.copy") { me, args, _ in if let text = args.first?.asString { me.copy(text) } }
        action(libraries, "starTransaction.openLink") { me, args, _ in if let url = args.first?.asString { me.openURL(url.contains("://") ? url : "https://" + url) } }
        action(libraries, "starTransaction.openStars") { me, _, _ in me.openPage() }
        action(libraries, "starTransaction.previewMedia") { me, _, _ in if let chat = deal.chat, deal.message != nil { me.modals.closeAll(); me.openChat(chat) } }
        action(libraries, "starTransaction.openAuthorMenu") { me, _, call in
            if let author = (deal.gift ?? deal.unique)?.int("publisher_chat_id"), author != 0 { call.send("authorPeerPicked", [.string(String(author))]) }
        }
        action(libraries, "starTransaction.shareNft") { me, _, _ in if let link = me.link(deal.unique) { me.copy(link); me.modals.toast(me.strings("Context.Alert.Copied", fallback: "Copied")) } }
        refuse(libraries, "starTransaction", ["openApps", "openAffiliate", "changeFee"])
        action(libraries, "starTransaction.sendGift") { me, args, _ in if let peer = Self.id(args.first) { DispatchQueue.main.async { me.openCatalogue(for: peer) } } }
        func held(_ name: String, _ body: @escaping (StarActions, HeldGift, @escaping (Bool) -> Void) -> Void) {
            action(libraries, "starTransaction." + name) { me, args, call in
                guard let held = gift?.held else { return me.notHere() }
                me.act { body($0, held) { ok in if let event = args.first?.asString { call.send(event, [.bool(ok)]) } } }
            }
        }
        held("convertToStars") { $0.convert($1, done: $2) }
        held("toggleProfileVisibility") { me, gift, _ in me.toggleSaved(gift) }
        held("upgrade") { me, gift, _ in me.upgrade(gift) }
        held("giftUpgrade") { me, gift, _ in me.buyUpgrade(gift) }
        held("transferUnique") { me, gift, _ in me.transfer(gift) }
        held("deleteGift") { me, gift, _ in me.delete(gift) }
    }

    static let nameMarker = "\u{1}name\u{1}"

    /// starTransaction.details' record.
    func details(_ purpose: String, _ deal: StarDeal, _ gift: GiftDetails?) -> Value {
        let me = account.store.myId ?? 0
        let kinds = ["appstore": "appStore", "playmarket": "playMarket", "fragment": "fragment", "premiumbot": "premiumBot", "ads": "ads", "apiLimitExtension": "apiLimitExtension", "unknown": "unsupported"]
        let unique = deal.unique
        var fields: [String: Value] = [
            "revision": .int(0), "purpose": .string(purpose), "accountId": .string(String(me)), "serviceId": .string("777000"), "urlPrefix": .string("t.me/"),
            "peerKind": .string(kinds[deal.source] ?? "peer"), "transactionPeer": peer(gift == nil ? deal.peer : gift?.receiver), "peer": peer(deal.peer), "starrefPeer": peer(deal.starref),
            "paidPeer": peer(deal.chat), "ownerPeer": peer(deal.owner), "author": peer((deal.gift ?? unique)?.int("publisher_chat_id").flatMap { $0 == 0 ? nil : $0 }),
            "hasReference": .bool(gift?.held?.isOwn == true), "referenceChannel": .text(gift?.receiver.flatMap { $0 < 0 ? String($0) : nil }), "convertDeadline": .number(gift?.deadline), "now": .int(Int(now())),
            "flagGift": .bool(deal.isGift), "refund": .bool(deal.refund), "reaction": .bool(deal.reaction), "resale": .bool(deal.resale), "auction": .bool(deal.auction),
            "pending": .bool(deal.pending), "failed": .bool(deal.failed), "hasStarGift": .bool(deal.gift != nil || unique != nil), "stock": stock(deal.gift),
            "uniqueTitle": .text(unique?.string("title")), "uniqueNumber": .number(unique?.int("number")), "uniqueOwner": .text(StarDeal.sender(unique?.object("owner_id")).map(String.init)),
            "linkPrefix": .string("https://t.me/"), "backdrop": .string(art.backdrop(unique, .header, width: 340, height: 220, centerY: 75)), "showAnimatedScene": .bool(true),
            "currencyTon": .bool(deal.ton), "isTon": .bool(deal.ton), "value": .int(Int(deal.units)), "total": .double(Double(deal.nanos) / 1_000_000_000), "amountText": .string(deal.amount),
            "formattedTon": deal.ton ? .string(StarsFormat.decimal(deal.nanos)) : .null, "nanos": .int(Int(deal.rest)), "txId": .string(deal.id), "idTarget": .string(deal.id),
            "url": .text(deal.url), "urlTarget": .text(deal.url), "date": .string(StarsFormat.fullDate(deal.date)), "title": .text(deal.title), "description": .text(deal.text),
            "subscription": .number(deal.period), "commission": .number(deal.commission), "hasStarrefId": .bool(deal.starref != nil), "giveawayId": .number(deal.giveaway),
            "messageId": .number(deal.message.map { $0 >> 20 }), "messageCount": .number(deal.messages), "broadcastCount": .number(deal.broadcasts), "premiumMonths": .number(deal.months),
            "hasPhoto": .bool(!photo(deal.photo).isEmpty), "media": .list(deal.media.map { .string($0.type == "paidMediaVideo" || $0.int("duration") ?? 0 > 0 ? "video" : "photo") }),
            "bodyStyle": .record(["size": .double(13), "weight": .string("regular")]), "errorColor": .string("red"), "nameMarker": .string(Self.nameMarker), "gift": .null,
        ]
        if let gift {
            fields["gift"] = .record([
                "title": .string(strings("Stars.Transaction.GiftSimple", fallback: "Gift")), "number": .number(gift.number), "convertStars": .number(gift.convert), "text": .text(gift.text?.string("text").flatMap { $0.isEmpty ? nil : $0 }),
                "hidden": .bool(gift.hidden), "saved": .bool(gift.saved), "converted": .bool(gift.converted), "fromProfile": .bool(gift.fromProfile), "upgraded": .bool(gift.upgraded), "refunded": .bool(gift.refunded),
                "hash": .text(gift.hash), "hasSender": .bool((gift.receiver ?? 0) < 0), "canUpgrade": .bool(gift.canUpgrade), "upgradeStars": .number(gift.upgrade), "generic": stock(deal.gift), "unique": .null,
            ])
        }
        return .record(fields)
    }

    /// The open transaction's own pictures, under the names its document has for them: `media:paid`, `media:webPhoto`.
    public func mediaImage(_ name: String) -> LoomCGImage? {
        guard let shown, Self.mediaNames.contains(name) else { return nil }
        let grey = UInt8(palette().isDark ? 60 : 210) // until the picture is here
        return photoImage(name == "media:paid" ? photo(media: shown.media.first) : photo(shown.photo)) ?? LoomCGImage.bgra([grey, grey, grey, 255], width: 1, height: 1)
    }
    private static let mediaNames: Set<String> = ["media:paid", "media:webPhoto"]

    private func stock(_ gift: TDObject?) -> Value {
        guard let gift else { return .null }
        let limits = gift.object("overall_limits"), last = gift.int("last_send_date") ?? 0
        let soldOut = limits?.int("remaining_count") == 0 && last > 0
        return .record([
            "price": .number(gift.int("star_count") ?? 0), "upgradeStars": .number(gift.int("upgrade_star_count").flatMap { $0 > 0 ? $0 : nil }), "remains": .number(limits?.int("remaining_count")), "total": .number(limits?.int("total_count")),
            "firstSale": soldOut ? .string(StarsFormat.fullDate(gift.int("first_send_date") ?? 0)) : .null, "lastSale": soldOut ? .string(StarsFormat.fullDate(last)) : .null,
        ])
    }

    /// starTransaction.layoutTable: the columns' widths and the rows' heights (the labels' and values' own text is Loom's).
    func table(_ rows: [Value], _ comment: TDObject?) -> Value {
        let font = LoomShapedFont.systemFont(ofSize: 13)
        let left = rows.compactMap { row -> Double? in
            let text = Self.field(row, "left")
            return text.isEmpty ? nil : ChatPaneLibrary.width(text, font)
        }.max().map { min($0.rounded(.up) + 20, 340 / 1.5 - 40) } ?? 0
        let result: [Value] = rows.map { row in
            guard case var .record(fields) = row else { return row }
            let hasLeft = !(fields["left"]?.asString ?? "").isEmpty, style = fields["style"]?.asString ?? ""
            var text = fields["right"]?.text ?? ""
            var spans: [Value] = [fields["span"] ?? .record(["text": .string(text), "color": .string(fields["color"]?.asString ?? "text"), "size": .double(13)])]
            if style == "comment" {
                text = comment?.string("text") ?? ""
                spans = CustomEmoji.spans(text, comment?.objects("entities") ?? [])
            } else if style == "affiliate" {
                spans = StarsFormat.markdown(text, weight: "medium").map { span in
                    guard case var .record(fields) = span, fields["link"] != nil else { return span }
                    fields["link"] = .string("affiliate")
                    return .record(fields)
                }
                text = StarsFormat.plain(spans)
            }
            var width = (hasLeft ? 300 - left : 300) - 20
            if !(fields["icon"]?.asString ?? "").isEmpty { width -= (fields["iconSize"]?.asDouble ?? 20) + 5 }
            let badge = fields["badgeText"]?.asString ?? "", badgeWidth = badge.isEmpty ? 0 : ChatPaneLibrary.width(badge, .systemFont(ofSize: 11)) + 16
            let natural = ChatPaneLibrary.width(text, font)
            let wrapped = !badge.isEmpty && natural + badgeWidth > width
            let limit = fields["rightLines"]?.asInt ?? 0
            let count = limit == 1 ? 1 : lines(text, width: width - (wrapped ? 0 : badgeWidth))
            let rarity = fields["rarity"].map { value -> String in
                switch value.asString {
                case "rare": return GiftRarity.rare.color!.hex
                case "epic": return GiftRarity.epic.color!.hex
                case "legendary": return GiftRarity.legendary.color!.hex
                case "uncommon": return GiftRarity.uncommon.color!.hex
                default: return "accent"
                }
            }
            fields["leftCaption"] = .null
            fields["height"] = .double(24 + Double(count) * 16 + (wrapped ? 23 : 0))
            fields["rightSpans"] = .list(spans)
            fields["rightA11y"] = .string(text)
            fields["rightCodeHeaders"] = .list([])
            fields["badgeWrapped"] = .bool(wrapped)
            fields["badgeCaption"] = .null
            fields["badgeColor"] = .string(rarity ?? "accent")
            return .record(fields)
        }
        return .record(["tableWidth": .double(300), "tableLeftWidth": .double(left), "rows": .list(result)])
    }

    /// t.me/nft/<name>.
    func link(_ gift: TDObject?) -> String? { gift?.string("name").flatMap { $0.isEmpty ? nil : "https://t.me/nft/" + $0 } }
}

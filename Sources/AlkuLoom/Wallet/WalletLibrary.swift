import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// The wallet on the TON blockchain, to look at: the Mac's wallet.*.loom over TDLib's reading requests.
///
/// Nothing here makes, replaces, restores or deletes a wallet, signs, sends, buys, stakes or connects anything, and nothing
/// asks for the secret phrase or its backup: those requests are not written here (`WalletTests` looks for them), and the
/// Mac's buttons for them are left out of the documents (Mac/patches/wallet.*.patch).
///
/// This file has the state, the requests and the home page; the other windows are in WalletPages.swift, the pictures in
/// WalletArt.swift, the questions to tonapi.io in WalletTokens.swift.
public final class WalletLibrary {
    enum Phase: String { case wallet, empty, creating, failed }

    let stars: StarsLibrary
    public let art: WalletArt
    var account: Account { stars.account }
    var strings: Strings { stars.strings }
    /// Whether this run may ask TDLib about the wallet: demo mode and tests over an invented server, and the user's own run.
    /// Shots of a real account may not.
    public var mayAsk: Bool { gate() }
    public var gate: () -> Bool = { false }
    /// Balance, address or the currency changed (the Settings row).
    public var onBalance: () -> Void = {}

    var phase: Phase?
    private(set) var state: TDObject?
    private(set) var balance: Int64?
    var address: String { state?.string("address") ?? "" }

    // The history.
    private(set) var deals: [WalletDeal] = []
    /// nil: not asked yet; "": the end.
    private(set) var next: String?
    private(set) var isLoading = false, hasFailed = false
    private var continues = false, isStale = false
    private var loadedAt: Int64?
    /// Grows with every new opening: what an older one asked for is dropped.
    private var round = 0

    // NFTs.
    private(set) var nfts: [WalletNft] = []
    private(set) var nftsNext: String?
    private(set) var nftsLoading = false

    private(set) var stake: WalletStake?
    /// Units of a currency for a dollar.
    private(set) var rates: [String: Decimal] = [:]

    // tonapi.io.
    private(set) var assets: [WalletToken]?, moves: [WalletNftMove]?
    private var outsideFailed: Set<String> = []
    private var outsideAsked: Set<String> = []

    var tab = "transactions"
    private var isCollapsed = false
    private weak var home: Modal?
    private var rows: [String: (key: String, value: Value)] = [:]
    var heroes = 0

    public init(stars: StarsLibrary, art: WalletArt) {
        self.stars = stars
        self.art = art
        art.onChange = { [weak self] in self?.changed() }
    }

    func changed() { stars.setNeedsUpdate() }

    // MARK: - Asking TDLib

    private func option(_ name: String) -> TDObject { TDObject(["v": account.store.options[name] ?? NSNull()]) }
    /// TDLib's own word on whether the account may have a wallet.
    public var isAvailable: Bool { option("can_use_ton_wallet").bool("v") }

    /// The one door to the wallet's requests.
    private func ask(_ name: String, _ fields: [String: Any] = [:], _ then: @escaping (TDObject) -> Void) {
        guard mayAsk, isAvailable else { return }
        account.client.send(TDObject(name, fields), completion: then)
    }

    private var isStarted = false
    /// Asks for the wallet's state once; `updateTonWalletState` brings it and keeps it.
    public func start() {
        guard !isStarted, mayAsk, isAvailable else { return }
        isStarted = true
        ask("loadTonWalletState") { [weak self] result in
            guard let self, result.type == "error" else { return }
            self.isStarted = false
            if self.phase == nil { self.phase = .failed }
            self.changed()
        }
    }

    public func apply(_ update: TDObject) {
        switch update.type {
        case "updateTonWalletState":
            guard let state = update.object("state") else { return }
            take(state)
        case "updateOption" where update.string("name") == "can_use_ton_wallet":
            // The store takes the option after this.
            DispatchQueue.main.async { [weak self] in self?.start(); self?.onBalance() }
        default: break
        }
    }

    private func take(_ state: TDObject) {
        let before = (address, balance)
        self.state = state
        balance = state.int("gram_amount") ?? 0
        phase = !address.isEmpty ? .wallet : state.bool("is_being_created") ? .creating : .empty
        if before.0 != address {
            // Another wallet (or the first one): nothing of the old one stays.
            forget()
            if home != nil { load() }
        } else if before.1 != balance, home != nil { reload() }
        art.refresh()
        onBalance()
        changed()
    }

    private func forget() {
        round += 1
        deals = []; next = nil; isLoading = false; hasFailed = false; continues = false; isStale = false; loadedAt = nil
        nfts = []; nftsNext = nil; nftsLoading = false; stake = nil
        assets = nil; moves = nil; outsideFailed = []; outsideAsked = []
        rows = [:]
    }

    /// What the page needs at first.
    private func load() {
        guard phase == .wallet else { return }
        loadDeals()
        loadStake()
        if tab != "transactions" { show(tab) }
    }

    /// The next page of the history.
    func loadDeals() {
        guard phase == .wallet, !isLoading, next != "" else { return }
        request(next ?? "") { [weak self] page in
            guard let self else { return }
            let known = Set(self.deals.map(\.id))
            self.deals += page.deals.filter { !known.contains($0.id) }
            self.next = page.next
        }
    }

    /// The balance changed: the first page again, before what is here.
    private func reload() {
        guard next != nil else { return loadDeals() }
        if isLoading { isStale = true; return }
        request("") { [weak self] page in
            guard let self else { return }
            let known = Set(self.deals.map(\.id)), fresh = page.deals.filter { !known.contains($0.id) }
            if fresh.count == page.deals.count { self.deals = page.deals; self.next = page.next } else { self.deals = fresh + self.deals }
        }
        loadStake()
    }

    private func request(_ offset: String, _ then: @escaping (_ page: (deals: [WalletDeal], next: String)) -> Void) {
        isLoading = true
        let round = round
        ask("getTonWalletTransactions", ["direction": NSNull(), "offset": offset, "limit": 50]) { [weak self] result in
            guard let self, self.round == round else { return }
            self.isLoading = false
            self.hasFailed = result.type != "tonWalletTransactions"
            if !self.hasFailed {
                var seen = Set<String>()
                let deals = result.objects("transactions").map(WalletDeal.init).filter { seen.insert($0.id).inserted }
                then((deals, result.string("next_offset") ?? ""))
                self.balance = result.int("gram_amount") ?? self.balance
                self.loadedAt = self.stars.now()
                self.stars.need(deals.compactMap(\.user))
                self.art.refresh()
                self.onBalance()
            }
            self.changed()
            if self.isStale { self.isStale = false; self.reload() }
        }
        changed()
    }

    func loadNfts() {
        guard phase == .wallet, !nftsLoading, nftsNext != "" else { return }
        nftsLoading = true
        let round = round
        ask("getTonWalletNfts", ["offset": nftsNext ?? "", "limit": 20]) { [weak self] result in
            guard let self, self.round == round else { return }
            self.nftsLoading = false
            if result.type == "tonNfts" {
                let known = Set(self.nfts.map(\.address))
                self.nfts += result.objects("nfts").compactMap(WalletNft.init).filter { !known.contains($0.address) }
                self.nftsNext = result.string("next_offset") ?? ""
            }
            self.changed()
        }
        changed()
    }

    func loadStake() {
        guard phase == .wallet, option("can_use_ton_wallet_staking").bool("v") else { return }
        let round = round
        ask("getTonWalletStakingInfo") { [weak self] result in
            guard let self, self.round == round, result.type == "tonWalletStakingInfo" else { return }
            self.stake = WalletStake(raw: result)
            self.changed()
        }
    }

    func loadRates() {
        guard rates.isEmpty else { return }
        ask("getCurrencyExchangeRates") { [weak self] result in
            guard let self, result.type == "currencyExchangeRates" else { return }
            for rate in result.objects("rates") {
                if let code = rate.string("currency"), let value = rate.double("rate"), value.isFinite, value > 0 { self.rates[code.uppercased()] = Decimal(string: "\(value)") }
            }
            self.art.refresh()
            self.changed()
        }
    }

    // MARK: - Fiat

    static let currencyKey = "wallet.currency"
    var currency: String { LocalSettings.shared.string(Self.currencyKey).flatMap { WalletMoney.currencies.contains($0) ? $0 : nil } ?? "USD" }
    /// Units of the chosen currency for one Gram.
    var rate: Decimal? {
        guard let million = option("million_gram_to_usd_rate").int("v"), million > 0, let units = currency == "USD" ? rates["USD"] ?? 1 : rates[currency] else { return nil }
        return Decimal(million) / 1_000_000 * units
    }
    func fiat(_ nanos: Int64) -> String? { rate.map { WalletMoney.fiat(nanos, $0, WalletMoney.symbol(currency)) } }

    // MARK: - tonapi.io

    private var tokens: WalletTokens? { stars.market?.service.isOpen == true ? stars.market.map { WalletTokens(service: $0.service) } : nil }

    /// Asked when the tab is first opened, not with the page as on the Mac: nobody learns the address before it is needed.
    private func loadOutside(_ tab: String) {
        guard !address.isEmpty, let tokens, outsideAsked.insert(tab).inserted else { return }
        let address = address, round = round
        outsideFailed.remove(tab)
        Task { @MainActor [weak self] in
            do {
                if tab == "assets" {
                    let assets = try await tokens.assets(address)
                    if self?.round == round { self?.assets = assets }
                } else {
                    let moves = try await tokens.moves(address)
                    if self?.round == round { self?.moves = moves }
                }
            } catch {
                guard self?.round == round else { return }
                self?.outsideFailed.insert(tab)
                self?.outsideAsked.remove(tab)
            }
            self?.changed()
        }
    }

    func show(_ tab: String) {
        self.tab = tab
        switch tab {
        case "collectibles": if nftsNext == nil { loadNfts() }
        case "assets", "nftHistory": loadOutside(tab)
        default: break
        }
        changed()
    }

    // MARK: - Settings

    /// settings.root.loom's fields for the row.
    public var settingsFields: [String: Value] {
        guard isAvailable, mayAsk else { return [:] }
        return ["wallet": .bool(true), "walletBalance": .int(Int(balance ?? 0)), "walletAmount": .string(WalletMoney.text(balance ?? 0)), "decimalSeparator": .string(WalletMoney.separator)]
    }

    /// What the own profile's pill shows; nil while the wallet is hidden or unknown.
    public var pillBalance: Int64? { isAvailable && mayAsk && !AlkuGramSwitch.hideWallet.isOn ? balance : nil }

    // MARK: - The home page

    @discardableResult
    public func open(tab: String = "transactions") -> Modal? {
        start()
        round += 1
        isLoading = false; nftsLoading = false; outsideAsked = []; outsideFailed = []
        self.tab = tab
        isCollapsed = false
        deals = []; next = nil; hasFailed = false; continues = false; rows = [:]
        let modal = stars.open("wallet.home", libraries: ["time", "wallet", "walletHome", "walletStaking"], implement: { [weak self] in self?.installHome($0) })
        home = modal
        guard let modal else { return nil }
        let layers = modal.view.hostedLayers
        modal.view.hostedLayers = { [weak self] element in self?.layer(element.style.image) ?? layers?(element) }
        modal.onEmit = { [weak self] name, args in
            if name == "collectible", let address = args.first?.asString { DispatchQueue.main.async { self?.openNft(address) } }
        }
        let scroll = modal.view.onScroll
        modal.view.onScroll = { [weak self, weak modal] element in
            scroll?(element)
            guard let self, let modal else { return }
            // The card leaves the page: the title takes the balance (collapses at 0.6 of the card, comes back at 0.5).
            let card = (modal.width - 40) * 220 / 370 + 12, part = element.scrollOffset.y / card
            let collapsed = !self.address.isEmpty && (self.isCollapsed ? part > 0.5 : part >= 0.6)
            if collapsed != self.isCollapsed { self.isCollapsed = collapsed; self.changed() }
        }
        _ = modal.view.handle("willAppear")
        loadRates()
        load()
        return modal
    }

    func layer(_ name: String) -> LoomHostedLayer? {
        if name == "wallet.card" {
            return art.layer { [weak self] w, h, scale in self.flatMap { $0.art.card($0.card, .current, width: w, height: h, scale) } }
        }
        if name.hasPrefix("wallet.collectible:") {
            let address = String(name.dropFirst(19))
            if let nft = nfts.first(where: { $0.address == address }) { _ = art.has(nft) }
            return art.layer { [weak self] w, _, scale in self?.art.nft(address, side: w, scale) }
        }
        if name == "wallet.notice" || name.hasPrefix("walletDiamond:") || name == "walletAmount.diamond" { return AuthAnimationLayer.make("lottie:wallet_diamond") }
        return nil
    }

    private var card: WalletCard {
        let amount = balance ?? 0
        return WalletCard(balance: WalletMoney.text(amount), unit: "GRAM", fiat: fiat(amount) ?? "", name: stars.name(account.store.myId), address: address)
    }

    func action(_ libraries: LoomLibraries, _ name: String, _ body: @escaping (WalletLibrary, [Value], LoomCall) -> Void) {
        libraries.implementAction(name) { [weak self] args, call in
            if let self { body(self, args, call) }
            call.reply()
        }
    }

    /// Opens a window once the click is over.
    func later(_ body: @escaping (WalletLibrary) -> Void) { DispatchQueue.main.async { [weak self] in if let self { body(self) } } }

    private func installHome(_ libraries: LoomLibraries) {
        installWallet(libraries)
        installStaking(libraries)
        stars.source(libraries, "walletHome.state") { [weak self] _ in self?.homeState() ?? .null }
        stars.source(libraries, "walletHome.cardCollapsed") { [weak self] _ in .bool(self?.isCollapsed == true) }
        libraries.implementSource("walletHome.shimmer") { _, call, emit in
            emit(.bool(false))
            // The Mac's own timing hangs on its opening flight; here the light runs over the button once.
            call.send("shimmerPlay", [.double(0.6), .double(1.2)])
            return {}
        }
        libraries.implement("walletHome.menu") { [weak self] _ in self?.menu() ?? .null }
        action(libraries, "walletHome.setCardDesign") { me, args, _ in
            LocalSettings.shared.set(WalletCardDesign.key, args.first?.asString ?? "")
            me.art.refresh()
        }
        action(libraries, "walletHome.setCurrency") { me, args, _ in
            LocalSettings.shared.set(WalletLibrary.currencyKey, args.first?.asString ?? "USD")
            me.rows = [:]
            me.art.refresh()
            me.changed()
        }
        action(libraries, "walletHome.selectTab") { me, args, _ in me.show(args.first?.asString ?? "transactions") }
        action(libraries, "walletHome.loadMoreIfNeeded") { me, _, _ in
            if me.tab == "collectibles" { if me.nftsNext?.isEmpty == false { me.loadNfts() } } else if me.tab == "transactions", !me.hasFailed, me.continues || (me.next != nil && me.shownDeals.isEmpty) {
                // By itself after Show More, and past a page of dust alone.
                me.loadDeals()
            }
        }
        action(libraries, "walletHome.loadMore") { me, _, _ in if me.tab == "collectibles" { me.loadNfts() } else { me.loadDeals() } }
        action(libraries, "walletHome.showMoreTransactions") { me, _, _ in me.continues = true; me.loadDeals() }
        action(libraries, "walletHome.receive") { me, _, _ in me.later { $0.openReceive() } }
        action(libraries, "walletHome.openInfo") { me, _, _ in me.later { $0.openInfo() } }
        action(libraries, "walletHome.openTransaction") { me, args, _ in
            let id = args.first?.text ?? ""
            me.later { $0.openDeal(id) }
        }
        action(libraries, "walletHome.openStaking") { me, args, _ in
            me.later { $0.openStaking(mode: args.first?.asString ?? "position", amount: args.count > 1 ? args[1] : .null, closes: args.count > 2 ? args[2] : .null) }
        }
    }

    func menu() -> Value {
        let design = WalletCardDesign.current.id
        return .record([
            "phase": .string(phase?.rawValue ?? ""), "selectedCurrency": .string(currency),
            "currencies": .list(WalletMoney.currencies.map { .record(["code": .string($0), "name": .string(Self.currencyName($0))]) }),
            "alkuDesignTitle": .string(alkuL("Дизайн карты", "Card Design")),
            "alkuDesigns": .list(WalletCardDesign.all.map { .record(["title": .string($0.title), "id": .string("alkuDesign:" + $0.id), "checked": .bool($0.id == design)]) }),
        ])
    }

    static func currencyName(_ code: String) -> String {
        let name = Locale(identifier: Strings.shared.language).localizedString(forCurrencyCode: code) ?? code
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    /// The history's visible lines.
    var shownDeals: [WalletDeal] { deals.filter(\.isShown) }

    func homeState() -> Value {
        let ready = phase != nil, isWallet = phase == .wallet
        var notice = ("", "")
        switch phase {
        case .empty:
            notice = (alkuL("На этом аккаунте нет кошелька", "This account has no wallet"),
                      alkuL("AlkuGram для Linux только показывает кошелёк. Создайте или восстановите его в AlkuGram на другом устройстве, и он появится здесь.",
                            "AlkuGram for Linux only shows a wallet. Create or restore one in AlkuGram on another device, and it will appear here."))
        case .creating: notice = (alkuL("Кошелёк создаётся", "Your wallet is being created"), strings("Wallet.Controller.SettingUp"))
        case .failed: notice = (alkuL("Кошелёк недоступен", "The wallet is unavailable"), alkuL("Не удалось загрузить кошелёк. Откройте страницу ещё раз позже.", "Couldn’t load the wallet. Open the page again later."))
        case .wallet, nil: break
        }
        func empty(_ tab: String, _ text: String) -> Value {
            .string(outsideFailed.contains(tab) ? alkuL("tonapi.io не ответил. Откройте вкладку ещё раз позже.", "tonapi.io did not answer. Open the tab again later.")
                : tokens == nil ? alkuL("Этот список приходит от tonapi.io, а в этом режиме AlkuGram никого не спрашивает.", "This list comes from tonapi.io, and AlkuGram asks nobody in this mode.") : text)
        }
        let isClosed = tokens == nil
        return .record([
            "ready": .bool(ready), "phase": .text(phase?.rawValue), "hasAddress": .bool(!address.isEmpty), "walletAddress": .text(address.nonEmpty),
            "balanceText": .text(isWallet ? WalletMoney.text(balance ?? 0) : nil), "fiatText": .text(isWallet ? fiat(balance ?? 0) : nil),
            "accentLightness": .double(stars.palette().accent.lightness), "tab": .string(tab),
            "notice": .string(notice.1), "noticeTitle": .string(notice.0),
            "collectibles": .list(nfts.map { .string($0.address) }), "hasCollectibles": .bool(!nfts.isEmpty), "hasGifts": .bool(nfts.contains { $0.kind == .gift }),
            "canLoadMoreCollectibles": .bool(isWallet && nftsNext != ""), "refreshingCollectibles": .bool(nftsLoading && nfts.isEmpty), "loadingMoreCollectibles": .bool(nftsLoading && !nfts.isEmpty),
            "collectiblesEmpty": .string(alkuL("В этом кошельке нет NFT", "This wallet has no NFTs")),
            "transactions": .list(shownDeals.map(row)), "canLoadMore": .bool(isWallet && next != ""), "loadingMore": .bool(isLoading), "continuousLoading": .bool(continues && !hasFailed && next != ""),
            "hasPendingEffects": .bool(false), "transferStars": .list([]), "transferSheen": .record(["times": .list([]), "x": .list([]), "o": .list([])]),
            "minimumAmount": .string(WalletMoney.text(WalletDeal.dust)), "freeTransfers": .int(freeTransfers),
            "alkuAssetsTitle": .string(alkuL("Активы", "Assets")), "alkuNftHistoryTitle": .string("NFT"),
            "alkuAssetsEmpty": empty("assets", alkuL("Других токенов нет", "No other tokens")), "alkuNftHistoryEmpty": empty("nftHistory", alkuL("Переводов NFT ещё не было", "No NFT transfers yet")),
            "alkuAssetsLoaded": .bool(assets != nil || isClosed || outsideFailed.contains("assets")), "alkuNftHistoryLoaded": .bool(moves != nil || isClosed || outsideFailed.contains("nftHistory")),
            "alkuAssets": .list((assets ?? []).enumerated().map { i, token in
                .record(["id": .string("\(i)" + token.address), "symbol": .string(token.symbol), "name": .string(token.name.nonEmpty ?? token.symbol), "amount": .string(WalletMoney.short(token.amount) + " " + token.symbol),
                         "usd": .text(token.usd.map { WalletMoney.fiat($0, "$") }), "image": .null, "letter": .string(String(token.symbol.prefix(1)).uppercased()), "url": .string("https://gram.org/address/" + (TonAddress.friendly(token.address) ?? token.address))])
            }),
            "alkuNftHistory": .list((moves ?? []).enumerated().map { i, move in
                .record(["id": .string("\(i)" + move.hash), "incoming": .bool(move.incoming), "title": .string(move.name),
                         "subtitle": .string((move.incoming ? alkuL("от ", "from ") : alkuL("кому: ", "to ")) + (move.peerName?.nonEmpty ?? TonAddress.short(move.peer))),
                         "collection": .string(move.collection), "date": .string(StarsFormat.mediumDate(move.date)), "url": .string("https://gram.org/tx/" + move.hash)])
            }),
        ])
    }

    var freeTransfers: Int { Int(option("ton_wallet_gasless_transfer_daily_count_max").int("v") ?? 0) }

    // MARK: - A row (walletHomeTransactionRecord)

    func text(_ key: String, _ values: String...) -> String { StarsFormat.fill(strings("Wallet.TransactionRowItem." + key), values: values) }

    func title(_ action: WalletDeal.Action) -> String {
        switch action {
        case .bought: return text("Purchased")
        case .sold: return text("Sold")
        case .delisted: return text("RemovedFromSale")
        case let .priced(old, new):
            let price = WalletMoney.text(new, digits: nil)
            return old.map { text("Repriced", WalletMoney.text($0, digits: nil), price) } ?? text("PutOnSaleFor", price)
        case .offerSent: return text("OfferSent")
        case .offerAccepted: return text("OfferAccepted")
        case .offerCancelled: return text("OfferCancelled")
        case .offerDeclined: return text("OfferDeclined")
        case .offerExpired: return text("OfferExpired")
        }
    }

    func kindTitle(_ kind: WalletNft.Kind) -> String {
        text(["gift": "CollectibleGift", "username": "Username", "anonymousNumber": "AnonymousNumber"][kind.rawValue] ?? "Collectible")
    }

    /// Whom the line is with: the words, or an address in three groups.
    func party(_ deal: WalletDeal) -> (title: String, address: String?) {
        if let user = deal.user { return (stars.name(user).nonEmpty ?? text("TelegramUser"), nil) }
        if let provider = deal.provider { return (text(provider == "MoonPay" ? "CardTopUp" : "CryptoTopUp"), nil) }
        if deal.isTelegramGift { return (text("Telegram"), nil) }
        if deal.offer != nil, let action = deal.action { return (title(action), nil) }
        if !deal.domain.isEmpty { return (deal.domain, nil) }
        let address = TonAddress.friendly(deal.address) ?? deal.address
        if !address.isEmpty { return (TonAddress.short(address), address.count > 12 ? address : nil) }
        if deal.staking != nil { return ("", nil) }
        return (deal.action.map { deal.isGiftRow ? text("OnChainGift") : title($0) } ?? text("UnknownAddress"), nil)
    }

    func row(_ deal: WalletDeal) -> Value {
        let name = deal.user.map { stars.name($0) } ?? "", picture = deal.nft.map { art.name($0) } ?? ""
        let avatar = deal.user.map { stars.avatar($0, 40) } ?? "", key = "\(name)|\(picture)|\(avatar)|\(strings.language)"
        if let kept = rows[deal.id], kept.key == key { return kept.value }
        let value = makeRow(deal, picture: picture, avatar: avatar)
        rows[deal.id] = (key, value)
        return value
    }

    private func makeRow(_ deal: WalletDeal, picture: String, avatar: String) -> Value {
        let gift = deal.isGiftRow, party = party(deal), isIn = deal.way == .incoming
        let isRepriced = deal.isRepriced, showsPrice: Bool = { if case .priced = deal.action { return true } else { return false } }()
        var subtitle = ""
        if deal.staking == nil, deal.way != .unknown {
            subtitle = deal.nft != nil ? text(isIn ? "IncomingCollectible" : "OutgoingCollectible") : deal.user != nil ? text(isIn ? "IncomingTransfer" : "OutgoingTransfer") : text(isIn ? "Deposit" : "Withdrawal")
        }
        if let provider = deal.provider { subtitle = provider }
        if deal.isTelegramGift, deal.ownProfile { subtitle = text(isIn ? "MovedFromProfile" : "MovedToProfile") }
        if let action = deal.action { subtitle = showsPrice ? title(action) : text("OnChainGift") }
        if deal.isKeyChange { subtitle = text("KeyUpdate") }
        let shownSubtitle = deal.isFailed ? text("Failed") : subtitle

        var color = deal.isFailed ? "red" : isIn ? "green" : "text"
        let sign = deal.isKeyChange ? "–" : deal.way == .unknown || (deal.action != nil && deal.amount == 0) ? "" : isIn ? "+" : "–"
        let exchange = deal.isExchange, gotGift = deal.nftWay == .incoming
        let showsGrams = deal.offer != nil || deal.nft == nil || (deal.action != nil && (!gift || exchange || isRepriced))
        var amount = "", icon = ""
        if deal.staking != nil || isRepriced || (exchange && deal.amount == 0) {
        } else if !showsGrams {
            let way = gift ? deal.nftWay : deal.way
            amount = text(way == .incoming ? "IncomingItem" : "OutgoingItem")
            if gift { color = way == .incoming ? "green" : "text" } else if way != .incoming { color = "secondary" }
            icon = "walletHome:asset:Wallet_TransactionCollectible" + Self.suffix(color)
        } else {
            let nanos = deal.isKeyChange ? Int64(clamping: deal.amount.magnitude + deal.fee.magnitude) : Int64(clamping: deal.amount.magnitude)
            amount = sign + WalletMoney.text(nanos, digits: deal.action != nil ? nil : deal.isKeyChange ? 5 : 3)
            icon = "walletHome:asset:Wallet_TransactionGram" + (deal.isFailed ? ":red" : "")
        }
        let parts = WalletMoney.parts(amount)
        let count = exchange ? text(gotGift ? "IncomingItem" : "OutgoingItem") : "", countColor = gotGift ? "green" : "text"

        var name = "", about = ""
        if let nft = deal.nft {
            name = nft.name
            if isRepriced, case let .priced(_, new) = deal.action { about = text("RepricedTo", WalletMoney.text(new, digits: nil)) } else if let action = deal.action { about = title(action) } else if gift {
                about = deal.isTelegramGift && deal.ownProfile ? subtitle : text(deal.nftWay == .incoming ? "Received" : "Sent")
            } else { about = kindTitle(nft.kind) }
        }
        var picturedAs = avatar
        if deal.isKeyChange { picturedAs = "walletHome:avatar:keyChange" } else if deal.provider != nil { picturedAs = "walletHome:avatar:onramp" } else if avatar.isEmpty {
            let way = exchange ? (gotGift ? WalletDeal.Way.outgoing : .incoming) : gift ? deal.nftWay : deal.way
            picturedAs = "walletHome:avatar:" + (way == .incoming ? "incoming" : way == .outgoing ? "outgoing" : "unknown") + (exchange && way != .unknown ? ":exchange" : "")
        }

        // The Mac's measures of a row 360 points wide.
        func width(_ text: String, _ size: CGFloat) -> Double { Double(ChatPaneLibrary.width(text, .systemFont(ofSize: size, weight: .semibold))) }
        let spacing = deal.nft != nil ? 1.0 : 3.0, line = 360.0 - 14 - 40 - 10 - 14
        let zone = max(width(parts.whole, 15) + width(parts.fraction, 12), width(count, 15)) + spacing + 18
        let titleWidth = max(0, line - zone - 12), chipWidth = max(0, line - (exchange ? zone + 8 : 0))
        let tall = Double(stars.lines(about, width: chipWidth - 58, weight: gift ? .semibold : .regular)) * 16
        let groups = party.address.map { [String($0.prefix(4)), String($0.dropFirst(4).prefix(2)) + String($0.suffix(6).prefix(2)), String($0.suffix(4))] } ?? []
        let date = StarsFormat.fullDate(deal.date)
        let spoken = [gift ? "" : shownSubtitle, gift ? count : "", amount, name, gift ? about : "", date].filter { !$0.isEmpty }.joined(separator: ", ")
        return .record([
            "id": .string("tx_" + deal.id), "tx": .string(deal.id), "stakingAction": .number(deal.staking.map { Int64($0.rawValue) }), "rawAmount": .int(Int(deal.amount)),
            "title": .string(party.title), "chip": .list(groups.map(Value.string)), "chipScale": .double(min(14.0 / 17, titleWidth / 152)), "chipMuted": .bool(gift),
            "subtitle": .string(deal.staking != nil && !deal.isFailed ? "" : shownSubtitle), "subtitleLines": .int(showsPrice ? 99 : 1), "titleWidth": .double(titleWidth),
            "failed": .bool(deal.isFailed), "pending": .bool(false), "date": .string(date), "sending": .string(text("Sending")), "avatar": .string(picturedAs),
            "integral": .string(parts.whole), "fraction": .string(parts.fraction), "amountColor": .string(color), "amountIcon": .string(icon), "iconSpacing": .double(spacing),
            "hasGiftCount": .bool(exchange), "giftCount": .string(count), "giftCountColor": .string(countColor), "giftCountIcon": .string(exchange ? "walletHome:asset:Wallet_TransactionCollectible" + Self.suffix(countColor) : ""),
            "leadsWithGrams": .bool(exchange && !gotGift), "gift": .bool(gift), "hasCollectible": .bool(deal.nft != nil),
            "collectibleTitle": .string(name), "collectibleSubtitle": .string(about), "collectibleSubtitleLines": .int(showsPrice ? 99 : 1), "collectibleImage": .string(picture),
            "chipWidth": .double(chipWidth), "chipHeight": .double(max(44, 28 + tall)), "accessibilityLabel": .string(party.title), "accessibilityValue": .string(spoken), "fx": .null,
        ])
    }

    private static func suffix(_ color: String) -> String { ["green": ":green", "red": ":red", "text": ":text", "secondary": ":gray"][color] ?? "" }

    // MARK: - Withdrawals of a stake

    /// The withdrawals still on their way: TDLib tells their sum only, so one alone has the whole of it.
    func withdrawals() -> [(id: String, amount: Int64?)] {
        guard let stake, stake.pending > 0 else { return [] }
        let waiting = deals.prefix { $0.staking != .withdrawal }.filter { $0.staking == .request && !$0.isFailed }
        return waiting.map { ($0.id, waiting.count == 1 ? stake.pending : nil) }
    }

    func stakingState() -> Value {
        guard let stake else { return .null }
        let withdrawals = withdrawals()
        return .record([
            "available": .bool(true), "balance": .int(Int(balance ?? 0)), "fiatRate": .text(rate.map { "\($0)" }), "fiatCurrency": .string(WalletMoney.symbol(currency)), "separator": .string(WalletMoney.separator), "depositReserve": .int(0),
            "info": .record(["halted": .bool(stake.raw.bool("is_halted")), "depositsClosed": .bool(stake.raw.bool("are_deposits_closed")), "apr": .double(stake.rate), "staked": .int(Int(stake.staked)),
                             "available": .int(Int(stake.available)), "pending": .int(Int(stake.pending)), "closesAt": .int(Int(stake.closes))]),
            "withdrawals": .record(Dictionary(withdrawals.map { ($0.id, .record(["amount": .number($0.amount), "closesAt": .int(Int(stake.closes))])) }, uniquingKeysWith: { $1 })),
            "withdrawalAmounts": .list(withdrawals.map { .number($0.amount) }), "historyAt": .number(loadedAt),
            "elsewhere": .string(alkuL("Внести или вывести Gram из стейкинга можно в AlkuGram на другом устройстве.", "To stake or withdraw Grams, use AlkuGram on another device.")),
        ])
    }

    /// The NFTs' and the deals' lists for the windows.
    func deal(_ id: String) -> WalletDeal? { deals.first { $0.id == id } }
}

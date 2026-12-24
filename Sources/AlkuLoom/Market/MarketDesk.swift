import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient

/// What the app's windows show of the markets and explorers, over one `MarketService`. Every figure stands with its source and
/// the time it was read. Nothing is asked before the window that shows it opens. As on the
/// Mac, a gift's prices and a number's owner have a switch; an NFT's owner and the price of a purchase's day have none.
public final class MarketDesk {
    public let service: MarketService
    let gifts: GiftMarket, owners: Owners, rates: PurchaseRate
    /// Something came for a profile's rows.
    public var onProfile: () -> Void = {}

    private enum Prices { case info(GiftMarketInfo), failed(MarketService.Failure?, Date) }
    /// By the gift's name.
    private var prices: [String: Prices] = [:]
    private var asking: Set<String> = []

    public init(account: Account, service: MarketService) {
        self.service = service
        gifts = GiftMarket(account: account, service: service)
        owners = Owners(service: service)
        rates = PurchaseRate(service: service)
    }

    /// One of the switches was turned: what it brought goes, a sign-in with it.
    public func settingsChanged() {
        if !service.may(.giftMarketPrices) { prices = [:] }
        if !service.may(.showNumberOwnerWallet) { numbers = [:]; askedNumbers = [] }
        if !service.maySignIn { gifts.signIn.forget() }
    }

    // MARK: - A gift's window

    /// A collectible's window opened.
    func look(at gift: TDObject, wanted: @escaping () -> Bool, changed: @escaping () -> Void) {
        let name = gift.string("name") ?? ""
        if service.may(.giftMarketPrices), !name.isEmpty, !asking.contains(name) {
            asking.insert(name)
            let asked = GiftMarket.Gift(collection: gift.string("title") ?? "", number: Int(gift.int("number") ?? 0), model: gift.object("model")?.string("name"), backdrop: gift.object("backdrop")?.string("name"))
            Task { @MainActor in
                do { prices[name] = try await gifts.info(asked, wanted: wanted).map(Prices.info) } catch {
                    // A switch turned off meanwhile is no failure to tell of.
                    switch error as? MarketService.Failure {
                    case .notAllowed, .switchedOff: prices[name] = nil
                    default: prices[name] = .failed(error as? MarketService.Failure, service.now())
                    }
                }
                asking.remove(name)
                if !service.may(.giftMarketPrices) { prices[name] = nil }
                changed()
            }
        }
        if service.may(nil), let address = Self.unowned(gift), nfts[address] == nil {
            Task { @MainActor in
                guard let owner = try? await owners.nft(address) else { return }
                nfts[address] = owner
                changed()
            }
        }
    }

    private func info(_ gift: TDObject) -> GiftMarketInfo? {
        guard service.may(.giftMarketPrices), case let .info(info)? = prices[gift.string("name") ?? ""] else { return nil }
        return info
    }

    /// Why there are no prices.
    static func reason(_ failure: MarketService.Failure?) -> String {
        switch failure {
        case .proxy: return alkuL("не спрошены: через этот прокси проходит только Telegram", "not asked: this proxy carries only Telegram")
        case .busy, .tooMany: return alkuL("просят подождать", "ask to wait")
        case .refused(let status): return alkuL("отказали", "refused") + " (\(status))"
        default: return alkuL("не ответили", "did not answer")
        }
    }

    static func span(_ text: String, size: Double = 13, color: String = "text", weight: String? = nil, link: String? = nil) -> Value {
        var fields: [String: Value] = ["text": .string(text), "size": .double(size), "color": .string(color)]
        if let weight { fields["weight"] = .string(weight) }
        if let link { fields["link"] = .string(link) }
        return .record(LoomRecord(fields))
    }

    /// The model's or the backdrop's name with the cheapest listing beside it; nil without one.
    func floor(_ part: String, of gift: TDObject) -> [Value]? {
        guard let info = info(gift), let floor = part == "model" ? info.modelFloor : part == "backdrop" ? info.backdropFloor : nil else { return nil }
        var spans = [Self.span(gift.object(part)?.string("name") ?? "")]
        if part == "backdrop", let color = GiftArt.Look(gift)?.center { spans.append(Self.span("  ●", color: color.hex)) }
        return spans + [Self.span("  " + alkuL("от\u{a0}", "from\u{a0}") + MarketFormat.ton(floor), size: 12, color: "secondary")]
    }

    struct Row { var id: String, left: String, spans: [Value] }

    /// The rows in place of Telegram's "Value": the estimate, its range, this gift's listing, the week's sales, the market, the source.
    func rows(for gift: TDObject) -> [Row] {
        guard service.may(.giftMarketPrices), let known = prices[gift.string("name") ?? ""] else { return [] }
        let grey = "secondary"
        guard case let .info(info) = known else {
            guard case let .failed(failure, date) = known else { return [] }
            return [Row(id: "alkuMarketFailed", left: alkuL("Маркеты", "Markets"), spans: [Self.span(Self.reason(failure), color: grey), Self.span("  " + MarketFormat.time(date), size: 12, color: grey)])]
        }
        guard let estimate = info.estimate ?? info.collectionFloor else { return [] }
        var value = [Self.span("≈" + MarketFormat.ton(estimate))]
        if let rate = info.usdRate { value.append(Self.span("  " + MarketFormat.usd(estimate, rate: rate), size: 12, color: grey)) }
        var rows = [Row(id: "alkuMarketValue", left: Strings.shared("StarGift.Value.Row.Label", fallback: "Value"), spans: value)]
        if let valuation = info.valuation, let range = valuation.range {
            rows.append(Row(id: "alkuValueRange", left: alkuL("Диапазон", "Range"), spans: [Self.span(MarketFormat.range(range))] + (valuation.lowConfidence ? [Self.span("  " + alkuL("мало данных", "few sales"), size: 12, color: grey)] : [])))
        }
        if let price = info.listedPrice, let market = info.listedMarket {
            rows.append(Row(id: "alkuListed", left: alkuL("Выставлен", "Listed"), spans: [Self.span(market.rawValue + " · " + MarketFormat.ton(price))]))
        }
        if let median = info.salesMedian, info.salesCount > 0 {
            rows.append(Row(id: "alkuSales", left: alkuL("Сделки, 7 дн.", "Sales, 7 days"), spans: [
                Self.span(alkuL("медиана ", "median ") + MarketFormat.ton(median)),
                Self.span("  \(info.salesAreOfBackdrop ? alkuL("фон", "backdrop") : alkuL("модель", "model"))\u{a0}·\u{a0}\(info.salesCount >= 20 ? "20+" : "\(info.salesCount)")", size: 12, color: grey),
            ]))
        }
        rows.append(Row(id: "alkuMarket", left: alkuL("Маркет", "Market"), spans: [Self.span(alkuL("Открыть в ", "Open in ") + info.marketToOpen.rawValue, color: "accent", weight: "medium", link: info.marketURL)]))
        rows.append(Row(id: "alkuSource", left: alkuL("Источник", "Source"), spans: [
            Self.span(info.sources.map(\.title).joined(separator: ", ") + " · " + MarketFormat.time(info.date ?? service.now()), size: 12, color: grey),
            Self.span("\n" + alkuL("Оценка AlkuGram, не совет", "AlkuGram's estimate, not advice"), size: 12, color: grey),
        ]))
        return rows
    }

    // MARK: - A gift NFT's owner

    /// By the NFT's address.
    private var nfts: [String: (address: String, date: Date)] = [:]

    /// The NFT's address when Telegram names the NFT itself as its owner, as it does for some.
    static func unowned(_ gift: TDObject) -> String? {
        guard let owner = gift.string("owner_address"), let address = gift.string("gift_address"), !owner.isEmpty, !address.isEmpty, TonAddress.isSame(owner, address) else { return nil }
        return address
    }

    /// The owner tonapi.io names, and where and when that was read.
    func owner(of gift: TDObject) -> (address: String, note: Value)? {
        guard let address = Self.unowned(gift), let owner = nfts[address] else { return nil }
        return (owner.address, Self.span("  " + MarketService.Site.tonapi.title + ", " + MarketFormat.time(owner.date), size: 12, color: "secondary"))
    }

    // MARK: - A +888 number's owner

    private var numbers: [String: NumberOwner] = [:], askedNumbers: Set<String> = []

    /// The profile's row under an anonymous number: its label, the text and what is copied. Asks once per number and launch.
    func numberRow(_ phone: String, usernames: [String]) -> (label: String, value: String, copy: String)? {
        guard service.may(.showNumberOwnerWallet), phone.hasPrefix("888") else { return nil }
        guard let owner = numbers[phone] else {
            if askedNumbers.insert(phone).inserted {
                Task { @MainActor in
                    guard let owner = try? await owners.number(phone), service.may(.showNumberOwnerWallet) else { return }
                    numbers[phone] = owner
                    onProfile()
                }
            }
            return nil
        }
        let source = MarketService.Site.fragment.title + (owner.address == nil ? "" : ", " + MarketService.Site.toncenter.title) + ", " + MarketFormat.time(owner.date)
        return (owner.label(usernames: usernames), owner.address.map { TonAddress.short($0) + " · " + source } ?? source, owner.address ?? owner.label(usernames: usernames))
    }

    // MARK: - The price on the day of the purchase

    /// By the hour; nil inside: asked, not known.
    private var hours: [Int64: Double?] = [:]

    /// "$263.50, TON rate then $5.43 (KuCoin)" for a `collectibleItemInfo`; nil until it is known (then `changed` is called), and for other coins.
    func purchasePrice(_ info: TDObject, changed: @escaping () -> Void) -> String? {
        let coin = info.string("cryptocurrency").flatMap { $0.isEmpty ? nil : $0 } ?? "TON"
        guard service.may(nil), ["TON", "GRAM"].contains(coin), let date = info.int("purchase_date"), date > 0, let amount = info.int("cryptocurrency_amount"), amount > 0 else { return nil }
        let hour = PurchaseRate.hour(date)
        guard let known = hours[hour] else {
            hours[hour] = .some(nil)
            Task { @MainActor in
                guard let rate = try? await rates.rate(at: hour) else { return }
                hours[hour] = rate
                changed()
            }
            return nil
        }
        guard let rate = known else { return nil }
        let cents = (rate * Double(amount) / 10_000_000).rounded()
        guard cents < 1e15 else { return nil }
        let text = "$" + String(format: rate < 1 ? "%.4f" : "%.2f", rate)
        return ServiceText.money(Int64(cents), "USD") + ", " + alkuL("курс \(coin) тогда \(text)", "\(coin) rate then \(text)") + " (KuCoin)"
    }
}

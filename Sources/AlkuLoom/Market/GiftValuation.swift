import Foundation

/// What the markets say of a collectible gift (AlkuGramGiftMarketInfo on the Mac). Prices are in TON.
struct GiftMarketInfo: Equatable {
    /// The cheapest listing of this model, and of this backdrop, in the collection: the lower of the two markets.
    var modelFloor: Double?, backdropFloor: Double?
    /// The cheapest other listing with both.
    var modelBackdropFloor: Double?
    /// This very gift's price when it is listed, and where.
    var listedPrice: Double?, listedMarket: GiftMarketplace?
    var valuation: GiftValuation?
    /// The last 7 days' sales the estimate leans on: of this backdrop when it carries a premium, else of this model.
    var salesMedian: Double?, salesCount = 0, salesAreOfBackdrop = false
    /// Dollars a coin, now.
    var usdRate: Double?
    var collectionFloor: Double?
    var modelFloorMarket: GiftMarketplace?, portalsCollection: String?
    /// Who answered, and when the oldest of these answers came.
    var sources: [MarketService.Site] = [], date: Date?

    /// Where this gift is listed, else where its model is cheapest.
    var marketToOpen: GiftMarketplace { listedMarket ?? modelFloorMarket ?? .portals }
    /// Portals' links open a collection; MRKT's name one listing or nothing.
    var marketURL: String {
        switch marketToOpen {
        case .portals: return "https://t.me/portals?startapp" + (portalsCollection.flatMap { $0.isEmpty ? nil : "=collection-" + $0 } ?? "")
        case .mrkt: return "https://t.me/mrkt?startapp"
        }
    }
    var estimate: Double? { valuation?.value ?? [modelFloor, backdropFloor].compactMap { $0 }.max() }
    var isEmpty: Bool {
        modelFloor == nil && backdropFloor == nil && modelBackdropFloor == nil && listedPrice == nil && valuation == nil && collectionFloor == nil
    }
}

enum GiftMarketplace: String { case portals = "Portals", mrkt = "MRKT" }

struct GiftSale: Equatable {
    var price: Double, time: Double, number: Int
    var model: String?, backdrop: String?

    /// Both markets' sales, newest first; one that both report (same gift, price and minute) counts once.
    static func merged(_ sales: [GiftSale]) -> [GiftSale] {
        sales.sorted { $0.time > $1.time }.reduce(into: []) { result, sale in
            let known = result.contains { $0.number == sale.number && sale.number != 0 && abs($0.time - sale.time) < 120 && abs($0.price - sale.price) <= 0.01 * max($0.price, sale.price) }
            if !known { result.append(sale) }
        }
    }
}

/// A gift's estimated sale price: `alkuGramValuate`, with the Mac's numbers (calibrated on Portals' sales of December 2026).
/// An ordinary model sells at the median of its backdrop's recent sales; a model's premium over the collection's floor carries
/// over with a quarter off, as floors are what is asked; a black, grey or white model on a black backdrop sells higher still.
struct GiftValuation: Equatable {
    var value: Double
    /// Set when the estimate is uncertain enough to say so.
    var range: ClosedRange<Double>?
    var lowConfidence: Bool

    struct Input {
        var collectionFloor: Double?, modelFloor: Double?
        var backdrop: String?
        /// The cheapest other listing with this backdrop; with this model and backdrop.
        var backdropAsk: Double?, comboAsk: Double?
        /// Newest first.
        var backdropSales: [GiftSale] = [], comboSales: [GiftSale] = [], modelSales: [GiftSale] = []
        /// Every model's floor by its plain name.
        var modelFloors: [String: Double] = [:]
        var monochrome = false
        var now: Double
    }

    static func premium(modelFloor: Double?, collectionFloor: Double) -> Double {
        guard let modelFloor, collectionFloor > 0 else { return 1 }
        return min(4, max(1, modelFloor / collectionFloor / 1.25))
    }

    static func median(_ values: [Double]) -> Double? {
        let sorted = values.sorted(), middle = sorted.count / 2
        guard !sorted.isEmpty else { return nil }
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    init?(_ input: Input) {
        guard let floor = input.collectionFloor ?? input.modelFloor ?? input.backdropAsk, floor > 0 else { return nil }
        let day = 86400.0, now = input.now, modelFloor = input.modelFloor
        let ratio = max(1, (modelFloor ?? floor) / floor), backdrop = MarketFormat.plain(input.backdrop ?? "")

        // The backdrop's own price: its last sales, each brought to an ordinary model.
        let recent = input.backdropSales.filter { now - $0.time <= 7 * day }.prefix(5).map { sale in
            sale.price / Self.premium(modelFloor: sale.model.flatMap { input.modelFloors[MarketFormat.plain($0)] }, collectionFloor: floor)
        }
        var base: Double?, fromSales = false
        if recent.count >= 3, let median = Self.median(Array(recent)) {
            base = input.backdropAsk.map { min($0, median) } ?? median
            fromSales = true
        } else if let ask = input.backdropAsk { base = ask * 0.95 }

        var value: Double, error: Double, low = false
        if let base, base / floor >= 1.3 {
            value = base * Self.premium(modelFloor: modelFloor, collectionFloor: floor)
            let boost = input.monochrome ? ["black": 1.5, "onyxblack": 1.25][backdrop] : nil
            value *= boost ?? 1
            error = ratio < 1.15 ? 0.06 : ratio < 1.5 ? 0.12 : ratio < 2 ? 0.3 : 0.5
            if boost != nil { error = max(error, 0.5) }
            // Earlier sales of the very combination predict the next one twice as well as the formula.
            let combo = input.comboSales.filter { now - $0.time <= 14 * day }.prefix(3).map(\.price)
            if let median = Self.median(Array(combo)), median > 0 {
                let weight = Double(combo.count) / Double(combo.count + 1)
                value = exp(log(value) * (1 - weight) + log(median) * weight)
                if combo.count >= 2 { error = min(error, 0.15) }
            } else if boost != nil || ratio >= 5 { low = true }
            if !fromSales {
                low = true
                error = max(error, 0.15)
            }
            if let ask = input.comboAsk { value = min(value, ask) }
        } else {
            // An ordinary backdrop: the model's floor, pulled to what the model sold for lately.
            let base = modelFloor ?? floor
            let recent = input.modelSales.filter { now - $0.time <= 7 * day && !["black", "onyxblack"].contains(MarketFormat.plain($0.backdrop ?? "")) }.prefix(5).map(\.price)
            if recent.count >= 3, let median = Self.median(Array(recent)) {
                value = max(floor, min(base, median * 1.05))
                error = ratio < 1.3 ? 0.05 : 0.15
            } else if ratio >= 1.3 {
                value = max(floor, base * 0.85)
                error = 0.3
                low = ratio >= 2
            } else {
                value = base
                error = 0.05
            }
        }
        guard value.isFinite, value > 0 else { return nil }
        self.value = value
        lowConfidence = low
        if error >= 0.25 || low {
            var upper = value * (1 + error)
            if let ask = input.comboAsk, ask >= value { upper = min(upper, ask) }
            range = (value / (1 + error))...max(upper, value)
        }
    }
}

/// How the markets write names, numbers and dates, and how prices are shown.
enum MarketFormat {
    static func plain(_ name: String) -> String { String(String.UnicodeScalarView(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })) }

    static func number(_ value: Any?) -> Double? {
        let number = (value as? String).flatMap(Double.init) ?? (value as? NSNumber)?.doubleValue
        return number.flatMap { $0.isFinite ? $0 : nil }
    }
    static func positive(_ value: Any?) -> Double? { number(value).flatMap { $0 > 0 ? $0 : nil } }
    /// MRKT's prices are in billionths, a few in whole coins.
    static func mrktTon(_ value: Any?) -> Double? { positive(value).map { $0 >= 1000 ? $0 / 1_000_000_000 : $0 } }
    static func whole(_ value: Any?) -> Int? { number(value).flatMap { Int(exactly: $0.rounded()) } }

    /// ISO 8601 with or without fractions and zone (UTC when it has none), or Unix seconds or milliseconds.
    static func date(_ value: Any?) -> Double? {
        if let raw = number(value) { return raw > 1e11 ? raw / 1000 : raw }
        guard let text = value as? String else { return nil }
        let iso = ISO8601DateFormatter()
        for options in [[.withInternetDateTime, .withFractionalSeconds], .withInternetDateTime] as [ISO8601DateFormatter.Options] {
            iso.formatOptions = options
            if let date = iso.date(from: text) { return date.timeIntervalSince1970 }
        }
        guard text.count >= 19 else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.date(from: String(text.prefix(19)))?.timeIntervalSince1970
    }

    static func ton(_ value: Double) -> String { bare(value) + "\u{a0}TON" }
    static func range(_ range: ClosedRange<Double>) -> String { bare(range.lowerBound) + "–" + ton(range.upperBound) }
    static func usd(_ ton: Double, rate: Double) -> String {
        let usd = ton * rate
        return "~$" + (usd < 100 ? String(format: "%.2f", usd) : decimal(usd, 0...0, Locale(identifier: "en_US")))
    }

    private static func bare(_ value: Double) -> String { decimal(value, 0...(value < 10 ? 2 : value < 1000 ? 1 : 0), Locale(identifier: Strings.shared.language)) }
    private static func decimal(_ value: Double, _ digits: ClosedRange<Int>, _ locale: Locale) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = locale
        (formatter.minimumFractionDigits, formatter.maximumFractionDigits) = (digits.lowerBound, digits.upperBound)
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
    }

    /// "21:08": when an answer came, today; with the day when it is an older one.
    static func time(_ date: Date, now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: Strings.shared.language)
        formatter.dateFormat = Calendar.current.isDate(date, inSameDayAs: now) ? "HH:mm" : "d MMM, HH:mm"
        return formatter.string(from: date)
    }
}

import AlkuCore
import Foundation

/// Amounts of Grams: always whole nanograms (Int64), cut and grouped as text. Only a currency's rate is a fraction, and it
/// is multiplied as a decimal, never as a floating-point number.
enum WalletMoney {
    static var separator: String { Numbers.locale.decimalSeparator ?? "." }

    /// formatTonAmountText: at most `digits` decimals (nil: all nine), without trailing zeros. An amount too small to show
    /// in that many shows whole.
    static func text(_ nanos: Int64, digits: Int? = 2) -> String {
        let magnitude = nanos.magnitude, whole = magnitude / 1_000_000_000
        let all = String(String(magnitude % 1_000_000_000 + 1_000_000_000).dropFirst())
        var fraction = String(all.prefix(max(0, min(9, digits ?? 9))))
        if whole == 0, magnitude > 0, fraction.allSatisfy({ $0 == "0" }) { fraction = all }
        while fraction.last == "0" { fraction.removeLast() }
        return Strings.separated(Int(whole)) + (fraction.isEmpty ? "" : separator + fraction)
    }

    /// "12" and ",34": a row writes the second smaller.
    static func parts(_ text: String) -> (whole: String, fraction: String) {
        guard let point = text.range(of: separator) else { return (text, "") }
        return (String(text[..<point.lowerBound]), String(text[point.lowerBound...]))
    }

    static func grams(_ nanos: Int64) -> Decimal { Decimal(nanos.magnitude) / 1_000_000_000 }

    /// What `nanos` are worth at `rate` units a Gram. Two decimals; one that rounds to nothing shows up to nine.
    static func fiat(_ nanos: Int64, _ rate: Decimal, _ symbol: String) -> String { fiat(grams(nanos) * rate, symbol) }

    static func fiat(_ value: Decimal, _ symbol: String, grouped: Bool = true) -> String {
        var (whole, fraction) = digits(value, 2)
        if whole == "0", fraction == "00", value > 0 {
            let long = digits(value, 9)
            if long.fraction.contains(where: { $0 != "0" }) {
                (whole, fraction) = long
                while fraction.last == "0" { fraction.removeLast() }
            }
        }
        return symbol + (grouped ? Int(whole).map { Strings.separated($0) } ?? whole : whole) + separator + fraction
    }

    /// formatTonFiatValuePrecise, for fees: two significant digits of a small sum.
    static func fine(_ nanos: Int64, _ rate: Decimal, _ symbol: String) -> String {
        let value = grams(nanos) * rate
        var places = 2, probe = value * 10
        while places < 8, probe > 0, probe < 1 { places += 1; probe *= 10 }
        var (whole, fraction) = digits(value, places)
        while fraction.count > 2, fraction.last == "0" { fraction.removeLast() }
        whole = Int(whole).map { Strings.separated($0) } ?? whole
        return symbol + whole + separator + fraction
    }

    /// The digits before and after the point, rounded to `places`.
    static func digits(_ value: Decimal, _ places: Int) -> (whole: String, fraction: String) {
        var scaled = value, rounded = Decimal()
        for _ in 0..<places { scaled *= 10 }
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        var text = rounded.description
        while text.count <= places { text = "0" + text }
        return (String(text.dropLast(places)), String(text.suffix(places)))
    }

    /// A token's balance in its smallest units, as tonapi gives it (it may not fit any integer).
    static func token(_ units: String, decimals: Int) -> Decimal? {
        guard !units.isEmpty, units.allSatisfy({ $0.isASCII && $0.isNumber }), (0...36).contains(decimals), var value = Decimal(string: units) else { return nil }
        for _ in 0..<decimals { value /= 10 }
        return value
    }

    /// Up to five significant digits (AlkuGramTonapi.formatAmount).
    static func short(_ value: Decimal) -> String {
        guard value > 0 else { return "0" }
        let whole = digits(value, 0).whole
        var places = value >= 1 ? max(0, 5 - whole.count) : 5
        if value < 1 {
            var probe = value * 10
            while probe < 1, places < 9 { places += 1; probe *= 10 }
        }
        var (head, tail) = digits(value, places)
        while tail.last == "0" { tail.removeLast() }
        var grouped = ""
        for (i, digit) in head.enumerated() {
            if i > 0, (head.count - i) % 3 == 0 { grouped += "\u{a0}" }
            grouped.append(digit)
        }
        head = grouped
        return head + (tail.isEmpty ? "" : separator + tail)
    }

    /// WalletContext.FiatCurrency: the currencies there are, dearest to Telegram first as on the Mac, and the signs of those that have one.
    static let currencies = "usd eur rub cny aed afn all amd ars aud azn bam bdt bgn bhd bnd bob brl byn cad chf clp cop crc czk dkk dop dzd egp etb gbp gel ghs gtq hkd hnl hrk huf idr ils inr iqd irr isk jmd jod jpy kes kgs krw kzt lbp lkr mad mdl mmk mnt mop mur mvr mxn myr mzn ngn nio nok npr nzd pab pen php pkr pln pyg qar ron rsd sar sek sgd syp thb tjs try ttd twd tzs uah ugx uyu uzs vnd yer zar"
        .uppercased().split(separator: " ").map(String.init)
    private static let symbols = ["USD": "$", "EUR": "€", "RUB": "₽", "CNY": "¥", "AFN": "؋", "AMD": "֏", "AUD": "A$", "AZN": "₼", "BDT": "৳", "BRL": "R$", "CAD": "CA$", "CRC": "₡", "EGP": "E£",
                                  "GBP": "£", "GEL": "₾", "GHS": "GH₵", "HKD": "HK$", "ILS": "₪", "INR": "₹", "JPY": "JP¥", "KRW": "₩", "KZT": "₸", "MNT": "₮", "MXN": "MX$", "NGN": "₦",
                                  "NZD": "NZ$", "PHP": "₱", "PYG": "₲", "THB": "฿", "TRY": "₺", "TWD": "NT$", "UAH": "₴", "VND": "₫"]
    static func symbol(_ code: String) -> String { symbols[code] ?? code }
}

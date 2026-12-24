import Foundation

/// Counts as the Mac writes them. Three ways, and which one a place takes is the Mac's choice:
/// `separated` ("4,567", "4 567" by region) for members, users, views in words and shares; `spaced` ("4 567" everywhere) for
/// polls, Stars in words and gift numbers; `short` ("4.5K", "4,5K") for badges, views beside the time, reactions and prices.
/// "%d online" stays without separators there, as here.
public enum Numbers {
    /// The region numbers are written by: `LC_ALL`, `LC_NUMERIC`, `LANG` (the Mac's `Locale.current`); en_US without one.
    public static func systemLocale(environment: [String: String] = ProcessInfo.processInfo.environment) -> Locale {
        for name in ["LC_ALL", "LC_NUMERIC", "LANG"] {
            guard let value = environment[name], !value.isEmpty else { continue }
            let code = value.split(whereSeparator: { ".@".contains($0) }).first.map(String.init) ?? ""
            return Locale(identifier: ["", "C", "POSIX"].contains(code) ? "en_US" : code)
        }
        return Locale(identifier: "en_US")
    }
    public static let locale = systemLocale()

    private static func formatter(_ locale: Locale) -> NumberFormatter {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        return formatter
    }
    private static let system = formatter(locale)

    /// `formattedWithSeparator`.
    public static func separated(_ value: Int, _ locale: Locale? = nil) -> String {
        (locale.map(formatter) ?? system).string(from: NSNumber(value: value)) ?? "\(value)"
    }

    /// `separatedNumber`: a space between thousands whatever the region.
    public static func spaced(_ value: Int) -> String {
        let digits = Array("\(value.magnitude)")
        var text = value < 0 ? "-" : ""
        for (i, digit) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { text += " " }
            text.append(digit)
        }
        return text
    }

    /// `prettyNumber`: "1.2K", "12.3K", "1.2M", never rounded up, with the region's decimal mark.
    public static func short(_ value: Int, _ locale: Locale? = nil) -> String {
        guard value >= 1000 else { return "\(value)" }
        var tenths = value / 100, letters = ["K", "M", "B", "T"][...]
        while tenths >= 10_000, letters.count > 1 { tenths /= 1000; letters.removeFirst() }
        let mark = (locale ?? self.locale).decimalSeparator ?? "."
        return "\(tenths / 10)" + (tenths % 10 == 0 ? "" : mark + "\(tenths % 10)") + letters.first!
    }
}

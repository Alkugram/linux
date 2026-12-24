import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient

/// Numbers and dates of the Stars, gifts and Premium pages, as the Mac writes them.
enum StarsFormat {
    /// "1,234" with the separator of the numbers' locale (Int64.formattedWithSeparator).
    static func number(_ value: Int64) -> String { Strings.separated(Int(value)) }

    /// A starAmount in one number of billionths, so that -0.5 keeps its sign.
    static func nanos(_ amount: TDObject?) -> Int64 {
        (amount?.int("star_count") ?? 0) * 1_000_000_000 + (amount?.int("nanostar_count") ?? 0)
    }

    /// StarsAmount.string: "250", "0.35", "-1.5".
    static func amount(_ amount: TDObject?) -> String { decimal(nanos(amount)) }

    /// Billionths as a plain number without trailing zeros.
    static func decimal(_ nanos: Int64, digits: Int = 9) -> String {
        let magnitude = nanos.magnitude, whole = magnitude / 1_000_000_000
        var fraction = String(format: "%09llu", magnitude % 1_000_000_000).prefix(digits)
        while fraction.last == "0" { fraction.removeLast() }
        return (nanos < 0 ? "-" : "") + "\(whole)" + (fraction.isEmpty ? "" : "." + fraction)
    }

    /// stringForFullDate: the medium date with the short time.
    static func fullDate(_ timestamp: Int64) -> String { date(timestamp, .medium, .short) }
    /// stringForMediumDate.
    static func mediumDate(_ timestamp: Int64) -> String { date(timestamp, .medium, .none) }

    private static func date(_ timestamp: Int64, _ date: DateFormatter.Style, _ time: DateFormatter.Style) -> String {
        let formatter = DateFormatter()
        formatter.locale = TimeFormat.locale
        formatter.dateStyle = date
        formatter.timeStyle = time
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(timestamp)))
    }

    /// "**bold** and [link](url)" as Loom spans; `link` replaces every link's address when given.
    static func markdown(_ text: String, color: String = "text", linkColor: String = "accent", size: Double = 13, weight: String = "regular", bold: String = "bold") -> [Value] {
        var spans: [Value] = [], rest = Substring(text)
        func add(_ text: Substring, _ weight: String, link: String? = nil) {
            guard !text.isEmpty else { return }
            var span: [String: Value] = ["text": .string(String(text)), "color": .string(link == nil ? color : linkColor), "size": .double(size), "weight": .string(weight)]
            if let link { span["link"] = .string(link) }
            spans.append(.record(span))
        }
        while !rest.isEmpty {
            let star = rest.range(of: "**"), open = rest.range(of: "[")
            if let open, star.map({ open.lowerBound < $0.lowerBound }) ?? true, let middle = rest[open.upperBound...].range(of: "]("),
               let close = rest[middle.upperBound...].range(of: ")") {
                add(rest[..<open.lowerBound], weight)
                let title = rest[open.upperBound..<middle.lowerBound].replacingOccurrences(of: "**", with: "")
                add(Substring(title), weight, link: String(rest[middle.upperBound..<close.lowerBound]))
                rest = rest[close.upperBound...]
            } else if let star, let end = rest[star.upperBound...].range(of: "**") {
                add(rest[..<star.lowerBound], weight)
                add(rest[star.upperBound..<end.lowerBound], bold)
                rest = rest[end.upperBound...]
            } else {
                add(rest, weight)
                break
            }
        }
        return spans
    }

    static func plain(_ spans: [Value]) -> String {
        spans.map { if case let .record(fields) = $0 { return fields["text"]?.asString ?? "" } else { return "" } }.joined()
    }

    /// "%1$@", "%2$@", "%@" and "%1$d" filled in order.
    static func fill(_ format: String, _ values: String...) -> String { fill(format, values: values) }
    static func fill(_ format: String, values: [String]) -> String {
        var text = format
        for (i, value) in values.enumerated() {
            for mark in ["%\(i + 1)$@", "%\(i + 1)$d"] { text = text.replacingOccurrences(of: mark, with: value) }
        }
        for value in values {
            guard let range = text.range(of: "%@") ?? text.range(of: "%d") else { break }
            text.replaceSubrange(range, with: value)
        }
        return text
    }
}

extension Value {
    static func text(_ value: String?) -> Value { value.map(Value.string) ?? .null }
    static func number(_ value: Int64?) -> Value { value.map { .int(Int($0)) } ?? .null }
}

/// The rarity of a collectible's model, symbol or backdrop.
enum GiftRarity: Equatable {
    case permille(Int), uncommon, rare, epic, legendary

    init(_ object: TDObject?) {
        switch object?.type {
        case "upgradedGiftAttributeRarityUncommon": self = .uncommon
        case "upgradedGiftAttributeRarityRare": self = .rare
        case "upgradedGiftAttributeRarityEpic": self = .epic
        case "upgradedGiftAttributeRarityLegendary": self = .legendary
        default: self = .permille(Int(object?.int("per_mille") ?? 0))
        }
    }

    /// What stars.transaction.rows.loom reads: a number of thousandths or a name.
    var value: Value {
        switch self {
        case let .permille(n): return .int(n)
        case .uncommon: return .string("uncommon")
        case .rare: return .string("rare")
        case .epic: return .string("epic")
        case .legendary: return .string("legendary")
        }
    }

    func text(_ strings: Strings) -> String {
        switch self {
        case .permille(0): return "<0.1%"
        case let .permille(n): return n % 10 == 0 ? "\(n / 10)%" : "\(n / 10).\(n % 10)%"
        case .uncommon: return strings("Gift.Unique.Rarity.Uncommon", fallback: "Uncommon")
        case .rare: return strings("Gift.Unique.Rarity.Rare", fallback: "Rare")
        case .epic: return strings("Gift.Unique.Rarity.Epic", fallback: "Epic")
        case .legendary: return strings("Gift.Unique.Rarity.Legendary", fallback: "Legendary")
        }
    }

    /// StarGift.UniqueGift.Attribute.Rarity.badgeColor; nil: the accent colour.
    var color: RGBA? { Self.colors["\(self)"] }
    private static let colors: [String: RGBA] = [
        "uncommon": RGBA(hex: 0x22B447), "rare": RGBA(hex: 0x25A3B9), "epic": RGBA(hex: 0xAF52DE), "legendary": RGBA(hex: 0xD57E32),
    ]
}

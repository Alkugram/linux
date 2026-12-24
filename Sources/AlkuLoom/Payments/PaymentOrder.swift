import AlkuCore
import Foundation
import LoomCore
import TDClient

/// What something costs.
public enum PaymentPrice: Equatable {
    case stars(Int64)
    /// Hundredths of a Gram (TON).
    case grams(Int64)
    /// The smallest units of a currency.
    case money(Int64, String)

    /// TDLib's GiftResalePrice.
    init?(resale: TDObject?) {
        switch resale?.type {
        case "giftResalePriceStar": self = .stars(resale?.int("star_count") ?? 0)
        case "giftResalePriceGram": self = .grams(resale?.int("gram_cent_count") ?? 0)
        default: return nil
        }
    }

    var resale: [String: Any] {
        switch self {
        case .stars(let count): return ["@type": "giftResalePriceStar", "star_count": count]
        case .grams(let cents): return ["@type": "giftResalePriceGram", "gram_cent_count": cents]
        case .money: return [:]
        }
    }

    public var amount: Int64 { switch self { case .stars(let n), .grams(let n), .money(let n, _): return n } }
    var isMoney: Bool { if case .money = self { return true } else { return false } }

    /// The number alone; the sign beside it is a picture.
    var number: String {
        switch self {
        case .stars(let count): return StarsFormat.number(count)
        case .grams(let cents): return StarsFormat.decimal(cents * 10_000_000)
        case let .money(amount, currency): return ServiceText.money(amount, currency)
        }
    }
    /// The sign's picture; "" for money.
    var mark: String { switch self { case .stars: return "starTx.star"; case .grams: return "starTx.ton"; case .money: return "" } }
    /// In words: "100 Stars".
    func words(_ strings: Strings) -> String {
        switch self {
        case .stars(let count): return strings.pluralTemplate("Star.List.Item.Count", Int(count)).replacingOccurrences(of: "%d", with: Numbers.spaced(Int(count)))
        case .grams: return number + " TON"
        case .money: return number
        }
    }
}

/// Something to pay for: what the card says and the one request its button sends.
public struct PaymentOrder {
    public enum Art { case peer, photo(TDObject), sticker(TDObject), media(Int) }

    /// What is bought: the same thing is never paid for twice at once, nor again after an unknown outcome without a question.
    public var key: String
    public var price: PaymentPrice
    /// Who gets it.
    public var recipient: Int64
    /// The recipient's name when there is no such chat ("Telegram").
    public var recipientName: String?
    /// The recipient's picture (an avatar's name) when there is no such chat.
    public var picture: String?
    public var title: String
    /// "**" marks the bold; `values` fill its "%1$@".
    public var text: String
    public var values: [String] = []
    public var art = Art.peer
    /// The button: "%@" is the amount.
    public var button: String
    /// Below the button.
    public var terms: String?
    /// The request, for the price on the card.
    public var request: (PaymentPrice) -> TDObject
    /// Sends it in another way than with one `request`; answers once.
    public var perform: ((PaymentPrice, @escaping (TDObject) -> Void) -> Void)?
    /// Whoever asked got the answer, so a refused card closes instead of waiting for another try.
    public var isSingle = false
    /// Nothing is taken now (a subscription goes on), so the balance need not be enough yet.
    public var isLater = false
    /// Stars taken at once besides the price.
    public var extraStars: Int64 = 0
    /// Asks for the terms again when Telegram no longer takes the ones on the card.
    public var renew: (@MainActor (PaymentOrder) async throws -> PaymentOrder)?
    /// Writes the texts again after another price came with an answer (`raised`).
    public var refresh: ((inout PaymentOrder) -> Void)?
    /// Another price in the answer (`giftResaleResultPriceIncreased`): nothing was paid.
    public var raised: (TDObject) -> PaymentPrice? = { _ in nil }
    /// Whether an answer that is no error means paid.
    public var isPaid: (TDObject) -> Bool = { _ in true }
    /// The notice after it.
    public var done: String
    /// Runs once when it was paid, however late the answer came.
    public var onPaid: (TDObject) -> Void = { _ in }

    public init(key: String, price: PaymentPrice, recipient: Int64, title: String, text: String, values: [String] = [], button: String, done: String, request: @escaping (PaymentPrice) -> TDObject) {
        self.key = key
        self.price = price
        self.recipient = recipient
        self.title = title
        self.text = text
        self.values = values
        self.button = button
        self.done = done
        self.request = request
    }
}

public enum PaymentOutcome: Equatable {
    case paid
    /// Telegram said no: nothing was paid.
    case refused(String)
    /// No answer came: it may have been paid or not.
    case unknown
    case cancelled
}

enum PayText {
    /// A text's web addresses as links: [{text, link}].
    static func links(_ text: String) -> Value {
        let whole = text as NSString
        var runs: [Value] = [], end = 0
        func add(_ range: NSRange, _ link: String?) { if range.length > 0 { runs.append(.record(["text": .string(whole.substring(with: range)), "link": .text(link)])) } }
        for match in address?.matches(in: text, range: NSRange(location: 0, length: whole.length)) ?? [] {
            add(NSRange(location: end, length: match.range.location - end), nil)
            add(match.range, whole.substring(with: match.range))
            end = match.range.location + match.range.length
        }
        add(NSRange(location: end, length: whole.length - end), nil)
        return .list(runs)
    }
    private static let address = try? NSRegularExpression(pattern: "https?://[^\\s<>\"]*[^\\s<>\".,;:!?)]")

    /// Fills "%1$@", "%2$@", "%1$d" and "%@" in one pass, so that a name with such a mark in it stays a name.
    static func fill(_ format: String, _ values: [String]) -> String {
        var text = "", rest = Substring(format), next = 0
        while let mark = rest.range(of: "%") {
            text += rest[..<mark.lowerBound]
            rest = rest[mark.upperBound...]
            let digits = rest.prefix { $0.isNumber }
            var tail = rest.dropFirst(digits.count), index = next
            if !digits.isEmpty, tail.first == "$" { index = (Int(digits) ?? 1) - 1; tail = tail.dropFirst() } else if !digits.isEmpty { text += "%"; continue }
            guard let kind = tail.first, "@d".contains(kind) else { text += "%"; continue }
            text += values.indices.contains(index) ? values[index] : ""
            if digits.isEmpty { next += 1 }
            rest = tail.dropFirst()
        }
        return text + rest
    }

    /// Our words' "**bold**" as spans; a value (a chat's name, a product's title) is only text, whatever is in it.
    static func spans(_ format: String, _ values: [String], size: Double = 13) -> [Value] {
        var next = 0
        return StarsFormat.markdown(format, size: size, weight: "regular").map { span in
            guard case var .record(fields) = span, let text = fields["text"]?.asString else { return span }
            // Marks without a number go on counting from the span before.
            let plain = text.components(separatedBy: "%@").count + text.components(separatedBy: "%d").count - 2
            fields["text"] = .string(fill(text, plain > 0 && !text.contains("$") ? Array(values.dropFirst(next)) : values))
            next += plain
            return .record(fields)
        }
    }
}

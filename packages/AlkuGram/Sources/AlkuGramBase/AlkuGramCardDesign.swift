/// The wallet card's own looks, drawn in `wallet.card.loom`. The setting holds the raw value, or nothing for Telegram's card.
public enum AlkuGramCardDesign: String, CaseIterable {
    case midnight, aurora, graphite, sunset, kurumi

    public static let ids = [""] + allCases.map(\.rawValue)
}

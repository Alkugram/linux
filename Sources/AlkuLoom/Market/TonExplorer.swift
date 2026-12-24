import Foundation

/// Which site shows an address or a transaction of the TON blockchain (AlkuGramExplorer): only where a click leads.
public enum TonExplorer {
    static let names = [(0, "Tonviewer"), (1, "Tonscan"), (2, "gram.org")]

    /// A gram.org link to an address or a transaction, on the chosen explorer; any other link as it is.
    public static func replaced(_ url: String, choice: Int = AlkuGramNumber.explorer.value) -> String {
        guard choice != 2, let parsed = URLComponents(string: url.trimmingCharacters(in: .whitespaces)), ["http", "https"].contains(parsed.scheme?.lowercased()),
              ["gram.org", "www.gram.org"].contains(parsed.host?.lowercased()) else { return url }
        let parts = parsed.percentEncodedPath.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return url }
        switch parts[0] {
        case "address", "account", "nft": return choice == 1 ? "https://tonscan.org/address/" + parts[1] : "https://tonviewer.com/" + parts[1]
        case "tx", "transaction": return (choice == 1 ? "https://tonscan.org/tx/" : "https://tonviewer.com/transaction/") + parts[1]
        default: return url
        }
    }

    /// The page of an address, for the app's own windows; gram.org's own is Tonviewer's too, as on the Mac.
    static func page(_ address: String, choice: Int = AlkuGramNumber.explorer.value) -> String {
        guard !address.isEmpty else { return "" }
        return (choice == 1 ? "https://tonscan.org/address/" : "https://tonviewer.com/") + (address.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "")
    }
}

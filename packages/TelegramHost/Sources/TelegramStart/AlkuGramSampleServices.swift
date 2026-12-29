#if DEBUG || SAMPLE_ACCOUNT
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What public services tell the made-up account. Invented here and answered from memory: nothing leaves the computer.
enum AlkuGramSampleServices {
    static func answer(_ request: URLRequest, _ answer: @escaping (Data?) -> Void) -> () -> Void {
        let path = request.url?.path ?? ""
        let json: [String: Any]?
        if path.hasSuffix("/jettons") {
            json = ["balances": tokens]
        } else if path.hasSuffix("/nfts/history") {
            json = ["operations": transfers(own: path.components(separatedBy: "/").dropLast(2).last ?? "")]
        } else if path.contains("/nfts/") {
            json = ["metadata": ["name": "Paper Crane #12"], "collection": ["name": "Paper Birds"]]
        } else {
            json = nil
        }
        let data = json.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        DispatchQueue.main.async { answer(data) }
        return {}
    }

    private static func raw(_ digit: String) -> String { "0:" + String(repeating: digit, count: 64) }

    private static func token(_ digit: String, _ symbol: String, _ name: String, _ balance: String, _ decimals: Int, _ price: Double?) -> [String: Any] {
        var token: [String: Any] = ["balance": balance, "wallet_address": ["address": raw(digit)],
                                    "jetton": ["address": raw(digit), "symbol": symbol, "name": name, "decimals": decimals, "verification": price == nil ? "none" : "whitelist"] as [String: Any]]
        token["price"] = price.map { ["prices": ["USD": $0]] }
        return token
    }

    private static var tokens: [[String: Any]] {
        [token("1", "USDX", "Sample Dollar", "1250500000", 6, 1), token("2", "PINE", "Pinecone", "48000000000000", 9, 0.002), token("3", "MOSS", "Moss", "77500000000", 9, nil)]
    }

    private static func transfers(own: String) -> [[String: Any]] {
        func item(_ digit: String, _ name: String) -> [String: Any] {
            ["address": raw(digit), "metadata": ["name": name], "collection": ["address": raw("9"), "name": "Paper Birds"]]
        }
        return [["transaction_hash": raw("a"), "utime": 1_798_000_000, "source": ["address": raw("5"), "name": "sample.ton"], "destination": ["address": own], "item": item("6", "Paper Crane #12")],
                ["transaction_hash": raw("b"), "utime": 1_797_000_000, "source": ["address": own], "destination": ["address": raw("7")], "item": item("8", "Paper Owl #3")]]
    }
}
#endif

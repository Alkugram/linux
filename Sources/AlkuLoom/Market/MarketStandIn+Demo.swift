import Foundation

/// Invented markets for demo mode, in the shapes the real ones answer in. Prices, sales and owners here mean nothing.
public extension MarketStandIn {
    static func demo(now: @escaping () -> Date = { Date() }) throws -> MarketStandIn {
        try MarketStandIn { DemoMarket(now: now()).reply($0) }
    }
}

public struct DemoMarket {
    /// A gift whose owner Telegram gives as the NFT itself.
    public static func hosted(_ index: Int) -> [String: Any] {
        DemoServer.collectible(index).merging(["owner_id": NSNull(), "owner_address": nft, "gift_address": nft]) { $1 }
    }

    var now: Date
    static let collection = "demo-loom-shuttle"
    static let models: [(String, Double)] = [("Sea Glass", 6.4), ("Night Shift", 24), ("Peach Fuzz", 4.1), ("Moss", 5.2)]

    func reply(_ request: MarketStandIn.Request) -> MarketStandIn.Reply {
        switch request.path {
        case "/portals/collections": return .init(["collections": [["id": Self.collection, "name": "Loom Shuttle", "short_name": "loomshuttle", "floor_price": "4"]]])
        case "/portals/collections/filters": return .init(["collections": ["loomshuttle": ["models": Self.models.map { ["name": $0.0, "floor_price": "\($0.1)"] }]]])
        case "/portals/nfts/search":
            if let number = request.query["external_collection_number"] { return .init(["results": number == "2050" ? [["price": "4.75", "external_collection_number": 2050]] : []]) }
            let model = Self.models.first { $0.0 == request.query["filter_by_models"] }?.1
            let price = request.query["filter_by_backdrops"].map { $0 == "Indigo Dye" ? 9.5 : 4.4 }
            return .init(["results": [["price": "\(max(model ?? 0, price ?? 0) * (model != nil && price != nil ? 1.3 : 1))", "external_collection_number": 77]]])
        case "/portals/market/actions/":
            guard request.headers["authorization"]?.hasPrefix("tma ") == true else { return .init(status: 401) }
            return .init(["actions": (0..<6).map { i in
                ["type": "purchase", "amount": "\(6.1 + Double(i) * 0.15)", "created_at": stamp(Double(i) * 9 + 2), "nft": [
                    "collection_id": Self.collection, "external_collection_number": 300 + i,
                    "attributes": [["type": "model", "value": request.query["filter_by_models"] ?? "Moss"], ["type": "backdrop", "value": request.query["filter_by_backdrops"] ?? "Aquamarine"]]] as [String: Any]] as [String: Any]
            }])
        case "/mrkt/auth": return .init(["token": "demo-token"])
        case "/mrkt/gifts/collections": return .init([["name": "Loom Shuttle", "title": "Loom Shuttle", "floorPriceNanoTons": 3_900_000_000]])
        case "/mrkt/gifts/models": return .init([["modelName": "Sea Glass", "floorPriceNanoTons": 6_200_000_000]])
        case "/mrkt/gifts/backdrops": return .init([["backdropName": "Aquamarine", "floorNanoTons": 4_300_000_000]])
        case "/mrkt/gifts/saling": return .init(["gifts": [] as [Any]])
        case "/mrkt/feed": return .init(["items": [["type": "sale", "amount": 6_300_000_000, "date": stamp(5), "gift": ["number": 512, "collectionName": "Loom Shuttle", "modelName": "Sea Glass", "backdropName": "Aquamarine"] as [String: Any]] as [String: Any]]])
        case "/kucoin/market/orderbook/level1": return .init(["code": "200000", "data": ["price": "3.12"]])
        case "/kucoin/market/candles":
            return .init(["code": "200000", "data": [[request.query["endAt"] ?? "", "9", "9", "9", "9", "1", "1"], [request.query["startAt"] ?? "", "5.43", "5.5", "5.6", "5.4", "1", "1"]]])
        case "/tonapi/nfts/" + Self.nft: return .init(["address": TonAddress.raw(Self.nft) ?? "", "owner": ["address": TonAddress.raw(Self.wallet) ?? ""]] as [String: Any])
        case "/tonapi/accounts/\(DemoServer.walletAddress)/jettons": return .init(["balances": jettons])
        case "/tonapi/accounts/\(DemoServer.walletAddress)/nfts/history": return .init(["operations": nftHistory])
        case "/toncenter/accountStates": return .init(["accounts": [["address": request.query["address"] ?? "", "status": "active", "interfaces": ["wallet_v4r2"], "code_hash": "demo"] as [String: Any]]])
        case "/toncenter/nft/items": return .init(["nft_items": [["address": "0:1", "content": ["uri": "https://nft.fragment.com/username/marina_demo.json"]] as [String: Any]]])
        case let path where path.hasPrefix("/fragment/number/"):
            return .init(text: "<span class=\"tm-section-header-status tm-status-unavail\">Sold</span><table><th>Sale price</th><th>Owner</th><td><a href=\"https://tonviewer.com/\(Self.wallet)\" class=\"tm-wallet\"></a></td></table>")
        default: return .init(status: 404)
        }
    }

    private var jettons: [[String: Any]] {
        func token(_ byte: String, _ symbol: String, _ name: String, _ balance: String, _ decimals: Int, _ usd: Double?, _ verification: String = "whitelist") -> [String: Any] {
            var item: [String: Any] = ["balance": balance, "jetton": ["address": "0:" + String(repeating: byte, count: 32), "symbol": symbol, "name": name, "decimals": decimals, "verification": verification] as [String: Any]]
            if let usd { item["price"] = ["prices": ["USD": usd]] }
            return item
        }
        return [token("e1", "YARN", "Yarn", "1500000000000", 9, 0.0125), token("e2", "USDL", "Loom Dollar", "245310000", 6, 1), token("e3", "WEFT", "Weft", "123456789012345678901", 18, nil), token("e4", "FREE", "Claim now", "999000000000", 9, 5, "blacklist")]
    }

    private var nftHistory: [[String: Any]] {
        let own = TonAddress.raw(DemoServer.walletAddress) ?? "", other = "0:" + String(repeating: "b6", count: 32)
        func move(_ n: Int, _ name: String, _ collection: String, from: String?, to: String?) -> [String: Any] {
            var item: [String: Any] = ["transaction_hash": String(repeating: "\(n)a", count: 32), "utime": Int(now.timeIntervalSince1970) - n * 90_000,
                                       "item": ["address": "0:" + String(repeating: "2\(n)", count: 32), "metadata": ["name": name], "collection": ["name": collection, "address": "0:" + String(repeating: "c2", count: 32)]] as [String: Any]]
            if let from { item["source"] = ["address": from] }
            if let to { item["destination"] = ["address": to] }
            return item
        }
        return [move(1, "Paper Crane #17", "Paper Cranes", from: other, to: own), move(2, "Loom Shuttle #1999", "Loom Shuttles", from: own, to: other), move(3, "Blank Square", "Squares", from: nil, to: own)]
    }

    /// Addresses of nobody.
    static let nft = TonAddress.friendly("0:" + String(repeating: "17", count: 32)) ?? "", wallet = TonAddress.friendly("0:" + String(repeating: "a5", count: 32)) ?? ""

    private func stamp(_ hoursAgo: Double) -> String { ISO8601DateFormatter().string(from: now.addingTimeInterval(-hoursAgo * 3600)) }
}

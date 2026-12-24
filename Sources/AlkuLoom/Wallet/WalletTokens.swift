import Foundation

/// A token of the wallet other than Grams, from tonapi.io (AlkuGramJetton).
struct WalletToken: Equatable {
    var address: String, symbol: String, name: String, amount: Decimal, usd: Decimal?
}

/// A transfer of an NFT to or from the wallet, from tonapi.io (AlkuGramNftTransfer).
struct WalletNftMove: Equatable {
    var hash: String, date: Int64, incoming: Bool, peer: String, peerName: String?, name: String, collection: String
}

/// The questions behind the tabs Assets and NFT History. Both send the wallet's address, which is public, to tonapi.io.
final class WalletTokens {
    private let service: MarketService
    init(service: MarketService) { self.service = service }
    var isOpen: Bool { service.isOpen }

    /// Most valuable first; without scam and empty balances.
    @MainActor func assets(_ address: String) async throws -> [WalletToken] {
        let answer = try await service.ask(.tonapi, "/accounts/\(address)/jettons", query: [("currencies", "usd")], for: nil, keep: 60)
        guard let list = answer.object?["balances"] as? [[String: Any]] else { throw MarketService.Failure.unreadable }
        return Self.assets(list)
    }

    static func assets(_ list: [[String: Any]]) -> [WalletToken] {
        list.compactMap { item -> WalletToken? in
            guard let jetton = item["jetton"] as? [String: Any], let balance = item["balance"] as? String, jetton["verification"] as? String != "blacklist",
                  let amount = WalletMoney.token(balance, decimals: (jetton["decimals"] as? NSNumber)?.intValue ?? 9), amount > 0 else { return nil }
            let price = ((item["price"] as? [String: Any])?["prices"] as? [String: Any])?["USD"] as? NSNumber
            return WalletToken(address: jetton["address"] as? String ?? "", symbol: jetton["symbol"] as? String ?? "?", name: jetton["name"] as? String ?? "", amount: amount,
                               usd: price.flatMap { Decimal(string: $0.stringValue) }.map { $0 * amount })
        }.enumerated().sorted { ($0.element.usd ?? 0, -$0.offset) > ($1.element.usd ?? 0, -$1.offset) }.map(\.element)
    }

    /// Newest first; a mint shows its collection as the sender.
    @MainActor func moves(_ address: String) async throws -> [WalletNftMove] {
        let answer = try await service.ask(.tonapi, "/accounts/\(address)/nfts/history", query: [("limit", "100")], for: nil, keep: 60)
        guard let list = answer.object?["operations"] as? [[String: Any]] else { throw MarketService.Failure.unreadable }
        return Self.moves(list, own: address)
    }

    static func moves(_ list: [[String: Any]], own address: String) -> [WalletNftMove] {
        let own = TonAddress.raw(address)
        return list.compactMap { operation in
            guard let own, let hash = operation["transaction_hash"] as? String, let item = operation["item"] as? [String: Any] else { return nil }
            func side(_ name: String) -> (address: String, name: String?)? {
                guard let side = operation[name] as? [String: Any], let address = side["address"] as? String else { return nil }
                return (TonAddress.raw(address) ?? address.lowercased(), side["name"] as? String)
            }
            let from = side("source"), to = side("destination"), collection = item["collection"] as? [String: Any], title = collection?["name"] as? String ?? ""
            let incoming = to?.address == own && from?.address != own
            guard incoming || (from?.address == own && to != nil) else { return nil }
            let peer = incoming ? from : to, raw = peer?.address ?? collection?["address"] as? String ?? ""
            return WalletNftMove(hash: hash, date: (operation["utime"] as? NSNumber)?.int64Value ?? 0, incoming: incoming, peer: TonAddress.friendly(raw) ?? raw, peerName: peer == nil ? title.nonEmpty : peer?.name,
                                 name: (item["metadata"] as? [String: Any])?["name"] as? String ?? "NFT", collection: title)
        }
    }
}

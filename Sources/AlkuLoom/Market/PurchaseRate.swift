import Foundation

/// The coin's dollar price at the hour something was bought, from KuCoin's price history (AlkuGramPurchaseRate). Telegram's dollar
/// figure for a bought username or number is the coins at today's rate.
final class PurchaseRate {
    private let service: MarketService
    init(service: MarketService) { self.service = service }

    static func hour(_ time: Int64) -> Int64 { time - time % 3600 }

    @MainActor func rate(at time: Int64) async throws -> Double? {
        let start = Self.hour(time)
        let answer = try await service.ask(.kucoin, "/market/candles", query: [("type", "1hour"), ("symbol", "GRAM-USDT"), ("startAt", "\(start)"), ("endAt", "\(start + 3600)")], for: nil, keep: 86400)
        // Newest first: time, open, close, high, low, volume, turnover.
        let candles = answer.object?["data"] as? [[String]] ?? []
        guard let candle = candles.first(where: { $0.first == "\(start)" }) ?? candles.last, candle.count > 1 else { return nil }
        return MarketFormat.positive(candle[1])
    }
}

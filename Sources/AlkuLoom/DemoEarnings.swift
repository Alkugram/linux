import AlkuCore
import Foundation
import TDClient

/// Demo mode: what the channel (4001) earned from ads in TON and from its readers in Stars. Invented numbers.
extension DemoAdmin {
    func installEarnings() {
        let now = Int(Date().timeIntervalSince1970)
        func data(_ json: String) -> [String: Any] { ["@type": "statisticalGraphData", "zoom_token": "", "json_data": json] }
        func stars(_ count: Int, _ nano: Int = 0) -> [String: Any] { ["@type": "starAmount", "star_count": count, "nanostar_count": nano] }
        server.on("getChatRevenueStatistics") { _ in
            TDObject("chatRevenueStatistics", [
                "revenue_by_hour_graph": data(Self.graph([("Views", "BLUE#3497ED", 420, 160)], type: "step", points: 24, step: 1)),
                "revenue_graph": data(Self.graph([("Rewards", "GREEN#34C759", 900_000_000, 500_000_000)], type: "bar", points: 60)),
                "revenue_amount": ["@type": "chatRevenueAmount", "cryptocurrency": "TON", "total_amount": "184250000000", "balance_amount": "42780000000", "available_amount": "42780000000", "withdrawal_enabled": true] as [String: Any], "usd_rate": 2.9,
            ])
        }
        server.on("getChatRevenueTransactions") { _ in
            func deal(_ amount: Int64, _ type: String, _ fields: [String: Any]) -> [String: Any] {
                ["@type": "chatRevenueTransaction", "cryptocurrency": "TON", "cryptocurrency_amount": String(amount), "type": fields.merging(["@type": "chatRevenueTransactionType" + type]) { $1 }]
            }
            return TDObject("chatRevenueTransactions", ["gram_amount": Int64(42_780_000_000), "next_offset": "", "transactions": [
                deal(9_310_000_000, "SponsoredMessageEarnings", ["start_date": now - 7 * Self.day, "end_date": now - Self.day]),
                deal(-50_000_000_000, "FragmentWithdrawal", ["withdrawal_date": now - 9 * Self.day, "state": ["@type": "revenueWithdrawalStateSucceeded", "date": now - 9 * Self.day, "url": "https://tonviewer.com/demo"] as [String: Any]]),
                deal(-12_000_000_000, "FragmentWithdrawal", ["withdrawal_date": now - 20 * Self.day, "state": ["@type": "revenueWithdrawalStateFailed"] as [String: Any]]),
                deal(12_000_000_000, "FragmentRefund", ["refund_date": now - 19 * Self.day]),
            ]])
        }
        server.on("getStarRevenueStatistics") { _ in
            TDObject("starRevenueStatistics", ["revenue_by_day_graph": data(Self.graph([("Stars", "GOLDEN#F5B400", 180, 90)], type: "bar", points: 60)), "usd_rate": 0.013,
                                               "status": ["@type": "starRevenueStatus", "total_amount": stars(12_480), "current_amount": stars(3_150, 500_000_000), "available_amount": stars(1_920), "withdrawal_enabled": true, "next_withdrawal_in": 0] as [String: Any]])
        }
        server.on("getStarTransactions", when: { $0.object("owner_id")?.int("chat_id") == 4001 }) { request in
            let first = request.string("offset") == "", people: [Int64] = [2001, 2002, 2003, 2005]
            let deals = (0..<(first ? 25 : 8)).map { i -> [String: Any] in
                let n = i + (first ? 0 : 25)
                let type: [String: Any] = n == 3 ? ["@type": "starTransactionTypeFragmentWithdrawal", "withdrawal_state": ["@type": "revenueWithdrawalStatePending"] as [String: Any]]
                    : ["@type": "starTransactionTypeChannelPaidReactionReceive", "user_id": people[n % 4], "message_id": Int64(n + 1) << 20]
                return ["@type": "starTransaction", "id": "chDEMO\(n)", "star_amount": stars(n == 3 ? -1000 : 5 + n * 3 % 40), "is_refund": false, "date": now - n * 30_000, "type": type]
            }
            return TDObject("starTransactions", ["star_amount": stars(1_920), "transactions": deals, "next_offset": first ? "25" : ""])
        }
    }
}

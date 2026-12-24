import AlkuCore
import Foundation
import TDClient

/// Demo mode's affiliate programs: four invented bots, one of them joined; joining and leaving work on the demo server.
extension DemoAdmin {
    static let affiliateBots: [(id: Int64, name: String, users: Int, commission: Int, months: Int, daily: Int)] = [
        (7201, "Paper Trail", 184_000, 300, 12, 4), (7202, "Chess Club", 92_500, 125, 0, 2), (7203, "Garden Planner", 31_200, 500, 6, 1), (7204, "Word Lantern", 8_400, 50, 1, 0),
    ]

    func installAffiliates() {
        for bot in Self.affiliateBots {
            account.store.apply(TDObject("updateUser", ["user": ["@type": "user", "id": bot.id, "first_name": bot.name, "last_name": "", "status": ["@type": "userStatusEmpty"] as [String: Any],
                                                                 "type": ["@type": "userTypeBot", "active_user_count": bot.users] as [String: Any]] as [String: Any]]))
        }
        func parameters(_ bot: Int) -> [String: Any] { ["@type": "affiliateProgramParameters", "commission_per_mille": Self.affiliateBots[bot].commission, "month_count": Self.affiliateBots[bot].months] }
        func connection(_ bot: Int, _ owner: String, users: Int = 0) -> [String: Any] {
            ["@type": "connectedAffiliateProgram", "url": "https://t.me/\(Self.affiliateBots[bot].name.lowercased().replacingOccurrences(of: " ", with: "_"))_bot?start=_tgr_DEMO\(owner)", "bot_user_id": Self.affiliateBots[bot].id,
             "parameters": parameters(bot), "connection_date": 1_766_000_000, "is_disconnected": false, "user_count": users, "revenue_star_count": users * 12]
        }
        func owner(_ request: TDObject) -> String {
            let affiliate = request.object("affiliate")
            return affiliate?.int("chat_id").map { "c\($0)" } ?? affiliate?.int("user_id").map { "b\($0)" } ?? "me"
        }
        var joined = ["me": [connection(1, "me", users: 17)]]
        server.on("getConnectedAffiliatePrograms") { request in
            let programs = joined[owner(request)] ?? []
            return TDObject("connectedAffiliatePrograms", ["total_count": programs.count, "programs": programs, "next_offset": ""])
        }
        server.on("searchAffiliatePrograms") { request in
            var order = Array(Self.affiliateBots.indices)
            if request.object("sort_order")?.type == "affiliateProgramSortOrderCreationDate" { order.reverse() }
            if request.object("sort_order")?.type == "affiliateProgramSortOrderRevenue" { order.sort { Self.affiliateBots[$0].daily * Self.affiliateBots[$0].commission > Self.affiliateBots[$1].daily * Self.affiliateBots[$1].commission } }
            // Two pages, as the server would give a long list.
            let second = request.string("offset") == "2"
            return TDObject("foundAffiliatePrograms", ["total_count": order.count, "next_offset": second ? "" : "2", "programs": (second ? order.suffix(2) : order.prefix(2)).map { bot -> [String: Any] in
                ["@type": "foundAffiliateProgram", "bot_user_id": Self.affiliateBots[bot].id,
                 "info": ["@type": "affiliateProgramInfo", "parameters": parameters(bot), "end_date": 0, "daily_revenue_per_user_amount": ["@type": "starAmount", "star_count": Self.affiliateBots[bot].daily, "nanostar_count": 250_000_000] as [String: Any]] as [String: Any]]
            }])
        }
        server.on("connectAffiliateProgram") { request in
            guard let bot = Self.affiliateBots.firstIndex(where: { $0.id == request.int("bot_user_id") }) else { return TDObject("error", ["code": 400, "message": "BOT_INVALID"]) }
            let name = owner(request)
            if let known = joined[name]?.first(where: { $0["bot_user_id"] as? Int64 == Self.affiliateBots[bot].id }) { return TDObject(known) }
            joined[name, default: []].insert(connection(bot, name), at: 0)
            return TDObject(connection(bot, name))
        }
        server.on("disconnectAffiliateProgram") { request in
            let name = owner(request)
            guard var program = joined[name]?.first(where: { $0["url"] as? String == request.string("url") }) else { return TDObject("error", ["code": 400, "message": "STARREF_NOT_FOUND"]) }
            joined[name]?.removeAll { $0["url"] as? String == request.string("url") }
            program["is_disconnected"] = true
            return TDObject(program)
        }
        server.on("getOwnedBots") { _ in TDObject("users", ["total_count": 1, "user_ids": [Self.ownBot]]) }
    }
}

import AlkuCore
import Foundation
import TDClient

/// Demo mode's Premium gift codes: "DEMOgift" waits to be used, "DEMOused" was; the demo's group gets one in a message.
extension DemoServer {
    static func installGiftCodes(_ server: FakeTDServer) {
        let now = Int(Date().timeIntervalSince1970)
        var used = ["DEMOused": now - 86_400]
        server.on("checkPremiumGiftCode") { request in
            let code = request.string("code") ?? ""
            guard code == "DEMOgift" || used[code] != nil else { return TDObject("error", ["code": 400, "message": "INVITE_SLUG_EXPIRED"]) }
            return TDObject("premiumGiftCodeInfo", ["creator_id": Account.sender(2002), "creation_date": now - 3 * 86_400, "is_from_giveaway": false, "giveaway_message_id": 0,
                                                    "month_count": 6, "day_count": 183, "user_id": 1000, "use_date": used[code] ?? 0])
        }
        server.on("applyPremiumGiftCode") { request in
            used[request.string("code") ?? ""] = Int(Date().timeIntervalSince1970)
            return TDObject("ok")
        }
    }
}

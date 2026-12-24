import AlkuCore
import Foundation
import TDClient

extension Demo {
    /// A business with a start page of its own (`--business-chat`).
    static var repairs: [String: Any] {
        var info = business
        var page: [String: Any] = ["@type": "businessStartPage", "title": "Loom Repairs", "message": "Tell us what broke and add a photo. We answer within an hour."]
        if let sticker = DemoStickers.sample(1) { page["sticker"] = sticker }
        info["start_page"] = page
        return info
    }
}

/// Telegram Business in demo mode: the account's own settings, kept while the program runs.
public final class DemoBusiness {
    let server: FakeTDServer
    unowned let demo: DemoServer
    /// The account's `businessInfo`.
    var info: [String: Any] = Demo.business
    private var ads = true
    var replies: [DemoReply] = DemoReply.samples
    var nextReply: Int64 = 20
    var links = DemoBusiness.sampleLinks
    /// The `businessConnectedBot`.
    var connected: [String: Any]?

    init(_ demo: DemoServer) {
        self.demo = demo
        server = demo.server
        info["@type"] = "businessInfo"
        installProfile()
        installReplies()
        installLinks()
        keep("setBusinessGreetingMessageSettings", "greeting_message_settings", "greeting_message_settings")
        keep("setBusinessAwayMessageSettings", "away_message_settings", "away_message_settings")
        info["greeting_message_settings"] = ["@type": "businessGreetingMessageSettings", "shortcut_id": 1, "inactivity_days": 14,
                                             "recipients": BusinessRecipients(ids: [Int64.min + 3, 2001]).td] as [String: Any]
    }

    private func installProfile() {
        server.on("getTimeZones") { _ in
            let zones: [(String, String, Int)] = [("Pacific/Honolulu", "Honolulu", -36_000), ("America/New_York", "New York", -18_000), ("America/St_Johns", "St. John's", -12_600), ("Europe/London", "London", 0),
                                                  ("Europe/Berlin", "Berlin", 3600), ("Europe/Helsinki", "Helsinki", 7200), ("Europe/Moscow", "Moscow", 10_800), ("Asia/Tehran", "Tehran", 12_600),
                                                  ("Asia/Almaty", "Almaty", 18_000), ("Asia/Kolkata", "Kolkata", 19_800), ("Asia/Kathmandu", "Kathmandu", 20_700), ("Asia/Tokyo", "Tokyo", 32_400)]
            return TDObject("timeZones", ["time_zones": zones.map { ["@type": "timeZone", "id": $0.0, "name": $0.1, "utc_time_offset": $0.2] as [String: Any] }])
        }
        let before = server.answer("getUserFullInfo")
        server.on("getUserFullInfo") { [weak self] request in
            var full = before?(request) ?? TDObject("userFullInfo")
            // The settings' demo knows only its own user.
            if full.type != "userFullInfo", let known = Demo.info(request.int("user_id") ?? 0).0 { full = known }
            guard let self, request.int("user_id") == self.demo.attached?.store.myId else { return full }
            if full.type != "userFullInfo" { full = TDObject("userFullInfo") }
            full["business_info"] = self.info
            full["has_sponsored_messages_enabled"] = self.ads
            return full
        }
        server.on("toggleHasSponsoredMessagesEnabled") { [weak self] in self?.ads = $0.bool("has_sponsored_messages_enabled"); return TDObject("ok") }
        keep("setBusinessOpeningHours", "opening_hours", "opening_hours")
        keep("setBusinessLocation", "location", "location")
        server.on("setBusinessStartPage") { [weak self] request in
            var page = request.object("start_page")?.fields
            page?["@type"] = "businessStartPage"
            // The sticker by its file, as the panel offered it.
            if let id = request.object("start_page")?.object("sticker")?.int("id") {
                page?["sticker"] = (0..<40).compactMap { DemoStickers.sample($0) }.first { TDObject($0).object("sticker")?.int("id") == id }
            }
            self?.info["start_page"] = page
            return TDObject("ok")
        }
        server.on("getGreetingStickers") { _ in TDObject("stickers", ["stickers": (0..<6).compactMap { DemoStickers.sample($0) }]) }
    }

    /// Keeps a request's object as a part of the business's information.
    func keep(_ request: String, _ field: String, _ key: String) {
        server.on(request) { [weak self] request in self?.info[key] = request.object(field)?.fields; return TDObject("ok") }
    }
}

public extension DemoServer {
    /// `chat`: with a business nobody has written to yet.
    func installBusiness(chat: Bool = false, bot: Bool = false) {
        business = DemoBusiness(self)
        business?.installBot(connected: bot)
        guard chat else { return }
        // At once: `--open` looks for the chat as soon as the program starts.
        let apply: (TDObject) -> Void = { [weak attached] in attached?.client.onUpdate?($0) }
        apply(TDObject("updateUser", ["user": ["@type": "user", "id": 2050, "first_name": "Loom Repairs", "last_name": "", "type": ["@type": "userTypeRegular"], "status": ["@type": "userStatusRecently"]] as [String: Any]]))
        apply(TDObject("updateNewChat", ["chat": [
            "@type": "chat", "id": 2050, "title": "Loom Repairs", "accent_color_id": 3, "type": ["@type": "chatTypePrivate", "user_id": 2050] as [String: Any],
            "permissions": ["@type": "chatPermissions", "can_send_basic_messages": true, "can_send_photos": true, "can_send_documents": true, "can_send_other_messages": true],
            "positions": [["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": "9000000000000000000", "is_pinned": false] as [String: Any]],
        ] as [String: Any]]))
    }
}

import AlkuCore
import Foundation
import TDClient

extension DemoBusiness {
    static let assistant: Int64 = 2060
    private static let bots: [(id: Int64, name: String, username: String, business: Bool)] = [(assistant, "Loom Assistant", "loom_assistant_bot", true), (2061, "Loom Weather", "loom_weather_bot", false)]

    /// `connected`: one bot answers already, and manages the chat with 2005.
    func installBot(connected: Bool) {
        let apply: (TDObject) -> Void = { [weak demo] in demo?.attached?.client.onUpdate?($0) }
        for bot in Self.bots {
            apply(TDObject("updateUser", ["user": ["@type": "user", "id": bot.id, "first_name": bot.name, "last_name": "", "usernames": ["@type": "usernames", "active_usernames": [bot.username], "editable_username": bot.username] as [String: Any],
                                                   "type": ["@type": "userTypeBot", "can_connect_to_business": bot.business] as [String: Any], "status": ["@type": "userStatusEmpty"]] as [String: Any]]))
            apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": bot.id, "title": bot.name, "accent_color_id": 1, "type": ["@type": "chatTypePrivate", "user_id": bot.id] as [String: Any], "positions": [] as [Any]] as [String: Any]]))
        }
        if connected {
            self.connected = ["@type": "businessConnectedBot", "bot_user_id": Self.assistant, "recipients": BusinessRecipients(excludes: false, ids: [Int64.min + 2, 2001], never: [2003]).td,
                              "rights": ["@type": "businessBotRights", "can_reply": true, "can_read_messages": true, "can_edit_bio": true] as [String: Any]]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.manage(2005, paused: false) }
        }
        let isBots: (TDObject) -> Bool = { $0.object("type_filter")?.type == "searchChatTypeFilterBot" }
        server.on("searchPublicChats", when: isBots) { request in
            let query = (request.string("query") ?? "").lowercased()
            let ids = Self.bots.filter { $0.username.hasPrefix(query) }.map(\.id)
            return TDObject("chats", ["total_count": ids.count, "chat_ids": ids])
        }
        server.on("searchChatsOnServer", when: isBots) { request in
            let ids: [Int64] = "weather_bot".hasPrefix((request.string("query") ?? "").lowercased()) ? [2004] : []
            return TDObject("chats", ["total_count": ids.count, "chat_ids": ids])
        }
        server.on("getBusinessConnectedBot") { [weak self] _ in
            guard let bot = self?.connected else { return TDObject("error", ["code": 404, "message": "Not Found"]) }
            return TDObject("businessConnectedBotInfo", ["bot": bot, "connection_date": 1_790_000_000, "device_model": "Linux", "location": ""])
        }
        server.on("setBusinessConnectedBot") { [weak self] in self?.connected = $0.object("bot")?.fields; return TDObject("ok") }
        server.on("deleteBusinessConnectedBot") { [weak self] _ in self?.connected = nil; self?.manage(2005, paused: nil); return TDObject("ok") }
        server.on("toggleBusinessConnectedBotChatIsPaused") { [weak self] in self?.manage($0.int("chat_id") ?? 0, paused: $0.bool("is_paused")); return TDObject("ok") }
        server.on("removeBusinessConnectedBotFromChat") { [weak self] in self?.manage($0.int("chat_id") ?? 0, paused: nil); return TDObject("ok") }
    }

    private func manage(_ chat: Int64, paused: Bool?) {
        var fields: [String: Any] = ["chat_id": chat]
        if let paused {
            fields["business_bot_manage_bar"] = ["@type": "businessBotManageBar", "bot_user_id": Self.assistant, "manage_url": "https://t.me/loom_assistant_bot", "is_bot_paused": paused, "can_bot_reply": true] as [String: Any]
        }
        server.push(TDObject("updateChatBusinessBotManageBar", fields))
    }
}

import AlkuCore
import Foundation
import TDClient

/// Demo mode's secret chats: a new one waits for a moment, then the other person "comes online".
public enum DemoSecretChats {
    static let base: Int64 = -2_000_000_000_000
    public static let first: Int64 = base + 1000

    /// Invented bytes, for the key's picture.
    public static func key(_ seed: Int64) -> String {
        Data((0..<36).map { UInt8(truncatingIfNeeded: (Int64($0) * 73 + seed * 31) ^ Int64($0 * $0 * 7)) }).base64EncodedString()
    }

    static func secret(_ id: Int64, _ user: Int64, _ state: SecretChatState, outbound: Bool = true) -> TDObject {
        TDObject("updateSecretChat", ["secret_chat": ["@type": "secretChat", "id": id, "user_id": user, "is_outbound": outbound, "layer": 144,
                                                      "state": ["@type": state.rawValue], "key_hash": state == .waiting ? "" : key(id)] as [String: Any]])
    }

    static func chat(_ id: Int64, _ user: Int64, _ title: String) -> [String: Any] {
        ["@type": "chat", "id": base + id, "title": title, "accent_color_id": 4, "type": ["@type": "chatTypeSecret", "secret_chat_id": id, "user_id": user] as [String: Any],
         "unread_count": 0, "message_auto_delete_time": 0, "notification_settings": ["@type": "chatNotificationSettings", "mute_for": 0] as [String: Any],
         "positions": [["@type": "chatPosition", "list": ["@type": "chatListMain"], "order": String(20_000_000 + id), "is_pinned": true] as [String: Any]]]
    }

    public static func install(_ server: FakeTDServer, account: Account, state: String?) {
        var next: Int64 = 1000
        server.on("createNewSecretChat") { request in
            next += 1
            let id = next, user = request.int("user_id") ?? 0
            let made = chat(id, user, account.store.users[user]?.name ?? "")
            server.push(secret(id, user, .waiting))
            server.push(TDObject("updateNewChat", ["chat": made]))
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { server.push(secret(id, user, .ready)) }
            return TDObject("chat", made)
        }
        server.on("setChatMessageAutoDeleteTime") { request in
            server.push(TDObject("updateChatMessageAutoDeleteTime", ["chat_id": request.int("chat_id") ?? 0, "message_auto_delete_time": request.int("message_auto_delete_time") ?? 0]))
            return TDObject("ok")
        }
        server.on("deleteChat") { request in
            let chat = request.int("chat_id") ?? 0
            if let user = account.store.secretChat(chat)?.int("user_id") { server.push(secret(chat - base, user, .closed)) }
            return TDObject("ok")
        }
        guard let state else { return }
        let known: SecretChatState = state == "waiting" ? .waiting : state == "closed" ? .closed : .ready
        // Once the invented chats are in.
        DispatchQueue.main.async {
            account.store.apply(secret(1000, 2003, known, outbound: state != "empty"))
            var fields = chat(1000, 2003, "Lena")
            if state == "ready" || state == "closed" {
                let now = Int(Date().timeIntervalSince1970)
                let messages = [("Is this one only between us?", false, 300), ("Yes. Compare the key pictures and see.", true, 240), ("They are the same 👍", false, 60)].enumerated().map { i, m in
                    TDObject("message", ["id": 30_000 + i, "chat_id": first, "date": now - m.2, "is_outgoing": m.1,
                                         "sender_id": ["@type": "messageSenderUser", "user_id": m.1 ? 1000 : 2003] as [String: Any],
                                         "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": m.0, "entities": [Any]()] as [String: Any]] as [String: Any]])
                }
                account.history.insert(messages)
                fields["last_message"] = messages.last!.fields
            }
            account.history.markLoaded(first)
            account.store.apply(TDObject("updateNewChat", ["chat": fields]))
            account.onChange?("updateNewChat")
        }
    }
}

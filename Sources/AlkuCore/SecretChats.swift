import Foundation
import TDClient

/// Secret chats: end-to-end encrypted, kept on this computer only, and there only when the database is encrypted
/// (`use_secret_chats`, Account.swift). TDLib does the exchange of keys; this is what the client asks of it.
public enum SecretChatState: String {
    /// The other person has not come online yet.
    case waiting = "secretChatStatePending"
    case ready = "secretChatStateReady"
    case closed = "secretChatStateClosed"
}

/// What both sides see of a secret chat's key: a picture and 32 bytes as text. If they are the same on both devices,
/// nobody stands between them.
public struct SecretChatKey: Equatable {
    /// The 36 bytes of `key_hash`: 16 of the key's SHA-1, then 20 of its SHA-256.
    public let bytes: [UInt8]

    /// From `secretChat.key_hash` (base64 in JSON); nil until the key is made.
    public init?(_ base64: String?) {
        guard let base64, let data = Data(base64Encoded: base64), data.count >= 36 else { return nil }
        bytes = [UInt8](data.prefix(36))
    }

    public var sha1: [UInt8] { Array(bytes[0..<16]) }
    public var sha256: [UInt8] { Array(bytes[16..<32]) }

    /// SecretChatKeyVisualization: 12 by 12 squares, two bits each from the lowest up.
    public static let side = 12
    public static let colors: [UInt32] = [0xFFFFFF, 0xD5E6F3, 0x2D5775, 0x2F99C9]
    public var squares: [UInt32] {
        (0..<Self.side * Self.side).map { Self.colors[Int(bytes[$0 / 4] >> UInt8($0 % 4 * 2)) & 3] }
    }
}

public enum SecretTimer {
    /// The Mac's values (ChatInputActionsShared.secretTimerItems) by unit; its 30 single seconds are thinned out to fit a menu.
    public static let values: [(unit: String, seconds: [Int])] = [
        ("Seconds", [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 15, 20, 25, 30]),
        ("Minutes", [1, 2, 3, 4, 5, 10, 15, 30].map { $0 * 60 }),
        ("Hours", [1, 2, 3, 5, 8, 12, 24].map { $0 * 3600 }),
        ("Days", [1, 2, 3, 4, 5, 6].map { $0 * 86400 }),
        ("Weeks", [7 * 86400]),
    ]
}

extension Store {
    /// The `secretChat` behind a chat; nil for every other chat.
    public func secretChat(_ chatId: Int64) -> TDObject? {
        guard let type = chats[chatId]?.raw.object("type"), type.type == "chatTypeSecret" else { return nil }
        return type.int("secret_chat_id").flatMap { secretChats[$0] }
    }

    public func secretState(_ chatId: Int64) -> SecretChatState? { secretChat(chatId)?.object("state").flatMap { SecretChatState(rawValue: $0.type) } }
    public func secretKey(_ chatId: Int64) -> SecretChatKey? { SecretChatKey(secretChat(chatId)?.string("key_hash")) }
}

extension Account {
    /// Asks a person for a new secret chat and returns it, waiting for them. Each call makes another chat, as in every
    /// Telegram client.
    @MainActor public func startSecretChat(with userId: Int64) async throws -> Int64 {
        guard isEncrypted || client.fake != nil else { throw TDError(code: 400, message: "SECRET_CHATS_NEED_ENCRYPTION") }
        let chat = try await client.request(TDObject("createNewSecretChat", ["user_id": userId]))
        guard let id = chat.int("id") else { throw TDError(code: 500, message: "No chat") }
        if store.chats[id] == nil { store.apply(TDObject("updateNewChat", ["chat": chat.fields])) }
        return id
    }

    /// Ends a secret chat and deletes its messages on both sides (`deleteChat` does that), then takes it off the list. TDLib
    /// refuses to delete only this side while the chat is open; `revoke` in an ended one means this side only.
    public func secretRemoval(_ chatId: Int64) -> [TDObject] {
        let forget = TDObject("deleteChatHistory", ["chat_id": chatId, "remove_from_chat_list": true, "revoke": true])
        return store.secretState(chatId) == .closed ? [forget] : [TDObject("deleteChat", ["chat_id": chatId]), forget]
    }

    /// A request as it may go to a secret chat: unless the user agreed, TDLib is told not to look the text's links up (it asks
    /// Telegram's servers, which then learn them).
    public func guarded(_ request: TDObject, to chatId: Int64) -> TDObject {
        let chatId = request.int("chat_id") ?? chatId
        guard HistoryStore.isSecret(chatId), !secretLinkPreviews, request.type == "sendMessage",
              var content = request["input_message_content"] as? [String: Any], content["@type"] as? String == "inputMessageText" else { return request }
        content["link_preview_options"] = SendOptions.LinkPreview(disabled: true).td
        var request = request
        request["input_message_content"] = content
        return request
    }
}

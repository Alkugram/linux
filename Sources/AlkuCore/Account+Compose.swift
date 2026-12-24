import Foundation
import TDClient

/// Making groups and channels, their photo and public link.
extension Account {
    /// A photo to upload as a chat's (`setChatPhoto`): a square JPEG.
    public static func chatPhoto(_ path: String) -> [String: Any] {
        ["@type": "inputChatPhotoStatic", "photo": ["@type": "inputFileLocal", "path": path] as [String: Any]]
    }

    /// A new group with these people; the chat's id and who could not be added (their privacy settings).
    /// Without members a supergroup is made: TDLib makes a basic group with at least one other person only.
    @MainActor public func createGroup(title: String, members: [Int64], autoDelete: Int, photo: String? = nil) async throws -> (chat: Int64, refused: [Int64]) {
        let chat: Int64, refused: [Int64]
        if members.isEmpty {
            chat = try await createSupergroup(title: title, channel: false, about: "", autoDelete: autoDelete)
            refused = []
        } else {
            let result = try await client.request(TDObject("createNewBasicGroupChat", ["user_ids": members, "title": title, "message_auto_delete_time": autoDelete]))
            guard let id = result.int("chat_id"), id != 0 else { throw TDError(code: 500, message: "") }
            chat = id
            refused = (result.object("failed_to_add_members")?.objects("failed_to_add_members") ?? []).compactMap { $0.int("user_id") }
        }
        if let photo { try? await setPhoto(chat, photo) }
        return (chat, refused)
    }

    @MainActor public func createChannel(title: String, about: String, photo: String? = nil) async throws -> Int64 {
        let chat = try await createSupergroup(title: title, channel: true, about: about, autoDelete: 0)
        if let photo { try? await setPhoto(chat, photo) }
        return chat
    }

    @MainActor public func createSupergroup(title: String, channel: Bool, about: String, autoDelete: Int) async throws -> Int64 {
        let chat = try await client.request(TDObject("createNewSupergroupChat", [
            "title": title, "is_forum": false, "is_channel": channel, "description": about, "message_auto_delete_time": autoDelete, "for_import": false,
        ]))
        guard let id = chat.int("id"), id != 0 else { throw TDError(code: 500, message: "") }
        return id
    }

    @MainActor public func setPhoto(_ chatId: Int64, _ path: String) async throws {
        _ = try await client.request(TDObject("setChatPhoto", ["chat_id": chatId, "photo": Self.chatPhoto(path)]))
    }

    /// A public link for a group or channel ("" makes it private).
    @MainActor public func setUsername(_ chatId: Int64, _ username: String) async throws {
        guard let id = store.chats[chatId]?.raw.object("type")?.int("supergroup_id"), id != 0 else { return }
        _ = try await client.request(TDObject("setSupergroupUsername", ["supergroup_id": id, "username": username]))
    }

    /// What is wrong with a public link, as compose.username_status.loom names it; nil when only the server knows.
    public static func usernameProblem(_ name: String) -> String? {
        if name.hasPrefix("_") { return "underscoreStart" }
        if name.hasSuffix("_") { return "underscoreEnd" }
        if name.first?.isNumber == true { return "digitStart" }
        if name.contains(where: { !($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_")) }) { return "invalid" }
        if name.utf16.count < 5 { return "tooShort" }
        return nil
    }

    /// The same, asking the server: "available" when the link can be taken. `chat` 0: a chat not made yet.
    @MainActor public func checkUsername(_ name: String, chat: Int64 = 0) async -> String {
        if let problem = Self.usernameProblem(name) { return problem }
        let result = try? await client.request(TDObject("checkChatUsername", ["chat_id": chat, "username": name]))
        switch result?.type {
        case "checkChatUsernameResultOk": return "available"
        case "checkChatUsernameResultUsernameOccupied": return "taken"
        case "checkChatUsernameResultUsernamePurchasable": return "purchaseAvailable"
        case "checkChatUsernameResultPublicChatsTooMany": return "tooMany"
        default: return "invalid"
        }
    }
}

extension Account {
    /// Adds people to a group or channel; who could not be added.
    @MainActor public func addMembers(_ users: [Int64], to chatId: Int64) async throws -> [Int64] {
        let result = try await client.request(TDObject("addChatMembers", ["chat_id": chatId, "user_ids": users]))
        return result.objects("failed_to_add_members").compactMap { $0.int("user_id") }
    }
}

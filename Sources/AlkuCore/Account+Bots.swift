import Foundation
import TDClient

/// The account's own bots (`userTypeBot.can_be_edited`): what their owner may change without @BotFather. Texts are the
/// ones for every language.
extension Account {
    public func ownsBot(_ user: Int64) -> Bool {
        guard let type = store.users[user]?.raw.object("type") else { return false }
        return type.type == "userTypeBot" && type.bool("can_be_edited")
    }

    public struct BotTexts: Equatable {
        public var name: String, about: String, description: String
        public init(name: String, about: String, description: String) { (self.name, self.about, self.description) = (name, about, description) }
    }

    @MainActor private func bot(_ type: String, _ bot: Int64, _ fields: [String: Any] = [:]) async throws -> TDObject {
        try await client.request(TDObject(type, fields.merging(["bot_user_id": bot]) { $1 }))
    }

    @MainActor public func botTexts(_ user: Int64) async throws -> BotTexts {
        func text(_ type: String) async throws -> String { try await bot(type, user, ["language_code": ""]).string("text") ?? "" }
        return BotTexts(name: try await text("getBotName"), about: try await text("getBotInfoShortDescription"), description: try await text("getBotInfoDescription"))
    }
    /// Sends what differs from `old`.
    @MainActor public func setBotTexts(_ user: Int64, _ new: BotTexts, from old: BotTexts) async throws {
        if new.name != old.name { _ = try await bot("setBotName", user, ["language_code": "", "name": new.name]) }
        if new.about != old.about { _ = try await bot("setBotInfoShortDescription", user, ["language_code": "", "short_description": new.about]) }
        if new.description != old.description { _ = try await bot("setBotInfoDescription", user, ["language_code": "", "description": new.description]) }
    }
    @MainActor public func setBotPhoto(_ user: Int64, _ photo: [String: Any]?) async throws {
        var fields: [String: Any] = [:]
        if let photo { fields["photo"] = photo }
        _ = try await bot("setBotProfilePhoto", user, fields)
    }

    @MainActor public func setBotUsernameActive(_ user: Int64, _ name: String, _ on: Bool) async throws { _ = try await bot("toggleBotUsernameIsActive", user, ["username": name, "is_active": on]) }
    @MainActor public func reorderBotUsernames(_ user: Int64, _ names: [String]) async throws { _ = try await bot("reorderBotActiveUsernames", user, ["usernames": names]) }

    /// The previews shown to everyone whose language has none of its own.
    @MainActor public func botPreviews(_ user: Int64) async throws -> [TDObject] { try await bot("getBotMediaPreviewInfo", user, ["language_code": ""]).objects("previews") }
    /// Adds a preview, or puts it in the place of `file`'s. Answers once it is uploaded.
    @MainActor public func putBotPreview(_ user: Int64, _ content: [String: Any], for file: Int64? = nil) async throws {
        var fields: [String: Any] = ["language_code": "", "content": content]
        if let file { fields["file_id"] = file }
        _ = try await bot(file == nil ? "addBotMediaPreview" : "editBotMediaPreview", user, fields)
    }
    @MainActor public func reorderBotPreviews(_ user: Int64, _ files: [Int64]) async throws { _ = try await bot("reorderBotMediaPreviews", user, ["language_code": "", "file_ids": files]) }
    @MainActor public func deleteBotPreviews(_ user: Int64, _ files: [Int64]) async throws { _ = try await bot("deleteBotMediaPreviews", user, ["language_code": "", "file_ids": files]) }
}

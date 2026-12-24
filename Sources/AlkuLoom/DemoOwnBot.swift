import AlkuCore
import Foundation
import TDClient

/// Demo mode's own bot (7301): its texts, usernames and previews, which change on the demo server.
extension DemoAdmin {
    static let ownBot: Int64 = 7301

    func installOwnBot() {
        let bot = Self.ownBot, now = Int(Date().timeIntervalSince1970)
        var texts = ["Name": "Kitchen Timer", "InfoShortDescription": "Counts down while you cook", "InfoDescription": "Send me a dish or a time, and I will tell you when it is ready."]
        var active = ["kitchentimerbot", "pasta_bot"], disabled = ["egg_timer_bot"], photo: [String: Any]?
        func user() -> TDObject {
            var fields: [String: Any] = ["@type": "user", "id": bot, "first_name": texts["Name"] ?? "", "last_name": "", "status": ["@type": "userStatusEmpty"] as [String: Any],
                                         "type": ["@type": "userTypeBot", "can_be_edited": true, "has_main_web_app": true, "active_user_count": 420] as [String: Any],
                                         "usernames": ["@type": "usernames", "active_usernames": active, "disabled_usernames": disabled, "editable_username": "kitchentimerbot"] as [String: Any]]
            if let photo { fields["profile_photo"] = photo }
            return TDObject("updateUser", ["user": fields])
        }
        account.store.apply(user())
        account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": bot, "title": "Kitchen Timer", "accent_color_id": 4, "type": ["@type": "chatTypePrivate", "user_id": bot] as [String: Any]] as [String: Any]]))
        func on(_ type: String, _ answer: @escaping (TDObject) -> TDObject) {
            server.on(type, when: { ($0.int("bot_user_id") ?? $0.int("user_id")) == bot }, answer)
        }
        func failed(_ message: String) -> TDObject { TDObject("error", ["code": 400, "message": message]) }
        on("createPrivateChat") { [unowned self] _ in account.store.chats[bot]?.raw ?? failed("USER_ID_INVALID") }
        for (name, field) in [("Name", "name"), ("InfoShortDescription", "short_description"), ("InfoDescription", "description")] {
            on("getBot" + name) { _ in TDObject("text", ["text": texts[name] ?? ""]) }
            on("setBot" + name) { [unowned self] request in
                texts[name] = request.string(field) ?? ""
                if name == "Name" { server.push(user()); server.push(TDObject("updateChatTitle", ["chat_id": bot, "title": texts[name] ?? ""])) }
                return TDObject("ok")
            }
        }
        on("setBotProfilePhoto") { [unowned self] request in
            photo = request.object("photo") == nil ? nil : ["@type": "profilePhoto", "id": "73"]
            server.push(user())
            return TDObject("ok")
        }
        on("getUserFullInfo") { _ in
            func start(_ what: String) -> [String: Any] { ["@type": "internalLinkTypeBotStart", "bot_username": "botfather", "start_parameter": "kitchentimerbot" + what, "autostart": true] }
            return TDObject("userFullInfo", ["bot_info": ["@type": "botInfo", "short_description": texts["InfoShortDescription"] ?? "", "description": texts["InfoDescription"] ?? "", "has_media_previews": true,
                                                          "edit_commands_link": start("-commands"), "edit_description_media_link": start("-intro"), "edit_settings_link": start("")] as [String: Any]])
        }
        server.on("getInternalLink", when: { $0.object("type")?.type == "internalLinkTypeBotStart" }) { request in
            TDObject("httpUrl", ["url": "https://t.me/\(request.object("type")?.string("bot_username") ?? "")?start=\(request.object("type")?.string("start_parameter") ?? "")"])
        }
        on("toggleBotUsernameIsActive") { [unowned self] request in
            let name = request.string("username") ?? "", turnsOn = request.bool("is_active")
            guard turnsOn || active.count > 1 else { return failed("USERNAME_NOT_MODIFIED") }
            active.removeAll { $0 == name }
            disabled.removeAll { $0 == name }
            if turnsOn { active.append(name) } else { disabled.insert(name, at: 0) }
            server.push(user())
            return TDObject("ok")
        }
        on("reorderBotActiveUsernames") { [unowned self] request in
            active = request.strings("usernames")
            server.push(user())
            return TDObject("ok")
        }

        var nextFile: Int64 = 73_010
        func preview(_ picture: Int, ago: Int) -> [String: Any] {
            nextFile += 1
            let file: [String: Any] = ["@type": "file", "id": nextFile, "local": ["@type": "localFile", "is_downloading_completed": true, "path": "demo:story:\(picture)"] as [String: Any]]
            return ["@type": "botMediaPreview", "date": now - ago, "content": ["@type": "storyContentPhoto", "photo": ["@type": "photo", "sizes": [["@type": "photoSize", "type": "w", "width": 1080, "height": 1920, "photo": file] as [String: Any]]] as [String: Any]] as [String: Any]]
        }
        func id(_ preview: [String: Any]) -> Int64? { AdminBotPreviewsPage.file(TDObject(preview)) }
        var previews = [preview(1, ago: 86_400), preview(4, ago: 90_000), preview(6, ago: 172_800)]
        on("getBotMediaPreviewInfo") { _ in TDObject("botMediaPreviewInfo", ["previews": previews, "language_codes": [String]()]) }
        on("addBotMediaPreview") { _ in
            previews.insert(preview(previews.count, ago: 0), at: 0)
            return TDObject(previews[0])
        }
        on("editBotMediaPreview") { request in
            guard let index = previews.firstIndex(where: { id($0) == request.int("file_id") }) else { return failed("MEDIA_INVALID") }
            previews[index] = preview(7, ago: 0)
            return TDObject(previews[index])
        }
        on("reorderBotMediaPreviews") { request in
            previews = request.ids("file_ids").compactMap { file in previews.first { id($0) == file } }
            return TDObject("ok")
        }
        on("deleteBotMediaPreviews") { request in
            previews.removeAll { id($0).map(request.ids("file_ids").contains) == true }
            return TDObject("ok")
        }
    }
}

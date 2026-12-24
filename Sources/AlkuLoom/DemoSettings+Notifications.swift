import AlkuCore
import Foundation
import TDClient

extension DemoSettings {
    func installNotifications() {
        func scope(_ muted: Bool) -> [String: Any] {
            Self.object("scopeNotificationSettings", ["mute_for": muted ? 2_147_483_647 : 0, "sound_id": "-1", "show_preview": true, "use_default_mute_stories": true, "mute_stories": false,
                                                      "story_sound_id": "-1", "show_story_poster": true, "disable_pinned_message_notifications": false, "disable_mention_notifications": false])
        }
        var scopes = ["notificationSettingsScopePrivateChats": scope(false), "notificationSettingsScopeGroupChats": scope(false), "notificationSettingsScopeChannelChats": scope(true)]
        let source: (String) -> [String: Any] = { ["@type": "reactionNotificationSource" + $0] }
        let fresh = Self.object("reactionNotificationSettings", ["message_reaction_source": source("Contacts"), "story_reaction_source": source("Contacts"),
                                                                 "poll_vote_source": source("All"), "sound_id": "-1", "show_preview": true])
        var reactions = fresh
        var sounds: [[String: Any]] = [("Harbor.mp3", 1), ("Paper Plane.mp3", 2)].map { title, id in
            Self.object("notificationSound", ["id": String(id), "duration": 2, "date": 1, "title": title, "data": "",
                                              "sound": Self.object("file", ["id": 870_000 + id, "local": Self.object("localFile", ["is_downloading_completed": true, "path": ChatHistoryLibrary.demoClip("voice.ogg") ?? ""])])])
        }
        server.on("getScopeNotificationSettings") { request in TDObject(scopes[request.object("scope")?.type ?? ""] ?? scope(false)) }
        server.on("setScopeNotificationSettings") { [unowned self] request in
            guard let name = request.object("scope")?.type, let settings = request.object("notification_settings") else { return DemoSecurity.error("SCOPE_INVALID") }
            scopes[name] = settings.fields
            server.push(TDObject("updateScopeNotificationSettings", ["scope": ["@type": name], "notification_settings": settings.fields]))
            return TDObject("ok")
        }
        account?.store.apply(TDObject("updateReactionNotificationSettings", ["notification_settings": reactions]))
        server.on("setReactionNotificationSettings") { [unowned self] request in
            reactions = request.object("notification_settings")?.fields ?? reactions
            server.push(TDObject("updateReactionNotificationSettings", ["notification_settings": reactions]))
            return TDObject("ok")
        }
        let none = TDObject("chats", ["total_count": 0, "chat_ids": [Any]()])
        server.on("getChatNotificationSettingsExceptions", none)
        server.on("getStoryNotificationSettingsExceptions", none)
        server.on("setChatNotificationSettings") { [unowned self] request in
            server.push(TDObject("updateChatNotificationSettings", ["chat_id": request.int("chat_id") ?? 0, "notification_settings": request.object("notification_settings")?.fields ?? [:]]))
            return TDObject("ok")
        }
        server.on("getSavedNotificationSounds") { _ in TDObject("notificationSounds", ["notification_sounds": sounds]) }
        server.on("addSavedNotificationSound") { request in
            let path = request.object("sound")?.string("path") ?? "", id = 10 + sounds.count
            let sound = Self.object("notificationSound", ["id": String(id), "duration": 2, "date": 1, "title": (path as NSString).lastPathComponent, "data": "",
                                                          "sound": Self.object("file", ["id": 870_000 + id, "local": Self.object("localFile", ["is_downloading_completed": true, "path": path])])])
            sounds.insert(sound, at: 0)
            return TDObject(sound)
        }
        server.on("removeSavedNotificationSound") { request in
            sounds.removeAll { $0["id"] as? String == request.string("notification_sound_id") }
            return TDObject("ok")
        }
        server.on("resetAllNotificationSettings") { [unowned self] _ in
            for name in scopes.keys {
                scopes[name] = scope(false)
                server.push(TDObject("updateScopeNotificationSettings", ["scope": ["@type": name], "notification_settings": scope(false)]))
            }
            reactions = fresh
            for id in account?.store.chats.keys.sorted() ?? [] {
                server.push(TDObject("updateChatNotificationSettings", ["chat_id": id, "notification_settings": Self.object("chatNotificationSettings", [
                    "use_default_mute_for": true, "mute_for": 0, "use_default_sound": true, "sound_id": "0", "use_default_show_preview": true, "show_preview": true,
                    "use_default_mute_stories": true, "mute_stories": false, "use_default_story_sound": true, "story_sound_id": "0", "use_default_show_story_poster": true,
                    "show_story_poster": true, "use_default_disable_pinned_message_notifications": true, "disable_pinned_message_notifications": false,
                    "use_default_disable_mention_notifications": true, "disable_mention_notifications": false,
                ])]))
            }
            return TDObject("ok")
        }
        server.on("setOption") { [unowned self] request in
            server.push(TDObject("updateOption", ["name": request.string("name") ?? "", "value": request.object("value")?.fields ?? [:]]))
            return TDObject("ok")
        }
    }
}

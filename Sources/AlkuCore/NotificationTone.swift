import Foundation
import TDClient

/// A notification's sound as the Mac's pages name it: "default", "none", "modern.<n>", "classic.<n>" (the app's own tones)
/// or "cloud.<id>" (one the user keeps on the server). TDLib carries only none (0), default (-1) and cloud ids, so a tone of
/// the app's own picked for a category or a chat is kept on this device, over the server's "default".
public enum NotificationTone {
    public static func id(_ sound: Int64) -> String { sound == 0 ? "none" : sound == -1 ? "default" : "cloud.\(sound)" }
    public static func isLocal(_ id: String) -> Bool { id.hasPrefix("modern.") || id.hasPrefix("classic.") }
    /// TDLib's sound id for a tone.
    public static func sound(_ id: String) -> Int64 { id == "none" ? 0 : id.hasPrefix("cloud.") ? Int64(id.dropFirst(6)) ?? -1 : -1 }

    /// The bundled file of a tone (the Mac's Resources/notifies), nil for none and cloud tones.
    public static func file(_ id: String) -> String? {
        let parts = id.split(separator: ".")
        if id == "default" { return "100" }
        guard parts.count == 2, let n = Int(parts[1]) else { return nil }
        return parts[0] == "modern" && (0..<12).contains(n) ? "\(n + 100)" : parts[0] == "classic" && (0..<8).contains(n) ? "\(n + 2)" : nil
    }

    public static let categories = [
        "notificationSettingsScopePrivateChats": "privateChats", "notificationSettingsScopeGroupChats": "groupChats", "notificationSettingsScopeChannelChats": "channels",
    ]
    /// LocalSettings' keys of tones kept here.
    public static func key(category: String) -> String { "notifications.tone.scope.\(category)" }
    public static func key(chat: Int64, stories: Bool = false) -> String { "notifications.tone.\(stories ? "stories" : "chat").\(chat)" }

    /// A chat's own tone: "default" when it follows its category.
    public static func own(_ chat: TDObject, stories: Bool = false, local: (String) -> String?) -> String {
        let id = chat.int("id") ?? 0
        guard let settings = chat.object("notification_settings"), settings.fields[stories ? "use_default_story_sound" : "use_default_sound"] != nil,
              !settings.bool(stories ? "use_default_story_sound" : "use_default_sound") else { return local(key(chat: id, stories: stories)) ?? "default" }
        return Self.id(settings.int(stories ? "story_sound_id" : "sound_id") ?? 0)
    }

    /// What a new message in the chat sounds like: the chat's tone, else its category's, else the app's.
    public static func effective(_ chat: TDObject, store: Store, local: (String) -> String?) -> String {
        let own = own(chat, local: local)
        if own != "default" { return own }
        let scope = Store.notificationScope(chat)
        let server = store.scopeNotifications[scope].map { id($0.int("sound_id") ?? -1) } ?? "default"
        let category = server == "default" ? local(key(category: categories[scope] ?? "")) ?? server : server
        return category == "default" ? local("notifications.tone") ?? "default" : category
    }
}

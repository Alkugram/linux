import Foundation

/// What AlkuGram for Linux keeps on this device only: the theme, the language, AlkuGram's own switches (the Mac's
/// `AlkuGramSettingsStore` keys) and the device's notification and media preferences. A JSON object in
/// `~/.config/AlkuGram/settings.json` (`$XDG_CONFIG_HOME/AlkuGram`, or `$ALKUGRAM_CONFIG_DIR`); demo mode keeps its own
/// file in its temporary directory so that it never changes the user's.
public final class LocalSettings {
    public static var shared = LocalSettings(url: LocalSettings.defaultURL())

    /// Whether links sent in secret chats may be looked up by Telegram's servers; absent until the user has been asked.
    public static let secretPreviews = "secret.linkPreviews"

    public let url: URL
    private var values: [String: Any]
    /// Told the key that changed.
    public var onChange: ((String) -> Void)?

    public init(url: URL) {
        self.url = url
        if let data = try? Data(contentsOf: url), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            values = object
        } else {
            values = [:]
        }
    }

    public static func defaultURL(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let dir = environment["ALKUGRAM_CONFIG_DIR"], !dir.isEmpty { return URL(fileURLWithPath: dir).appendingPathComponent("settings.json") }
        let base = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory() + "/.config"
        return URL(fileURLWithPath: base).appendingPathComponent("AlkuGram/settings.json")
    }

    /// The Mac's defaults for AlkuGram's switches (`AlkuGramSettingsStore.defaults`) and the device preferences.
    public static let defaults: [String: Any] = [
        "notifications.enabled": true, "notifications.previews": true, "notifications.attention": true,
        "notifications.inFocus": false, "notifications.allAccounts": true, "notifications.inAppSounds": true, "notifications.badge": true,
        "notifications.groups": true, "notifications.channels": false, "notifications.countMessages": true,
        "notifications.tone": "default", "data.autoDownload": true, "data.autoplayGifs": true, "data.autoplayVideos": true,
        "appearance.bubbles": true, "appearance.fontSize": 13, "appearance.greysContent": false, "panel.column": true,
        "general.emojiReplacements": true, "general.bigEmoji": true, "general.contactsTab": true, "general.callsTab": true, "general.tray": true,
        "power.lowBattery": 100, "power.stickers": true, "power.emoji": true, "power.emoji_effects": true, "power.animations": true, "power.blur": true,
        "stickers.suggest": "all", "stickers.loop": true, "stickers.dynamicOrder": true, "stickers.predictEmoji": true,
    ].merging(alkuGramDefaults) { $1 }

    public func string(_ key: String) -> String? { (values[key] ?? Self.defaults[key]) as? String }

    /// Any stored value (a JSON object, say).
    public func value(_ key: String) -> Any? { values[key] ?? Self.defaults[key] }

    public func bool(_ key: String) -> Bool {
        let value = values[key] ?? Self.defaults[key]
        return (value as? Bool) ?? (value as? NSNumber)?.boolValue ?? false
    }

    public func set(_ key: String, _ value: Any?) {
        values[key] = value
        save()
        onChange?(key)
    }

    public func number(_ key: String) -> Double? { ((values[key] ?? Self.defaults[key]) as? NSNumber)?.doubleValue }

    /// The stored keys that begin with `prefix`.
    public func keys(_ prefix: String) -> [String] { values.keys.filter { $0.hasPrefix(prefix) } }

    public func toggle(_ key: String) { set(key, !bool(key)) }

    /// Writes the file; a read-only configuration directory (the build container mounts it so) keeps the change in
    /// memory only.
    private func save() {
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try data.write(to: url, options: .atomic) } catch {
            FileHandle.standardError.write(Data("alkugram: cannot save \(url.path): \(error.localizedDescription)\n".utf8))
        }
    }
}

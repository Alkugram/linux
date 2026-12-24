import AlkuCore
import Foundation
import TDClient

/// The automatic download rules of Settings ▸ Data and Storage (the Mac's AutomaticMediaDownloadSettings), kept on this
/// device: which kinds of chats download photos, videos (GIFs too) and files by themselves, and up to which size.
/// Every download that nobody asked for with a click goes through `allows`.
public struct AutoDownload: Equatable {
    public enum Kind: String, CaseIterable { case photo, video, file }

    public struct Rule: Equatable {
        public var privateChats: Bool, groups: Bool, channels: Bool
        /// Bytes; nil: any size.
        public var size: Int64?
    }

    /// The slider's steps.
    public static let sizes: [Int64] = [1, 5, 10, 50, 100, 300, 500, 2000].map { $0 << 20 }
    public static let defaults: [Kind: Rule] = [
        .photo: Rule(privateChats: true, groups: true, channels: true, size: nil),
        .video: Rule(privateChats: true, groups: true, channels: true, size: 10 << 20),
        .file: Rule(privateChats: false, groups: false, channels: false, size: 10 << 20),
    ]
    /// How much of a larger video is fetched ahead.
    public static let preloadBytes: Int64 = 2 << 20

    public static func rule(_ kind: Kind, _ settings: LocalSettings = .shared) -> Rule {
        guard let stored = settings.value("data.rule." + kind.rawValue) as? [String: Any], let base = defaults[kind] else { return defaults[kind]! }
        func flag(_ key: String, _ other: Bool) -> Bool { (stored[key] as? NSNumber)?.boolValue ?? other }
        return Rule(privateChats: flag("privateChats", base.privateChats), groups: flag("groups", base.groups), channels: flag("channels", base.channels),
                    size: (stored["size"] as? NSNumber)?.int64Value ?? base.size)
    }

    public static func set(_ kind: Kind, _ rule: Rule, _ settings: LocalSettings = .shared) {
        var stored: [String: Any] = ["privateChats": rule.privateChats, "groups": rule.groups, "channels": rule.channels]
        if let size = rule.size { stored["size"] = size }
        settings.set("data.rule." + kind.rawValue, rule == defaults[kind] ? nil : stored)
    }

    public static func isDefault(_ settings: LocalSettings = .shared) -> Bool {
        settings.bool("data.autoDownload") && Kind.allCases.allSatisfy { rule($0, settings) == defaults[$0] }
    }

    public static func reset(_ settings: LocalSettings = .shared) {
        for kind in Kind.allCases { settings.set("data.rule." + kind.rawValue, nil) }
        settings.set("data.autoDownload", true)
    }

    /// Whether the chat's kind may download it, whatever its size.
    static func covers(_ kind: Kind, in chat: ChatSummary?, _ settings: LocalSettings = .shared) -> Bool {
        guard settings.bool("data.autoDownload"), kind == .photo || Lockdown.rule(.automaticMedia) == .allow else { return false }
        let rule = rule(kind, settings)
        switch chat.map({ Store.notificationScope($0.raw) }) {
        case "notificationSettingsScopeGroupChats": return rule.groups
        case "notificationSettingsScopeChannelChats": return rule.channels
        default: return rule.privateChats
        }
    }

    /// Whether a file of `size` bytes in the chat downloads by itself.
    public static func allows(_ kind: Kind, size: Int64, in chat: ChatSummary?, _ settings: LocalSettings = .shared) -> Bool {
        covers(kind, in: chat, settings) && size <= rule(kind, settings).size ?? .max
    }

    /// Whether the beginning of a video over the limit is fetched ahead.
    public static func preloads(size: Int64, in chat: ChatSummary?, _ settings: LocalSettings = .shared) -> Bool {
        settings.bool("data.preloadVideos") && covers(.video, in: chat, settings) && size > rule(.video, settings).size ?? .max
    }
}

/// Where files are saved: the folder chosen in Settings ▸ Data and Storage, else the desktop's Downloads.
public enum DownloadFolder {
    public static var path: String {
        if let chosen = LocalSettings.shared.string("data.folder"), !chosen.isEmpty { return chosen }
        return MediaViewer.downloadsFolder
    }

    /// "~/Downloads".
    static var title: String {
        let home = NSHomeDirectory()
        return path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

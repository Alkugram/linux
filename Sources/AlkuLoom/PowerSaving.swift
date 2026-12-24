import Foundation
import LoomUI

/// Settings ▸ General ▸ Power Saving (LiteMode): what moves and what is blurred. Each key is off by itself, or all are while
/// the mode is on or the battery is low.
public enum PowerSaving {
    /// The Mac's keys in its order. Its `menu_animations` has nothing to stop here: the menus' icons stand still.
    public static let keys = ["video", "gif", "stickers", "emoji", "emoji_effects", "animations", "blur"]
    /// Percent of the battery, told by the host; nil without one or while it charges.
    public static var battery: Int?

    /// The desktop asks for no animations (the Mac's Reduce Motion), told by the host.
    public static var desktopReducesMotion = false

    public static func isOn(_ settings: LocalSettings = .shared) -> Bool {
        if settings.bool("power.enabled") { return true }
        let limit = Int(settings.number("power.lowBattery") ?? 100)
        return limit < 100 && (battery ?? 101) <= limit
    }

    /// The key's own switch. Videos and GIFs share theirs with Data and Storage ▸ Auto-Play Media.
    static func stored(_ key: String) -> String {
        switch key {
        case "video": return "data.autoplayVideos"
        case "gif": return "data.autoplayGifs"
        default: return "power." + key
        }
    }

    public static func allows(_ key: String, _ settings: LocalSettings = .shared) -> Bool { !isOn(settings) && settings.bool(stored(key)) }

    /// What Loom itself moves and blurs.
    public static func apply(_ settings: LocalSettings = .shared) {
        PlatformAccessibilitySettings.reduceMotion = desktopReducesMotion || !allows("animations", settings)
        MacGlass.blurs = allows("blur", settings)
    }
}

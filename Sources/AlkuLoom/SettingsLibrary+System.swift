import Foundation
import LoomCore

/// Settings ▸ General's rows about the desktop: the tray icon, starting with the system and starting hidden. What the desktop
/// has is told by the window (Tray+Host.swift, Startup+Host.swift).
public final class SystemRows {
    /// Whether the desktop shows a tray; nil until it has answered.
    public var hasTray: Bool? { didSet { if hasTray != oldValue { onChange?() } } }
    /// Reads and writes the desktop's startup entry; nil where there is none to write (a sandbox).
    public var autostart: (() -> Bool)?
    public var setAutostart: ((Bool) -> Void)?
    var onChange: (() -> Void)?
    public init() {}

    func fields(_ settings: LocalSettings) -> [String: Value] {
        let shown = settings.bool("general.tray")
        return ["statusBar": .bool(shown), "trayInfo": .string("AlkuGram.Linux.Tray." + (hasTray == false ? "None" : shown ? "On" : "Off")),
                "autostart": autostart.map { .bool($0()) } ?? .null, "startHidden": .bool(settings.bool("general.startHidden"))]
    }
}

extension SettingsLibrary {
    func installSystem(_ libraries: LoomLibraries) {
        system.onChange = { [weak self] in self?.publish(["generalSettings.state"]) }
    }

    /// The tray menu's Mute Notifications is the switch of Settings ▸ Notifications.
    public func setNotifications(_ on: Bool) {
        settings.set("notifications.enabled", on)
        publish(Self.notificationNames)
    }
}

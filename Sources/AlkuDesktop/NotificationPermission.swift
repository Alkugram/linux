import CGio
import Foundation

/// Whether the desktop lets AlkuGram's notifications through, as the Mac asks UNUserNotificationCenter: GNOME's switch per
/// app (Settings ▸ Notifications) and KDE's (System Settings ▸ Notifications). Elsewhere there is no such switch.
public enum NotificationPermission {
    public enum Status: String { case authorized, denied }

    public static func status(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Status {
        if let forced = environment["ALKUGRAM_NOTIFICATIONS"] { return Status(rawValue: forced) ?? .authorized }
        if kdeDenies(environment) || gnomeDenies(environment) { return .denied }
        return .authorized
    }

    static func desktops(_ environment: [String: String]) -> [String] {
        (environment["XDG_CURRENT_DESKTOP"] ?? "").lowercased().split(separator: ":").map(String.init)
    }

    /// `org.gnome.desktop.notifications.application` at the app's own path: GNOME writes the desktop file's name in
    /// lower case with dashes.
    static let gnomePath = "/org/gnome/desktop/notifications/application/"
        + String(DesktopNotifier.desktopEntry.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }) + "/"

    private static func gnomeDenies(_ environment: [String: String]) -> Bool {
        guard !Set(desktops(environment)).isDisjoint(with: ["gnome", "ubuntu", "unity", "pop", "budgie"]) else { return false }
        let name = "org.gnome.desktop.notifications.application"
        // An unknown schema would end the program: looked up first.
        guard let source = g_settings_schema_source_get_default(), let schema = g_settings_schema_source_lookup(source, name, 1) else { return false }
        defer { g_settings_schema_unref(schema) }
        guard g_settings_schema_has_key(schema, "enable") != 0, let settings = g_settings_new_with_path(name, gnomePath) else { return false }
        defer { g_object_unref(gpointer(settings)) }
        return g_settings_get_boolean(settings, "enable") == 0
    }

    private static func kdeDenies(_ environment: [String: String]) -> Bool {
        guard desktops(environment).contains("kde") else { return false }
        let folder = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory() + "/.config"
        guard let text = try? String(contentsOfFile: folder + "/plasmanotifyrc", encoding: .utf8) else { return false }
        return kdeDenies(text)
    }

    /// plasmanotifyrc: `[Applications][<desktop entry>]` with ShowPopups=false.
    static func kdeDenies(_ text: String) -> Bool {
        var inside = false
        for line in text.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("[") { inside = line == "[Applications][\(DesktopNotifier.desktopEntry)]"; continue }
            if inside, line.lowercased().replacingOccurrences(of: " ", with: "") == "showpopups=false" { return true }
        }
        return false
    }

    /// The desktop's own page of these switches.
    public static func openSystemSettings(_ environment: [String: String] = ProcessInfo.processInfo.environment) {
        let kde = desktops(environment).contains("kde")
        let commands = kde ? [["systemsettings", "kcm_notifications"], ["systemsettings5", "kcm_notifications"], ["kcmshell6", "kcm_notifications"]]
            : [["gnome-control-center", "notifications"]]
        let folders = (environment["PATH"] ?? "/usr/bin").split(separator: ":")
        for command in commands {
            guard let path = folders.map({ "\($0)/\(command[0])" }).first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { continue }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = Array(command.dropFirst())
            if (try? process.run()) != nil { return }
        }
    }
}

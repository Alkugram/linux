import Foundation

/// Starting with the desktop session: a desktop entry in `~/.config/autostart` (the XDG autostart specification). The file is
/// the setting: a desktop's own list of startup programs shows and changes the same one.
public struct Autostart {
    public let file: URL
    /// The program and its arguments.
    public var command: [String]

    public init(directory: URL, command: [String]) {
        file = directory.appendingPathComponent(AppIdentity.id + ".desktop")
        self.command = command
    }

    public static func defaultDirectory(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let base = environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory() + "/.config"
        return URL(fileURLWithPath: base).appendingPathComponent("autostart")
    }

    /// How the app is started from outside: the AppImage, the installed desktop entry's command, else this program.
    public static func program(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let image = environment["APPIMAGE"], !image.isEmpty { return image }
        let home = environment["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory() + "/.local/share"
        let system = environment["XDG_DATA_DIRS"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/local/share:/usr/share"
        for folder in [home] + system.split(separator: ":").map(String.init) {
            guard let text = try? String(contentsOfFile: folder + "/applications/\(AppIdentity.id).desktop", encoding: .utf8), let program = value("TryExec", in: text) else { continue }
            if !program.hasPrefix("/") || FileManager.default.isExecutableFile(atPath: program) { return program }
        }
        return (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")) ?? CommandLine.arguments[0]
    }

    static func value(_ key: String, in text: String) -> String? {
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0] == key { return parts[1] }
        }
        return nil
    }

    public var isOn: Bool {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
        return Self.value("Hidden", in: text) != "true" && Self.value("X-GNOME-Autostart-enabled", in: text) != "false"
    }

    /// Writes or removes the file.
    public func set(_ on: Bool) throws {
        let files = FileManager.default
        guard on else {
            if files.fileExists(atPath: file.path) { try files.removeItem(at: file) }
            return
        }
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    /// The app moved, or starts another way now: the file says so. An entry that is off, or not there, stays as it is.
    public func refresh() throws {
        if isOn, (try? String(contentsOf: file, encoding: .utf8)) != text { try set(true) }
    }

    var text: String {
        """
        [Desktop Entry]
        Type=Application
        Name=\(AppIdentity.name)
        Icon=\(AppIdentity.id)
        Exec=\(command.map(Self.quoted).joined(separator: " "))
        Terminal=false
        StartupNotify=false
        X-GNOME-Autostart-enabled=true

        """
    }

    /// An argument of an Exec line: quoted where it has to be, `%` doubled, and the backslashes once more for the file's strings.
    static func quoted(_ argument: String) -> String {
        let argument = argument.replacingOccurrences(of: "%", with: "%%")
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/-_.,:=+@%"))
        if !argument.isEmpty, argument.unicodeScalars.allSatisfy(plain.contains) { return argument }
        var text = ""
        for character in argument {
            switch character {
            case "\\": text += "\\\\\\\\"
            case "\"", "`", "$": text += "\\\\" + String(character)
            default: text.append(character)
            }
        }
        return "\"" + text + "\""
    }
}

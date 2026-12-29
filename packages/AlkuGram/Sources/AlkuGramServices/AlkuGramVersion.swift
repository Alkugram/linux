import Foundation

public enum AlkuGramVersion {
    public static let string = Bundle.main.object(forInfoDictionaryKey: "AlkuGramVersion") as? String ?? "13.5"
    public static let build = (Bundle.main.object(forInfoDictionaryKey: "AlkuGramBuild") as? String).flatMap(Int.init) ?? 4
}

public enum AlkuGramSystem {
    #if os(macOS)
    static let name = "macOS", platform = "macos"
    #elseif os(Windows)
    static let name = "Windows", platform = "windows"
    #else
    static let name = "Linux", platform = "linux"
    #endif

    static let release: String = {
        #if os(Linux)
        return linux((try? String(contentsOfFile: "/etc/os-release", encoding: .utf8)) ?? "")
        #else
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "\(name) \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
        #endif
    }()

    static func linux(_ osRelease: String) -> String {
        let lines = osRelease.split(separator: "\n")
        func value(_ key: String) -> String {
            lines.first { $0.hasPrefix(key + "=") }.map { $0.dropFirst(key.count + 1).filter { $0.isLetter || $0.isNumber || " .-_".contains($0) } } ?? ""
        }
        return String("Linux \(value("NAME")) \(value("VERSION_ID"))".trimmingCharacters(in: .whitespaces).prefix(32))
    }

    static let processor: String = {
        #if arch(arm64) && os(macOS)
        return "arm64"
        #elseif arch(arm64)
        return "aarch64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unknown"
        #endif
    }()
}

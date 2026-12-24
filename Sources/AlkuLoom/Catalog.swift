import Foundation
import LoomCore

/// The macOS client's host library catalog (`Mac/TelegramLibraries.json`, copied by `scripts/sync-mac-loom.sh`),
/// read the way `LoomTelegramLibraries` reads it, so the Mac's documents compile against the same declarations.
/// Implementations are added per library by this client; a declared function without one answers `null` or does
/// nothing.
public enum MacCatalog {
    public static let libraries: [String: LoomLibrary] = load()

    static func load() -> [String: LoomLibrary] {
        // The Mac's catalog, then AlkuGram for Linux's own libraries (Linux/AlkuGramLibraries.json).
        var entries: [[String: Any]] = []
        for (name, folder) in [("TelegramLibraries", "Mac"), ("AlkuGramLibraries", "Linux")] {
            guard let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: folder),
                  let data = try? Data(contentsOf: url),
                  let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                FileHandle.standardError.write(Data("alkugram: \(folder)/\(name).json missing\n".utf8))
                continue
            }
            entries += list
        }
        var result: [String: LoomLibrary] = [:]
        for entry in entries {
            guard let name = entry["name"] as? String, let summary = entry["summary"] as? String,
                  let functions = entry["functions"] as? [[String: Any]] else { continue }
            let sensitive = (entry["sensitive"] as? String).flatMap(sensitivity)
            let prefix = name + "."
            let built: [LoomFunction] = functions.compactMap { f in
                guard let fname = f["name"] as? String else { return nil }
                let parameters = f["parameters"] as? [String] ?? []
                return LoomFunction(fname.hasPrefix(prefix) ? fname : prefix + fname, parameters,
                                    parameterTypes: f["parameterTypes"] as? [String] ?? [],
                                    optional: min(f["optional"] as? Int ?? 0, parameters.count),
                                    kind: kind(f["kind"] as? String), access: access(f["access"] as? String),
                                    returnType: f["returnType"] as? String, permission: f["permission"] as? String,
                                    example: f["example"] as? String,
                                    sensitive: (f["sensitive"] as? String).flatMap(sensitivity) ?? sensitive,
                                    summary: f["summary"] as? String ?? "")
            }
            result[name] = LoomLibrary(name: name, summary: summary, sensitive: sensitive, functions: built)
        }
        return result
    }

    private static func kind(_ text: String?) -> LoomFunction.Kind {
        switch text {
        case "action": return .action
        case "source": return .source
        case "async": return .async
        default: return .pure
        }
    }

    private static func access(_ text: String?) -> LoomAccess {
        switch text {
        case "app": return .app
        case "user": return .user
        default: return .public
        }
    }

    private static func sensitivity(_ text: String) -> LoomSensitivity? {
        switch text {
        case "signIn": return .signIn
        case "security": return .security
        case "sessions": return .sessions
        case "account": return .account
        case "secrets": return .secrets
        case "money": return .money
        case "developer": return .developer
        case "connection": return .connection
        default: return nil
        }
    }
}

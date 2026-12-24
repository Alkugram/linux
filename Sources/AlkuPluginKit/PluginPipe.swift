import Foundation

/// The messages between the client and a plugin's process: one JSON object to a line.
public enum PluginPipe {
    public static let hostName = "alkugram-plugin-host"
    /// The longest line either side takes.
    public static let lineLimit = 12 << 20

    public static func line(_ message: [String: Any]) -> Data {
        guard JSONSerialization.isValidJSONObject(message), var data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else {
            return Data("{}\n".utf8)
        }
        data.append(10)
        return data
    }

    public static func object(_ text: String) -> [String: Any]? { object(Data(text.utf8)) }
    public static func object(_ data: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] }

    public static func json(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Cuts what arrives into lines. Nil from `add`: a line is longer than either side sends.
    public struct Lines {
        private var rest = Data()
        public init() {}
        public mutating func add(_ data: Data) -> [Data]? {
            rest.append(data)
            guard rest.contains(10) else { return rest.count > PluginPipe.lineLimit ? nil : [] }
            var lines = rest.split(separator: 10, omittingEmptySubsequences: false)
            rest = Data(lines.removeLast())
            return lines.contains { $0.count > PluginPipe.lineLimit } ? nil : lines.map { Data($0) }
        }
    }
}

/// How long the plugins' code may run at a time, in milliseconds. Python's are the Mac's.
public enum PluginLimits {
    public static let javaScript = 5000
    public static let pythonSend = 2000, pythonCall = 5000, pythonTask = 20000
    /// Python stops itself first; after this much more the process ends.
    public static let grace = 1500
    public static let memory = 512 << 20
    public static let storage = 1 << 20
    public static let source = 2 << 20
}

import Foundation

/// What a plugin's file says of itself: the `// @name` header of a JavaScript plugin, or exteraGram's `__name__ = "…"`.
/// AlkuGramPluginInfo and its parsers in the Mac's AlkuGramPlugins.swift.
public struct PluginInfo: Equatable {
    public var id: String
    public var name: String
    public var version: String
    public var description: String
    public var author: String
    public var isPython: Bool

    /// Nil for a file that is no plugin.
    public init?(source: String) {
        if let info = Self.python(source) { self = info; return }
        var fields: [String: String] = [:]
        for line in source.split(separator: "\n", omittingEmptySubsequences: false).prefix(40) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("//") else { continue }
            let body = trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)
            guard body.hasPrefix("@"), let space = body.firstIndex(of: " ") else { continue }
            fields[String(body[body.index(after: body.startIndex) ..< space])] = body[space...].trimmingCharacters(in: .whitespaces)
        }
        guard let name = fields["name"].map({ Self.shown($0) }), !name.isEmpty else { return nil }
        self.init(id: Self.fileName(fields["id"] ?? name), name: name, fields: fields, isPython: false)
    }

    private init(id: String, name: String, fields: [String: String], isPython: Bool) {
        self.id = id
        self.name = name
        version = Self.shown(fields["version"] ?? "1.0", limit: 20)
        description = Self.shown(fields["description"] ?? "", limit: 400)
        author = Self.shown(fields["author"] ?? "")
        self.isPython = isPython
    }

    private static func python(_ source: String) -> PluginInfo? {
        guard source.contains("BasePlugin") else { return nil }
        var fields: [String: String] = [:]
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("__"), let equals = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<equals].trimmingCharacters(in: .whitespaces)
            guard key.hasSuffix("__"), key.count > 4 else { continue }
            let value = trimmed[trimmed.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            guard let quote = value.first, quote == "\"" || quote == "'", let close = value.dropFirst().firstIndex(of: quote) else { continue }
            fields[String(key.dropFirst(2).dropLast(2))] = String(value[value.index(after: value.startIndex) ..< close])
        }
        guard let name = fields["name"].map({ shown($0) }), !name.isEmpty, let id = fields["id"], !id.isEmpty else { return nil }
        return PluginInfo(id: "py-" + fileName(id), name: name, fields: fields, isPython: true)
    }

    /// Letters and digits, everything else a dash: also the file's name, so no path can come of it.
    static func fileName(_ id: String) -> String {
        String(id.lowercased().prefix(48).map { $0.isLetter || $0.isNumber ? $0 : "-" }.reduce("") { $0 + String($1.unicodeScalars.first!) })
    }

    /// A menu item's title.
    public static func title(_ text: String) -> String { shown(text, limit: 60) }

    /// One line without the characters that turn or hide text: the install window must show what is there.
    public static func shown(_ text: String, limit: Int = 80) -> String {
        let scalars = text.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned: return scalar == "\u{200D}" // joins emoji
            default: return true
            }
        }
        let line = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        return line.count > limit ? line.prefix(limit) + "…" : line
    }
}

/// What a plugin may do beyond its own settings and notices. Read from its code when it is installed, shown to the user, and
/// all it gets: a call that needs another one is refused.
public enum PluginPermission: String, CaseIterable, Codable {
    case outgoing, incoming, menu, send, react, composer, network, notify, clipboard

    private static let javaScript: [PluginPermission: String] = [
        .outgoing: #"\bonOutgoing\b"#, .incoming: #"\bonIncoming\b"#, .menu: #"\baddMessageAction\b"#, .send: #"\bsendMessage\b"#, .react: #"\breact\b"#,
        .composer: #"\b[gs]etInputText\b"#, .network: #"\bfetch\b"#, .notify: #"\bnotify\b"#, .clipboard: #"\bcopy\b"#,
    ]
    private static let python: [PluginPermission: String] = [
        .outgoing: #"\b(add_on_send_message_hook|on_send_message_hook)\b"#, .menu: #"\b(add_menu_item|MenuItemData)\b"#, .send: #"\b(send_text|send_message)\b"#,
        .network: #"\b(requests|urllib)\b"#, .clipboard: #"\bcopy_to_clipboard\b"#,
    ]

    /// Lines that are comments do not count.
    public static func asked(by source: String, isPython: Bool) -> [PluginPermission] {
        let comment = isPython ? "#" : "//"
        let code = source.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix(comment) }.joined(separator: "\n")
        let words = isPython ? python : javaScript
        return allCases.filter { words[$0].map { code.range(of: $0, options: .regularExpression) != nil } ?? false }
    }
}

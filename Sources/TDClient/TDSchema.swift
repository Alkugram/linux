import Foundation

/// TDLib's schema (td_api.tl), to check that a request has only fields and types TDLib knows. TDLib itself ignores an
/// unknown field and then fails, or worse sends something else, so tests and demo mode check with this.
///
///     TDSchema.shared?.problems(request)   // [] when it fits; ["sendMessage.reply: no such field"] …
public final class TDSchema {
    private struct Constructor {
        let fields: [String: String]
        let result: String
    }
    private var constructors: [String: Constructor] = [:]
    /// The types whose names start so.
    public func names(startingWith start: String) -> [String] { constructors.keys.filter { $0.hasPrefix(start) }.sorted() }

    /// The schema of the TDLib this client is built with (scripts/linux/build-tdlib.sh leaves its source in the build
    /// volume), or the file `ALKUGRAM_TD_SCHEMA` names; nil where there is none, as on a user's machine.
    public static let shared: TDSchema? = {
        let path = ProcessInfo.processInfo.environment["ALKUGRAM_TD_SCHEMA"] ?? "/build/td-src/td/generate/scheme/td_api.tl"
        return (try? String(contentsOfFile: path, encoding: .utf8)).map(TDSchema.init)
    }()

    public init(_ text: String) {
        for line in text.split(separator: "\n") where !line.hasPrefix("//") && line.hasSuffix(";") {
            let halves = line.dropLast().components(separatedBy: " = ")
            guard halves.count == 2 else { continue }
            var words = halves[0].split(separator: " ").map(String.init)
            guard !words.isEmpty else { continue }
            let name = words.removeFirst()
            var fields: [String: String] = [:]
            for word in words {
                guard let colon = word.firstIndex(of: ":") else { continue }
                fields[String(word[..<colon])] = String(word[word.index(after: colon)...])
            }
            constructors[name] = Constructor(fields: fields, result: halves[1])
        }
    }

    /// The names of a class's constructors, as "MessageContent"'s.
    public func constructors(of type: String) -> [String] { constructors.filter { $0.value.result == type }.map(\.key).sorted() }

    /// An object with every field filled in (ones, short words, the first constructor of a class), for tests that must
    /// not miss a type. `depth` limits types that hold themselves.
    public func sample(_ name: String, depth: Int = 5) -> [String: Any] {
        var fields: [String: Any] = ["@type": name]
        for (key, type) in constructors[name]?.fields ?? [:] { fields[key] = sample(value: type, depth: depth - 1) }
        return fields
    }

    private func sample(value type: String, depth: Int) -> Any? {
        if type.hasPrefix("vector<") { return sample(value: String(type.dropFirst(7).dropLast()), depth: depth).map { [$0] } ?? [Any]() }
        switch type {
        case "int32", "int53", "int64": return 1
        case "double": return 1.0
        case "Bool": return true
        case "string": return "word"
        case "bytes": return ""
        default:
            guard depth > 0, let name = constructors[type] != nil ? type : constructors(of: type).first else { return nil }
            return sample(name, depth: depth)
        }
    }

    public func problems(_ object: TDObject) -> [String] {
        guard let constructor = constructors[object.type] else { return ["\(object.type): no such type"] }
        return check(object.fields, constructor, object.type)
    }

    private func check(_ fields: [String: Any], _ constructor: Constructor, _ path: String) -> [String] {
        fields.keys.sorted().filter { !$0.hasPrefix("@") }.flatMap { key -> [String] in
            guard let type = constructor.fields[key] else { return ["\(path).\(key): no such field"] }
            return check(fields[key]!, type, "\(path).\(key)", secret: TDObject.isSecret(key, of: fields["@type"] as? String ?? ""))
        }
    }

    private func check(_ value: Any, _ type: String, _ path: String, secret: Bool = false) -> [String] {
        func shown() -> String { secret ? TDObject.hidden : "\(TDObject.redact(value))" }
        func expect(_ ok: Bool) -> [String] { ok ? [] : ["\(path): \(shown()) is not \(type)"] }
        if type.hasPrefix("vector<") {
            guard let list = value as? [Any] else { return expect(false) }
            let item = String(type.dropFirst(7).dropLast())
            return list.enumerated().flatMap { check($0.element, item, "\(path)[\($0.offset)]", secret: secret) }
        }
        switch type {
        case "int32", "int53", "int64": return expect(value is NSNumber || value is Int || value is Int64 || (value as? String).flatMap { Int64($0) } != nil)
        case "double": return expect(value is NSNumber || value is Double || value is Int)
        case "Bool": return expect(value as? Bool != nil)
        case "string", "bytes": return expect(value is String)
        default:
            if value is NSNull { return [] }
            guard let fields = value as? [String: Any] else { return expect(false) }
            // A type in lower case names one constructor; one in upper case is a class, told apart by @type.
            let named = fields["@type"] as? String
            guard let name = named ?? (type.first?.isLowercase == true ? type : nil) else { return ["\(path): no @type for \(type)"] }
            guard let constructor = constructors[name], name == type || constructor.result == type else { return ["\(path): \(name) is not \(type)"] }
            return check(fields, constructor, path)
        }
    }
}

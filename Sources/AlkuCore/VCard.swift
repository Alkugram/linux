import Foundation

/// The parts of a vCard (RFC 2426 / 6350) that a contact card shows.
public struct VCard: Equatable {
    public struct Field: Equatable {
        public var kind: String
        /// The Contacts framework's label ("_$!<Mobile>!$_"), or the service's name for accounts.
        public var label: String?
        public var value: String

        public init(kind: String, label: String?, value: String) {
            self.kind = kind
            self.label = label
            self.value = value
        }
    }

    public var fields: [Field] = []
    public var organization = ""
    public var jobTitle = ""
    public var birthday: DateComponents?
    public var isEmpty: Bool { fields.isEmpty && organization.isEmpty && jobTitle.isEmpty && birthday == nil }

    public init(_ text: String) {
        // A line that starts with a space or a tab goes on the one before it.
        var lines: [String] = []
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if let first = line.first, first == " " || first == "\t", !lines.isEmpty { lines[lines.count - 1] += line.dropFirst() } else { lines.append(line) }
        }
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            var parts = line[..<colon].split(separator: ";").map(String.init)
            guard !parts.isEmpty else { continue }
            // "item1.TEL": the group before the point does not matter.
            let name = (parts.removeFirst().split(separator: ".").last.map(String.init) ?? "").uppercased()
            let types = parts.flatMap { part -> [String] in
                let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
                return (pair.count == 2 ? pair[1] : pair[0]).replacingOccurrences(of: "\"", with: "").uppercased().split(separator: ",").map(String.init)
            }
            var value = String(line[line.index(after: colon)...])
            if types.contains("QUOTED-PRINTABLE") { value = Self.quotedPrintable(value) }
            let plain = Self.unescaped(value).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !plain.isEmpty else { continue }
            switch name {
            case "TEL": fields.append(Field(kind: "phone", label: Self.label(types, phone: true), value: plain.hasPrefix("tel:") ? String(plain.dropFirst(4)) : plain))
            case "EMAIL": fields.append(Field(kind: "email", label: Self.label(types), value: plain))
            case "URL": fields.append(Field(kind: "url", label: Self.label(types) ?? "_$!<HomePage>!$_", value: plain))
            case "ADR":
                let address = Self.components(value).filter { !$0.isEmpty }.joined(separator: "\n")
                if !address.isEmpty { fields.append(Field(kind: "address", label: Self.label(types), value: address)) }
            case "IMPP", "X-SOCIALPROFILE":
                let service = types.first { !["HOME", "WORK", "PREF"].contains($0) }?.capitalized
                fields.append(Field(kind: name == "IMPP" ? "instantMessage" : "social", label: service, value: plain))
            case "ORG": organization = Self.components(value).filter { !$0.isEmpty }.joined(separator: ", ")
            case "TITLE": jobTitle = plain
            case "BDAY":
                let digits = plain.prefix(10).filter { $0.isNumber || $0 == "-" }
                if digits.hasPrefix("--") {
                    let n = digits.filter(\.isNumber)
                    if n.count == 4, let m = Int(n.prefix(2)), let d = Int(n.suffix(2)) { birthday = DateComponents(month: m, day: d) }
                } else {
                    let n = digits.filter(\.isNumber)
                    if n.count == 8, let y = Int(n.prefix(4)), let m = Int(n.dropFirst(4).prefix(2)), let d = Int(n.suffix(2)) { birthday = DateComponents(year: y, month: m, day: d) }
                }
            default: break
            }
        }
    }

    private static func label(_ types: [String], phone: Bool = false) -> String? {
        let work = types.contains("WORK"), home = types.contains("HOME")
        if types.contains("FAX") { return work ? "_$!<WorkFax>!$_" : "_$!<HomeFax>!$_" }
        if types.contains("PAGER") { return "_$!<Pager>!$_" }
        if types.contains("CELL") || types.contains("MOBILE") || types.contains("IPHONE") { return "_$!<Mobile>!$_" }
        if types.contains("MAIN") { return "_$!<Main>!$_" }
        return home ? "_$!<Home>!$_" : work ? "_$!<Work>!$_" : nil
    }

    /// The value's parts between semicolons that are not escaped.
    private static func components(_ value: String) -> [String] {
        var parts = [""], escaped = false
        for c in value {
            if escaped { parts[parts.count - 1] += "\\" + String(c); escaped = false } else if c == "\\" { escaped = true } else if c == ";" { parts.append("") } else { parts[parts.count - 1].append(c) }
        }
        return parts.map { unescaped($0).trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private static func unescaped(_ value: String) -> String {
        var out = "", escaped = false
        for c in value {
            if escaped { out.append(c == "n" || c == "N" ? "\n" : c); escaped = false } else if c == "\\" { escaped = true } else { out.append(c) }
        }
        return out
    }

    private static func quotedPrintable(_ value: String) -> String {
        var bytes: [UInt8] = []
        let input = Array(value.utf8)
        var i = 0
        while i < input.count {
            if input[i] == UInt8(ascii: "="), i + 2 < input.count, let byte = UInt8(String(decoding: input[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) { bytes.append(byte); i += 3 } else { bytes.append(input[i]); i += 1 }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

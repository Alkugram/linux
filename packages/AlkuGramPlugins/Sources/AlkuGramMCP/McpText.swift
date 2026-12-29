public enum McpText {
    static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09, 0x0A, 0x200D: return false
        case 0x00...0x1F, 0x7F...0x9F, 0xAD, 0x034F, 0x061C, 0x115F, 0x1160, 0x17B4, 0x17B5, 0x180B...0x180E, 0x200B...0x200F, 0x2028...0x202E, 0x2060...0x206F, 0x2800, 0x3164, 0xFEFF, 0xFFA0, 0xFFF0...0xFFFB, 0xE0000...0xE0FFF: return true
        default: return false
        }
    }

    public static func shown(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isHidden) else { return text }
        return text.unicodeScalars.reduce(into: "") { $0 += isHidden($1) ? "⟨U+\(String($1.value, radix: 16, uppercase: true))⟩" : String($1) }
    }

    public static func line(_ text: String, limit: Int = 80) -> String {
        let words = text.unicodeScalars.map { isHidden($0) || $0 == "\n" ? " " : String($0) }.joined().split(separator: " ").joined(separator: " ")
        return words.count > limit ? words.prefix(limit) + "…" : words
    }
}

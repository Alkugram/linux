import Foundation

public enum AlkuGramUserId {
    /// The numeric ID that a search is for: 5 to 19 digits and nothing else.
    public static func typed(_ query: String) -> Int64? {
        let text = query.trimmingCharacters(in: .whitespaces)
        return (5 ... 19).contains(text.count) && text.allSatisfy { $0.isASCII && $0.isNumber } ? Int64(text) : nil
    }
}

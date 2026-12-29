/// What a text longer than one message becomes.
public enum AlkuGramLongText: Int {
    case ask, file, split

    public static func parts(length: Int, limit: Int) -> Int { max(1, (length + limit - 1) / limit) }
}

public enum AlkuGramRepeatSend {
    public static let counts = [2, 3, 5, 10, 25, 50, 100]

    /// Seconds before the message number `index` of a repeated sending.
    public static func delay(_ index: Int, intervalMs: Int) -> Double { Double(index) * Double(max(0, intervalMs)) / 1000 }
}

public enum AlkuGramTripleTap {
    public static let presets: [[String]] = [["b:👍", "b:❤", "b:🔥"], ["b:❤"], ["b:👍"], ["b:🔥"], ["b:😁"], ["b:🤡"], ["b:💩"], ["b:🐳"]]

    public enum Reaction: Equatable {
        case builtin(String)
        case custom(Int64)
    }

    /// At most three: a message takes no more from one person.
    public static func reactions(_ stored: [String]) -> [Reaction] {
        Array(stored.compactMap { text -> Reaction? in
            if text.hasPrefix("b:") { return .builtin(String(text.dropFirst(2))) }
            return text.hasPrefix("c:") ? Int64(text.dropFirst(2)).map(Reaction.custom) : nil
        }.prefix(3))
    }
}

public extension AlkuGramSettings {
    /// The reactions of a triple click as an index into `AlkuGramTripleTap.presets`, the first when the stored list is another.
    var tripleTapPreset: Int {
        get { AlkuGramTripleTap.presets.firstIndex(of: tripleTapReactions) ?? 0 }
        set { tripleTapReactions = AlkuGramTripleTap.presets.indices.contains(newValue) ? AlkuGramTripleTap.presets[newValue] : AlkuGramTripleTap.presets[0] }
    }

    /// Whether the "back to unread" button is for this kind of chat.
    func showsUnreadButton(isPrivate: Bool) -> Bool { unreadButtonMode == 0 || unreadButtonMode == (isPrivate ? 1 : 2) }
}

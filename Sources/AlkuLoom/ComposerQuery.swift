import Foundation

/// What the text before the caret asks suggestions for: the Mac's textInputStateContextQueryRangeAndType and
/// inputContextQueryForChatPresentationIntefaceState (ChatInterfaceInputContext.swift). "/command" and "@bot query" are
/// `BotSuggestions`'.
public struct ComposerQuery: Equatable {
    public enum Kind: Equatable {
        /// "@na": members; `atStart`: nothing is before the "@", so inline bots fit too.
        case mention(atStart: Bool)
        case hashtag
        /// ":smi", or (`predicted`) plain letters with nothing else in the field.
        case emoji(predicted: Bool)
        /// One emoji before the caret: other pictures of it. `alone`: it is the text's first character, so stickers fit.
        case swap(alone: Bool)
    }

    public var kind: Kind
    /// Without its "@", "#" or ":".
    public var text: String
    /// The UTF-16 units of `text` in the field.
    public var range: Range<Int>

    /// What choosing a suggestion replaces: with the sign, except letters without one.
    public func replaced(in field: String) -> Range<Int> {
        let units = Array(field.utf16)
        let signs: [UInt16]
        switch kind {
        case .mention: signs = [64]
        case .hashtag: signs = [35]
        case .emoji: signs = [58]
        case .swap: return range
        }
        let sign = range.lowerBound > 0 && range.lowerBound <= units.count && signs.contains(units[range.lowerBound - 1])
        return (sign ? range.lowerBound - 1 : range.lowerBound)..<range.upperBound
    }

    static func isEmoji(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        guard let first = scalars.first else { return false }
        if first.properties.isEmojiPresentation { return true }
        return scalars.count > 1 && first.properties.isEmoji && scalars.contains { $0.value == 0xFE0F || $0.properties.isEmojiModifier }
    }

    private static func isWord(_ character: Character) -> Bool {
        character.unicodeScalars.first.map { CharacterSet.alphanumerics.contains($0) } ?? false
    }

    /// The query at `caret` (UTF-16 units) of `field`; `editing`: only what the Mac offers while a message is edited.
    public static func find(_ field: String, caret: Int, editing: Bool = false) -> ComposerQuery? {
        let utf16 = field.utf16
        guard caret > 0, caret <= utf16.count, let end = utf16.index(utf16.startIndex, offsetBy: caret).samePosition(in: field) else { return nil }
        func query(_ kind: Kind, _ start: String.Index) -> ComposerQuery {
            ComposerQuery(kind: kind, text: String(field[start..<end]), range: start.utf16Offset(in: field)..<caret)
        }
        var index = field.index(before: end)
        if isEmoji(field[index]) { return editing ? nil : query(.swap(alone: index == field.startIndex), index) }
        for _ in 0..<20 {
            let character = field[index]
            if let kind = trigger(character, atStart: index == field.startIndex) {
                let start = field.index(after: index)
                return fits(kind, field, sign: index, start: start, end: end) ? query(kind, start) : nil
            }
            guard isWord(character) || character == "_" else { return nil }
            if index == field.startIndex {
                // Nothing but letters in the whole field: the first word's emoji.
                return !editing && field.allSatisfy(\.isLetter) ? query(.emoji(predicted: true), index) : nil
            }
            index = field.index(before: index)
        }
        return nil
    }

    private static func trigger(_ character: Character, atStart: Bool) -> Kind? {
        switch character {
        case "#": return .hashtag
        case "@": return .mention(atStart: atStart)
        case ":": return .emoji(predicted: false)
        default: return nil
        }
    }

    private static func fits(_ kind: Kind, _ field: String, sign: String.Index, start: String.Index, end: String.Index) -> Bool {
        guard sign != field.startIndex else { return end == field.endIndex || field[end].isWhitespace }
        // "10:30", "mail@host": the sign belongs to the word before it.
        if isWord(field[field.index(before: sign)]) { return false }
        if case .emoji = kind, start != field.endIndex { return isWord(field[start]) }
        return true
    }
}

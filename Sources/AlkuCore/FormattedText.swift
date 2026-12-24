import Foundation
import TDClient

/// A text with TDLib `textEntity` objects (offsets and lengths in UTF-16 units), as the composer and captions hold it.
public struct FormattedText: Equatable {
    public var text: String
    public var entities: [TDObject]

    public init(_ text: String = "", entities: [TDObject] = []) {
        self.text = text
        self.entities = entities
    }

    /// A `formattedText` object.
    public init(_ object: TDObject?) {
        self.init(object?.string("text") ?? "", entities: object?.objects("entities") ?? [])
    }

    public static func == (a: FormattedText, b: FormattedText) -> Bool {
        a.text == b.text && a.entities.map { $0.json() } == b.entities.map { $0.json() }
    }

    public var isEmpty: Bool { text.isEmpty }
    public var length: Int { text.utf16.count }

    /// TDLib's `formattedText`.
    public var td: [String: Any] {
        var fields: [String: Any] = ["@type": "formattedText", "text": text]
        if !entities.isEmpty { fields["entities"] = entities.map(\.fields) }
        return fields
    }

    static func moved(_ entity: TDObject, from start: Int, to end: Int) -> TDObject {
        var entity = entity
        entity["offset"] = start
        entity["length"] = end - start
        return entity
    }

    private static func range(_ entity: TDObject) -> (Int, Int) {
        let start = Int(entity.int("offset") ?? 0)
        return (start, start + Int(entity.int("length") ?? 0))
    }

    /// The UTF-16 units from `start` to `end`, with the entities (or parts of them) that lie there.
    public func slice(_ start: Int, _ end: Int) -> FormattedText {
        let units = Array(text.utf16)
        let start = max(0, min(start, units.count)), end = max(start, min(end, units.count))
        let kept = entities.compactMap { entity -> TDObject? in
            let (a, b) = Self.range(entity)
            let from = max(a, start), to = min(b, end)
            return from < to ? Self.moved(entity, from: from - start, to: to - start) : nil
        }
        return FormattedText(String(decoding: units[start..<end], as: UTF16.self), entities: kept)
    }

    /// Without white space at both ends, as messages are sent.
    public var trimmed: FormattedText {
        let units = Array(text.utf16)
        func blank(_ unit: UInt16) -> Bool { Unicode.Scalar(unit).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false }
        guard let first = units.firstIndex(where: { !blank($0) }), let last = units.lastIndex(where: { !blank($0) }) else { return FormattedText() }
        return first == 0 && last == units.count - 1 ? self : slice(first, last + 1)
    }

    public static func + (a: FormattedText, b: FormattedText) -> FormattedText {
        let shift = a.length
        return FormattedText(a.text + b.text, entities: a.entities + b.entities.map { entity in
            let (start, end) = range(entity)
            return moved(entity, from: start + shift, to: end + shift)
        })
    }

    /// The same entities after the text was edited to `new`: those before the change stay, those after it move, and
    /// one the change lies in grows or shrinks with it. Text typed at an entity's edge stays out of it.
    public func edited(to new: String) -> FormattedText {
        guard !entities.isEmpty, new != text else { return FormattedText(new, entities: new == text ? entities : []) }
        let old = Array(text.utf16), now = Array(new.utf16)
        var start = 0
        while start < old.count, start < now.count, old[start] == now[start] { start += 1 }
        var tail = 0
        while tail < old.count - start, tail < now.count - start, old[old.count - 1 - tail] == now[now.count - 1 - tail] { tail += 1 }
        let end = old.count - tail, delta = now.count - old.count, inserted = now.count - tail
        let kept = entities.compactMap { entity -> TDObject? in
            let (a, b) = Self.range(entity)
            let from = a >= end ? a + delta : a <= start ? a : inserted
            let to = b <= start ? b : b >= end ? b + delta : start
            // A custom emoji stands for the whole of its text: cut into, it is gone.
            if entity.object("type")?.type == "textEntityTypeCustomEmoji", to - from != b - a { return nil }
            return from < to ? Self.moved(entity, from: from, to: to) : nil
        }
        return FormattedText(new, entities: kept)
    }

    /// The parts a long text is sent in, each at most `limit` units: cut after a line break when there is one in the
    /// part's second half, else at a space.
    public func parts(limit: Int) -> [FormattedText] {
        let units = Array(text.utf16)
        guard limit > 1, units.count > limit else { return trimmed.isEmpty ? [] : [trimmed] }
        var parts: [FormattedText] = [], start = 0
        while start < units.count {
            var end = min(units.count, start + limit)
            if end < units.count {
                let half = start + limit / 2
                if let line = units[half..<end].lastIndex(of: 10) { end = line + 1 }
                else if let space = units[half..<end].lastIndex(of: 32) { end = space + 1 }
                else if UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
            }
            let part = slice(start, end).trimmed
            if !part.isEmpty { parts.append(part) }
            start = end
        }
        return parts
    }
}

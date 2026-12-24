import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The Mac documents' rich field entities (`["type": "bold", "offset": …, "length": …]`, LoomInputRichText) and
/// TDLib's, and the text filter of poll and checklist fields (NewPollLoomLibrary.filterText).
///
/// On the Mac a `.rich` field reports its text with its entities; Loom's field on Linux reports the text only, so the
/// documents' patches ask `alkuText.edited` to move the entities they already have.
enum RichFields {
    private static let kinds: [(record: String, td: String)] = [
        ("bold", "Bold"), ("italic", "Italic"), ("underline", "Underline"), ("strikethrough", "Strikethrough"), ("spoiler", "Spoiler"), ("code", "Code"),
        ("pre", "PreCode"), ("url", "TextUrl"), ("customEmoji", "CustomEmoji"), ("mention", "MentionName"), ("date", "DateTime"), ("quote", "BlockQuote"),
    ]

    static func text(_ text: String, _ entities: Value?) -> FormattedText {
        let length = text.utf16.count
        return FormattedText(text, entities: (entities?.asList ?? []).compactMap { value in
            guard case let .record(fields) = value, let name = fields["type"]?.asString, let kind = kinds.first(where: { $0.record == (name == "monospace" ? "code" : name) }),
                  let offset = fields["offset"]?.asInt, let count = fields["length"]?.asInt, offset >= 0, count > 0, offset + count <= length else { return nil }
            var type: [String: Any] = ["@type": "textEntityType" + kind.td]
            switch kind.record {
            case "customEmoji":
                guard let id = fields["fileId"]?.asString else { return nil }
                type["custom_emoji_id"] = id
            case "url":
                guard let url = fields["url"]?.asString else { return nil }
                type["url"] = url
            case "mention":
                guard let id = fields["peer"]?.asString.flatMap(Int64.init) else { return nil }
                type["user_id"] = id
            case "date":
                guard let date = fields["date"]?.asInt else { return nil }
                type["unix_time"] = date
            case "pre":
                if let language = fields["language"]?.asString, !language.isEmpty { type["@type"] = "textEntityTypePreCode"; type["language"] = language }
                else { type["@type"] = "textEntityTypePre" }
            default: break
            }
            return TDObject("textEntity", ["offset": offset, "length": count, "type": type])
        })
    }

    static func records(_ text: FormattedText) -> Value {
        .list(text.entities.compactMap { entity in
            guard let type = entity.object("type"), let offset = entity.int("offset"), let length = entity.int("length") else { return nil }
            let name = type.type == "textEntityTypePre" ? "pre" : kinds.first { "textEntityType" + $0.td == type.type }?.record
            guard let name else { return nil }
            var fields: [String: Value] = ["type": .string(name), "offset": .int(Int(offset)), "length": .int(Int(length))]
            switch name {
            case "customEmoji": fields["fileId"] = .string(type.string("custom_emoji_id") ?? "\(type.int("custom_emoji_id") ?? 0)")
            case "url": fields["url"] = .string(type.string("url") ?? "")
            case "mention": fields["peer"] = .string("\(type.int("user_id") ?? 0)")
            case "date": fields["date"] = .int(Int(type.int("unix_time") ?? 0))
            case "pre": fields["language"] = type.string("language").map(Value.string) ?? .null
            default: break
            }
            return .record(LoomRecord(fields))
        })
    }

    /// "question" keeps at most two line breaks in a row and none in front, "singleLine" none, "task" none at the ends.
    static func filter(_ kind: String, _ content: FormattedText) -> FormattedText {
        let units = Array(content.text.utf16)
        let breaks: Set<UInt16> = [0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029]
        if kind == "task" {
            guard let first = units.firstIndex(where: { !breaks.contains($0) }), let last = units.lastIndex(where: { !breaks.contains($0) }) else { return FormattedText() }
            return first == 0 && last == units.count - 1 ? content : content.slice(first, last + 1)
        }
        var started = false, row = 0
        let keep = units.map { unit -> Bool in
            if kind == "singleLine" { return !breaks.contains(unit) }
            guard unit == 0x0A else { started = true; row = 0; return true }
            row += 1
            return started && row <= 2
        }
        guard keep.contains(false) else { return content }
        // The kept runs, put together again.
        var out = FormattedText(), start = 0
        while start < units.count {
            guard keep[start] else { start += 1; continue }
            var end = start
            while end < units.count, keep[end] { end += 1 }
            out = out + content.slice(start, end)
            start = end
        }
        return FormattedText(out.text, entities: join(out.entities))
    }

    /// Pieces of one entity that touch become one again.
    private static func join(_ entities: [TDObject]) -> [TDObject] {
        entities.reduce(into: []) { out, entity in
            if let at = out.lastIndex(where: { $0.object("type")?.json() == entity.object("type")?.json() }), entity.object("type")?.type != "textEntityTypeCustomEmoji",
               (out[at].int("offset") ?? 0) + (out[at].int("length") ?? 0) == entity.int("offset") {
                out[at]["length"] = (out[at].int("length") ?? 0) + (entity.int("length") ?? 0)
            } else {
                out.append(entity)
            }
        }
    }

    /// `newPoll.filterText` and `alkuText.edited`, for poll and checklist documents.
    static func install(into libraries: LoomLibraries) {
        libraries.implement("newPoll.filterText") { args in
            guard args.count >= 2 else { return .record(["text": .string(""), "entities": .list([])]) }
            let out = filter(args[0].text, text(args[1].text, args.count > 2 ? args[2] : nil))
            return .record(["text": .string(out.text), "entities": records(out)])
        }
        libraries.implement("alkuText.edited") { args in
            guard args.count == 3 else { return .list([]) }
            return records(text(args[0].text, args[2]).edited(to: args[1].text))
        }
    }
}

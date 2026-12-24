import Foundation
import LoomCore
import TDClient

/// A TDLib `formattedText` as the spans of a document's `Text(spans:)` (TranslateLoomLibrary.spans on the Mac).
enum RichSpans {
    static func spans(_ formatted: TDObject?, oneLine: Bool = false, links: Bool = false) -> Value {
        guard let text = formatted?.string("text"), !text.isEmpty else { return .list([]) }
        let source = (oneLine ? text.replacingOccurrences(of: "\n", with: " ") : text) as NSString
        var cuts: Set<Int> = [0, source.length]
        var marks: [(range: Range<Int>, attributes: [String: Value])] = []
        for entity in formatted?.objects("entities") ?? [] {
            let from = min(max(0, Int(entity.int("offset") ?? 0)), source.length)
            let range = from ..< max(from, min(source.length, from + Int(entity.int("length") ?? 0)))
            guard !range.isEmpty, let type = entity.object("type") else { continue }
            var attributes: [String: Value] = [:]
            switch type.type {
            case "textEntityTypeBold": attributes["weight"] = .string("bold")
            case "textEntityTypeItalic": attributes["italic"] = .bool(true)
            case "textEntityTypeStrikethrough": attributes["strike"] = .bool(true)
            case "textEntityTypeUnderline": attributes["underline"] = .bool(true)
            case "textEntityTypeCode": attributes["mono"] = .bool(true); attributes["color"] = .string("link")
            case "textEntityTypePre", "textEntityTypePreCode": attributes["mono"] = .bool(true)
            case "textEntityTypeSpoiler": attributes["spoiler"] = .bool(true)
            case "textEntityTypeCustomEmoji": attributes["emoji"] = .string("\(type.int("custom_emoji_id") ?? 0)")
            case "textEntityTypeTextUrl", "textEntityTypeUrl", "textEntityTypeEmailAddress":
                attributes["color"] = .string("link")
                if links {
                    let part = source.substring(with: NSRange(location: range.lowerBound, length: range.count))
                    attributes["link"] = .string(type.string("url") ?? (type.type == "textEntityTypeEmailAddress" ? "mailto:" + part : part))
                }
            case "textEntityTypeMention", "textEntityTypeMentionName", "textEntityTypeBotCommand", "textEntityTypeHashtag", "textEntityTypeCashtag",
                 "textEntityTypeBankCardNumber", "textEntityTypePhoneNumber": attributes["color"] = .string("link")
            default: continue
            }
            marks.append((range, attributes))
            cuts.formUnion([range.lowerBound, range.upperBound])
        }
        let points = cuts.sorted()
        return .list(zip(points, points.dropFirst()).map { from, to in
            var span: [String: Value] = ["text": .string(source.substring(with: NSRange(location: from, length: to - from)))]
            for mark in marks where mark.range.lowerBound <= from && to <= mark.range.upperBound { span.merge(mark.attributes) { $1 } }
            return .record(LoomRecord(span))
        })
    }
}

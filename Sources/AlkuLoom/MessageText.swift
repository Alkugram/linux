import AlkuCore
import AlkuTheme
import Foundation
import LoomUICore
import TDClient

/// A message's text with its TDLib entities, styled as ChatMessageEntities.applyMessageEntities does on the Mac:
/// links, mentions, hashtags, e-mails, phones and bot commands in the link colour; bold, italic and monospace fonts;
/// code in monospacedCode, pre in a code block (header with its language) in monospacedPre; strike, underline,
/// spoilers; block quotes in a quote block; custom emoji (`CustomEmoji`), for which the view needs its image source.
struct MessageText {
    var font: LoomShapedFont
    var text: RGBA
    var link: RGBA
    var code: RGBA
    var pre: RGBA
    /// The quote and code block colour: TelegramTheme's activityColor (webPreviewActivityBubble_*).
    var block: RGBA
    var codeFill: RGBA
    var copyLabel: String
    /// A quote's bar and box (TelegramChatColors.blockColor); `block` when not set.
    var quote: BarTones?
    /// The long quotes that were clicked open, by their entity's place; nil where quotes do not fold.
    var openQuotes: Set<Int>?
    /// Links to pages and people are underlined (TelegramChatColors.strokeLinks): in bubbles always, in the list view
    /// where they have the text's colour.
    var strokesLinks = false
    /// Every link is underlined, also mentions, hashtags and commands (a caption, or text drawn as ChatCompactRichBody).
    var strokesAllLinks = false
    /// How a date is written (DateEntities.swift); nil, or a nil answer: as the sender wrote it.
    var date: ((TDObject) -> String?)?
    /// The colours of code blocks in a known language (CodeColors.swift); nil: code in one colour.
    var codeTones: CodeTones?

    init(palette: Palette, incoming: Bool, font: LoomShapedFont, copyLabel: String) {
        let side = incoming ? "incoming" : "outgoing"
        self.font = font
        text = palette["textBubble_\(side)"]
        link = palette["linkBubble_\(side)"]
        code = palette["monospacedCodeBubble_\(side)"]
        pre = palette["monospacedPreBubble_\(side)"]
        block = palette["webPreviewActivityBubble_\(side)"]
        codeFill = palette.isDark ? RGBA(0, 0, 0) : block
        self.copyLabel = copyLabel
    }

    /// The formatted text behind `shown`: the content's text or caption when its string is the one shown.
    static func entities(_ message: HistoryMessage, shown: String) -> [TDObject] {
        // Most messages have none: skip parsing their content.
        guard message.contentJSON?.contains("textEntityType") == true else { return [] }
        let content = message.content
        for key in ["text", "caption"] {
            if let formatted = content?.object(key), formatted.string("text") == shown {
                return formatted.objects("entities")
            }
        }
        return []
    }

    /// The custom emoji among a message's entities, for the first `limit` UTF-16 units of its text (a cut line of it).
    static func customEmoji(_ message: HistoryMessage, limit: Int = .max) -> [TDObject] {
        entities(message, shown: message.text).filter {
            $0.object("type")?.type == "textEntityTypeCustomEmoji" && Int(($0.int("offset") ?? 0) + ($0.int("length") ?? 0)) <= limit
        }
    }

    private struct Style {
        var bold = false, italic = false, mono = false, strike = false, underline = false, spoiler = false
        var color: RGBA?
        var block: TextBlock?
        var link: String?
        var emoji: Int64?
    }

    /// `revealed`: the message's spoilers were clicked open (they are shown as plain text then).
    /// Whether the last paragraph is written from right to left: the time then stands under it.
    static func endsRightToLeft(_ text: String) -> Bool {
        for scalar in (text.split(separator: "\n").last ?? "").unicodeScalars where scalar.properties.isAlphabetic {
            return (0x0590...0x08FF).contains(scalar.value) || (0xFB1D...0xFDFF).contains(scalar.value) || (0xFE70...0xFEFC).contains(scalar.value)
        }
        return false
    }

    func pieces(_ string: String, entities: [TDObject], revealed: Bool = false) -> [TextPiece] {
        let units = Array(string.utf16)
        guard !entities.isEmpty, !units.isEmpty else { return [TextPiece(string.isEmpty ? " " : string, font, text)] }
        var cuts: Set<Int> = [0, units.count]
        var spans: [(Int, Int, TDObject, Int)] = []
        for (index, entity) in entities.enumerated() {
            let from = Int(entity.int("offset") ?? 0), length = Int(entity.int("length") ?? 0)
            let a = max(0, min(units.count, from)), b = max(a, min(units.count, from + length))
            guard a < b, let type = entity.object("type") else { continue }
            cuts.insert(a); cuts.insert(b)
            spans.append((a, b, type, index))
        }
        // A date written anew is one piece: nothing inside it has a place of its own.
        var dates: [Int: String] = [:]
        if let date {
            for (a, b, type, _) in spans where type.type == "textEntityTypeDateTime" {
                guard let written = date(type), !written.isEmpty else { continue }
                cuts = cuts.filter { $0 <= a || $0 >= b }
                dates[a] = written
            }
        }
        // So is a formula, when it can be drawn; else it stays code.
        var formulas: [Int: MathFormula] = [:], drawn: Set<Int> = []
        for (a, b, type, index) in spans {
            guard let kind = type.string("formula"), let made = MathFormula.make(String(decoding: units[a..<b], as: UTF16.self), size: font.pointSize, display: kind == "block") else { continue }
            cuts = cuts.filter { $0 <= a || $0 >= b }
            formulas[a] = made
            drawn.insert(index)
        }
        // Code in the colours of its language.
        var colors: [Int: (end: Int, color: RGBA)] = [:]
        if let codeTones {
            for (a, b, type, _) in spans where type.type == "textEntityTypePreCode" {
                for part in CodeColors.shared.spans(String(decoding: units[a..<b], as: UTF16.self), language: type.string("language")) ?? [] {
                    // Never between the halves of one character.
                    func place(_ i: Int) -> Int { a + i < b && UTF16.isTrailSurrogate(units[a + i]) ? a + i + 1 : a + i }
                    let start = place(part.start), end = place(part.end)
                    guard start < end, end <= b else { continue }
                    cuts.insert(start); cuts.insert(end)
                    colors[start] = (end, codeTones.color(part.kind))
                }
            }
        }
        let sorted = cuts.sorted()
        var colored: (end: Int, color: RGBA)?
        var result: [TextPiece] = []
        for i in 0..<(sorted.count - 1) {
            let a = sorted[i], b = sorted[i + 1]
            var style = Style()
            for (from, to, type, index) in spans where from <= a && to >= b && !drawn.contains(index) {
                apply(type, index: index, to: &style)
                if style.link == nil, let target = Self.target(type, String(decoding: units[from..<to], as: UTF16.self)) { style.link = target }
            }
            if revealed { style.spoiler = false }
            if let begins = colors[a] { colored = begins } else if let end = colored?.end, a >= end { colored = nil }
            if let colored, style.block?.code == true { style.color = colored.color }
            if strokesLinks, !style.spoiler, style.block?.code != true,
               spans.contains(where: { $0.0 <= a && $0.1 >= b && (strokesAllLinks ? Self.target($0.2, String(decoding: units[$0.0..<$0.1], as: UTF16.self)) != nil && !["textEntityTypeDateTime", "textEntityTypeCode"].contains($0.2.type)
                   : Self.isStroked($0.2, String(decoding: units[$0.0..<$0.1], as: UTF16.self))) }) {
                style.underline = true
            }
            let piece = String(decoding: units[a..<b], as: UTF16.self)
            var pieceFont: LoomShapedFont
            let weight: LoomShapedFont.Weight = style.bold ? .bold : .regular
            if style.mono {
                pieceFont = .monospacedSystemFont(ofSize: font.pointSize, weight: weight)
            } else {
                pieceFont = .systemFont(ofSize: font.pointSize, weight: weight)
            }
            if style.italic { pieceFont = pieceFont.withItalic() }
            let written = style.link?.hasPrefix("date:") == true ? dates[a] : nil
            result.append(TextPiece(written ?? piece, pieceFont, style.color ?? text, strike: style.strike, underline: style.underline,
                                    spoiler: style.spoiler, block: style.block, link: style.link,
                                    emoji: written == nil ? style.emoji.map { CustomEmoji.name($0, alt: piece) } : nil))
            if written != nil { result[result.count - 1].source = piece }
            if let formula = formulas[a] {
                result[result.count - 1].text = "x"
                result[result.count - 1].source = piece
                result[result.count - 1].formula = formula
            }
        }
        return result
    }

    /// Whether the Mac underlines every link of a message: captions, whose TextViewInteractions have no rule of their own,
    /// and texts with a spoiler or custom emoji but no quote or code (ChatCompactRichBody).
    static func strokesAll(_ message: HistoryMessage) -> Bool {
        guard message.contentType == "messageText" else { return true }
        let types = Set(entities(message, shown: message.text).map(\.type))
        return !types.isDisjoint(with: ["textEntityTypeCustomEmoji", "textEntityTypeSpoiler"])
            && types.isDisjoint(with: ["textEntityTypeCode", "textEntityTypePre", "textEntityTypePreCode", "textEntityTypeBlockQuote", "textEntityTypeExpandableBlockQuote"])
    }

    /// ChatInteraction.isDomainLink: web addresses, links whose words are not their address, people named without a username
    /// and e-mails; not written out Telegram addresses, mentions, hashtags, commands, phones or cards.
    static func isStroked(_ type: TDObject, _ text: String) -> Bool {
        switch type.type {
        case "textEntityTypeEmailAddress", "textEntityTypeMentionName": return true
        case "textEntityTypeUrl": return !LinkAction.isTelegram(text)
        case "textEntityTypeTextUrl": return type.string("url").map { $0 != text || !LinkAction.isTelegram($0) } ?? false
        default: return false
        }
    }

    /// What a click on an entity does, as ChatMessageEntities' link attributes on the Mac: "url:<address>" (links,
    /// text links, e-mails as mailto:), "mention:<username>", "user:<id>", "hashtag:<tag>", "command:<command>",
    /// "phone:<number>", "card:<number>", "code:<text>" (a click copies it).
    static func target(_ type: TDObject, _ text: String) -> String? {
        switch type.type {
        case "textEntityTypeUrl": return "url:" + text
        case "textEntityTypeTextUrl": return type.string("url").map { "url:" + $0 }
        case "textEntityTypeEmailAddress": return "url:mailto:" + text
        case "textEntityTypeMention": return "mention:" + (text.hasPrefix("@") ? String(text.dropFirst()) : text)
        case "textEntityTypeMentionName": return type.int("user_id").map { "user:\($0)" }
        case "textEntityTypeHashtag", "textEntityTypeCashtag": return "hashtag:" + text
        case "textEntityTypeBotCommand": return "command:" + text
        case "textEntityTypePhoneNumber": return "phone:" + text
        case "textEntityTypeBankCardNumber": return "card:" + text
        case "textEntityTypeCode": return "code:" + text.trimmingCharacters(in: .whitespacesAndNewlines)
        case "textEntityTypeDateTime": return "date:\(type.int("unix_time") ?? 0)"
        default: return nil
        }
    }

    private func apply(_ type: TDObject, index: Int, to style: inout Style) {
        switch type.type {
        case "textEntityTypeBold": style.bold = true
        case "textEntityTypeItalic": style.italic = true
        case "textEntityTypeCustomEmoji": style.emoji = type.int("custom_emoji_id")
        case "textEntityTypeUnderline": style.underline = true
        case "textEntityTypeStrikethrough": style.strike = true
        case "textEntityTypeSpoiler": style.spoiler = true
        case "textEntityTypeCode":
            style.mono = true
            style.color = code
        case "textEntityTypePre", "textEntityTypePreCode":
            style.mono = true
            style.color = pre
            var language = type.string("language") ?? ""
            if language.isEmpty { language = copyLabel.lowercased() }
            if language.count > 15 { language = String(language.prefix(15)) + "..." }
            style.block = TextBlock(id: index, color: block, fill: codeFill, code: true, header: language,
                                    headerFont: .systemFont(ofSize: font.pointSize, weight: .medium))
        case "textEntityTypeBlockQuote", "textEntityTypeExpandableBlockQuote":
            if style.block == nil {
                var box = TextBlock(id: index, color: quote?.main ?? block)
                box.tones = quote
                if type.type == "textEntityTypeExpandableBlockQuote", let openQuotes {
                    box.folds = true
                    box.open = openQuotes.contains(index)
                }
                style.block = box
            }
        case "textEntityTypeUrl", "textEntityTypeTextUrl", "textEntityTypeMention", "textEntityTypeMentionName",
             "textEntityTypeHashtag", "textEntityTypeCashtag", "textEntityTypeBotCommand", "textEntityTypeEmailAddress",
             "textEntityTypePhoneNumber", "textEntityTypeBankCardNumber", "textEntityTypeDateTime":
            if style.color == nil || style.color == text { style.color = link }
        default: break
        }
    }
}

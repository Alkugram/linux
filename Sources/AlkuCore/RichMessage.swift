import Foundation
import TDClient

/// A rich message (`messageRichMessage`: the page blocks of Instant View) as text with entities, which the bubbles
/// draw with their own bold, links, quotes and code. A formula is code with a field of ours, `formula`: "inline" or "block"
/// (MessageText draws it). Pictures and files inside it are named, not shown.
public enum RichMessage {
    /// The `formattedText` of a `richMessage`.
    public static func formatted(_ message: TDObject) -> TDObject {
        var writer = Writer()
        writer.blocks(message.objects("blocks"))
        if message.bool("is_full") == false { writer.line(); writer.text("…") }
        // Entities do not reach over the spaces cut at the end.
        while let last = writer.out.last, last.isWhitespace { writer.out.removeLast() }
        let length = writer.out.utf16.count
        let entities = writer.entities.filter { $0.start < length }.sorted { ($0.start, -$0.end) < ($1.start, -$1.end) }.map { entity -> [String: Any] in
            ["@type": "textEntity", "offset": entity.start, "length": min(entity.end, length) - entity.start, "type": entity.type]
        }
        return TDObject("formattedText", ["text": writer.out, "entities": entities])
    }

    private struct Writer {
        var out = ""
        var entities: [(start: Int, end: Int, type: [String: Any])] = []
        /// What a new line begins with (a list inside a list).
        var indent = ""

        mutating func text(_ words: String) { out += words }
        /// Begins a new line, unless one was just begun.
        mutating func line() { if !out.isEmpty, !out.hasSuffix("\n") { out += "\n" }; if !indent.isEmpty, !out.hasSuffix(indent) { out += indent } }

        mutating func entity(_ type: [String: Any], _ body: (inout Writer) -> Void) {
            let start = out.utf16.count
            body(&self)
            let end = out.utf16.count
            if end > start { entities.append((start, end, type)) }
        }
        mutating func entity(_ name: String, _ body: (inout Writer) -> Void) { entity(["@type": "textEntityType" + name], body) }

        mutating func rich(_ value: TDObject?) {
            guard let value else { return }
            func inner(_ writer: inout Writer) { writer.rich(value.object("text")) }
            switch value.type {
            case "richTextPlain": text(value.string("text") ?? "")
            case "richTexts": for part in value.objects("texts") { rich(part) }
            case "richTextBold": entity("Bold", inner)
            case "richTextItalic", "richTextMarked": entity("Italic", inner)
            case "richTextUnderline": entity("Underline", inner)
            case "richTextStrikethrough": entity("Strikethrough", inner)
            case "richTextSpoiler": entity("Spoiler", inner)
            case "richTextFixed": entity("Code", inner)
            case "richTextMention": entity("Mention", inner)
            case "richTextHashtag": entity("Hashtag", inner)
            case "richTextCashtag": entity("Cashtag", inner)
            case "richTextBankCardNumber": entity("BankCardNumber", inner)
            case "richTextBotCommand": entity("BotCommand", inner)
            case "richTextEmailAddress": entity("EmailAddress", inner)
            case "richTextPhoneNumber": entity("PhoneNumber", inner)
            case "richTextMentionName": entity(["@type": "textEntityTypeMentionName", "user_id": value.int("user_id") ?? 0], inner)
            case "richTextUrl", "richTextReferenceLink", "richTextAnchorLink":
                if let url = value.string("url"), !url.isEmpty { entity(["@type": "textEntityTypeTextUrl", "url": url], inner) } else { inner(&self) }
            case "richTextCustomEmoji":
                let id = value.string("custom_emoji_id") ?? value.int("custom_emoji_id").map(String.init) ?? "0", shown = value.string("alternative_text") ?? ""
                entity(["@type": "textEntityTypeCustomEmoji", "custom_emoji_id": id]) { $0.text(shown.isEmpty ? "🙂" : shown) }
            case "richTextMathematicalExpression": entity(["@type": "textEntityTypeCode", "formula": "inline"]) { $0.text(value.string("expression") ?? "") }
            case "richTextButton": button(value.object("button"))
            case "richTextDiff": entity("Strikethrough") { $0.rich(value.object("old_text")) }; text(" "); inner(&self)
            case "richTextAnchor", "richTextIcon": break
            default: inner(&self)
            }
        }

        mutating func button(_ value: TDObject?) {
            guard let value else { return }
            if let url = value.object("type")?.string("url"), !url.isEmpty { entity(["@type": "textEntityTypeTextUrl", "url": url]) { $0.rich(value.object("text")) } }
            else { rich(value.object("text")) }
        }

        mutating func caption(_ value: TDObject?) {
            rich(value?.object("text"))
            if let credit = value?.object("credit") { line(); entity("Italic") { $0.rich(credit) } }
        }

        /// A picture or a file: what it is, then its caption.
        mutating func media(_ sign: String, _ block: TDObject) { media(sign, "", block) }
        mutating func media(_ sign: String, _ name: String, _ block: TDObject) {
            line()
            text(sign + (name.isEmpty ? "" : " " + name))
            let before = out
            text(" ")
            let mark = out
            caption(block.object("caption"))
            if out == mark { out = before }
        }

        mutating func blocks(_ list: [TDObject]) {
            for (index, block) in list.enumerated() {
                if index > 0, block.type != "pageBlockAnchor" {
                    line()
                    // An empty line between paragraphs, none inside a list.
                    if indent.isEmpty, block.type.hasPrefix("pageBlock"), !out.hasSuffix("\n\n"), !out.isEmpty { out += "\n" }
                }
                self.block(block)
            }
        }

        mutating func block(_ block: TDObject) {
            func field(_ name: String) -> TDObject? { block.object(name) }
            switch block.type {
            case "pageBlockTitle": line(); entity("Bold") { $0.rich(field("title")) }
            case "pageBlockSubtitle": line(); entity("Bold") { $0.rich(field("subtitle")) }
            case "pageBlockHeader", "pageBlockRelatedArticles":
                line(); entity("Bold") { $0.rich(field("header")) }
                for article in block.objects("articles") {
                    line()
                    entity(["@type": "textEntityTypeTextUrl", "url": article.string("url") ?? ""]) { $0.text(article.string("title").flatMap { $0.isEmpty ? nil : $0 } ?? article.string("url") ?? "") }
                }
            case "pageBlockSubheader": line(); entity("Bold") { $0.rich(field("subheader")) }
            case "pageBlockKicker": line(); entity("Bold") { $0.rich(field("kicker")) }
            case "pageBlockSectionHeading": line(); entity("Bold") { $0.rich(field("text")) }
            case "pageBlockAuthorDate": line(); entity("Italic") { $0.rich(field("author")) }
            case "pageBlockFooter": line(); entity("Italic") { $0.rich(field("footer")) }
            case "pageBlockThinking": line(); entity("Italic") { $0.rich(field("text")) }
            case "pageBlockPreformatted":
                line()
                let language = block.string("language") ?? ""
                entity(language.isEmpty ? ["@type": "textEntityTypePre"] : ["@type": "textEntityTypePreCode", "language": language]) { $0.rich(field("text")) }
            case "pageBlockMathematicalExpression": line(); entity(["@type": "textEntityTypePre", "formula": "block"]) { $0.text(block.string("expression") ?? "") }
            case "pageBlockDivider": line(); text("———")
            case "pageBlockList":
                let outer = indent
                for item in block.objects("items") {
                    line()
                    let label = item.string("label") ?? ""
                    text(item.bool("has_checkbox") ? (item.bool("is_checked") ? "☑ " : "☐ ") : label.isEmpty ? "• " : label + " ")
                    indent = outer + "   "
                    for (index, inner) in item.objects("blocks").enumerated() {
                        // The first paragraph stands beside the label.
                        if index == 0, inner.type == "pageBlockParagraph" { rich(inner.object("text")) } else { self.block(inner) }
                    }
                    indent = outer
                }
            case "pageBlockBlockQuote", "pageBlockExpandableBlockQuote":
                line()
                entity(block.type == "pageBlockBlockQuote" ? "BlockQuote" : "ExpandableBlockQuote") {
                    $0.blocks(block.objects("blocks"))
                    if let credit = field("credit") { $0.line(); $0.entity("Italic") { $0.rich(credit) } }
                }
            case "pageBlockPullQuote":
                line()
                entity("BlockQuote") { $0.rich(field("text")); if let credit = field("credit") { $0.line(); $0.entity("Italic") { $0.rich(credit) } } }
            case "pageBlockPhoto": media("🖼", block)
            case "pageBlockVideo": media("📹", block)
            case "pageBlockAnimation": media("GIF", block)
            case "pageBlockAudio": media("🎵", field("audio")?.string("title") ?? "", block)
            case "pageBlockVoiceNote": media("🎤", block)
            case "pageBlockDocument": media("📎", field("document")?.string("file_name") ?? "", block)
            case "pageBlockMap": media("📍", block)
            case "pageBlockEmbedded", "pageBlockEmbeddedPost": media("🔗", block.string("url") ?? "", block)
            case "pageBlockCollage", "pageBlockSlideshow": blocks(block.objects("blocks")); line(); caption(field("caption"))
            case "pageBlockCover": if let cover = field("cover") { self.block(cover) }
            case "pageBlockChatLink":
                line()
                entity(["@type": "textEntityTypeTextUrl", "url": "https://t.me/" + (block.string("username") ?? "")]) { $0.text(block.string("title") ?? "") }
            case "pageBlockTable":
                line(); entity("Bold") { $0.rich(field("caption")) }
                for row in block.fields["cells"] as? [[Any]] ?? [] {
                    line()
                    for (index, cell) in row.compactMap({ ($0 as? [String: Any]).map(TDObject.init) }).enumerated() {
                        if index > 0 { text("  |  ") }
                        if cell.bool("is_header") { entity("Bold") { $0.rich(cell.object("text")) } } else { rich(cell.object("text")) }
                    }
                }
            case "pageBlockDetails": line(); entity("Bold") { $0.rich(field("header")) }; line(); blocks(block.objects("blocks"))
            case "pageBlockButtonRow":
                line()
                for (index, item) in block.objects("buttons").enumerated() { if index > 0 { text("   ") }; button(item) }
            case "pageBlockAnchor", "pageBlockUnsupported": break
            default: line(); rich(field("text"))
            }
        }
    }
}

public extension HistoryMessage {
    /// Puts the whole of a rich message, of which the message had only the beginning (`is_full`), into its content.
    mutating func complete(_ rich: TDObject) {
        guard contentType == "messageRichMessage" else { return }
        let content = TDObject("messageRichMessage", ["message": rich.fields])
        setRich(content)
    }

    internal mutating func setRich(_ content: TDObject) {
        guard let rich = content.object("message") else { return }
        var fields = content.fields
        let formatted = RichMessage.formatted(rich)
        // Where MessageText looks for entities.
        fields["text"] = formatted.fields
        contentJSON = TDObject(fields).json()
        text = formatted.string("text") ?? ""
        self.formatted = formatted.objects("entities").isEmpty ? nil : true
    }

    /// Only the beginning of the rich message came.
    var isCutRich: Bool { contentType == "messageRichMessage" && content?.object("message")?.bool("is_full") == false }
}

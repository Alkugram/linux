import Foundation
import TDClient

/// A piece of a text with a look or a link: TDLib's textEntity under the names ChatExportHtmlWriter knows.
public struct ExportTextEntity {
    enum Kind {
        case Bold, Italic, Underline, Strikethrough, Spoiler, BlockQuote, Code, Url, Email, PhoneNumber, Mention, Hashtag, BotCommand, BankCard
        case Pre(language: String?)
        case TextUrl(url: String)
        case TextMention(peerId: Int64)
        case CustomEmoji(stickerPack: String?, fileId: Int64)
    }
    let range: Range<Int>
    let type: Kind

    init?(_ entity: TDObject) {
        guard let type = entity.object("type"), let offset = entity.int("offset"), let length = entity.int("length"), offset >= 0, length > 0 else { return nil }
        switch type.type {
        case "textEntityTypeBold": self.type = .Bold
        case "textEntityTypeItalic": self.type = .Italic
        case "textEntityTypeUnderline": self.type = .Underline
        case "textEntityTypeStrikethrough": self.type = .Strikethrough
        case "textEntityTypeSpoiler": self.type = .Spoiler
        case "textEntityTypeBlockQuote", "textEntityTypeExpandableBlockQuote": self.type = .BlockQuote
        case "textEntityTypeCode": self.type = .Code
        case "textEntityTypePre": self.type = .Pre(language: nil)
        case "textEntityTypePreCode": self.type = .Pre(language: type.string("language"))
        case "textEntityTypeUrl": self.type = .Url
        case "textEntityTypeEmailAddress": self.type = .Email
        case "textEntityTypePhoneNumber": self.type = .PhoneNumber
        case "textEntityTypeMention": self.type = .Mention
        case "textEntityTypeHashtag": self.type = .Hashtag
        case "textEntityTypeBotCommand": self.type = .BotCommand
        case "textEntityTypeBankCardNumber": self.type = .BankCard
        case "textEntityTypeTextUrl": self.type = .TextUrl(url: type.string("url") ?? "")
        case "textEntityTypeMentionName": self.type = .TextMention(peerId: type.int("user_id") ?? 0)
        case "textEntityTypeCustomEmoji": self.type = .CustomEmoji(stickerPack: nil, fileId: type.int("custom_emoji_id") ?? 0)
        default: return nil
        }
        range = Int(offset)..<Int(offset + length)
    }
}

/// Rich messages: TDLib's page blocks as the Mac's writer puts its own (`renderInstantPage`).
extension ChatExportHtmlWriter {
    static func render(_ blocks: [TDObject]) -> String { blocks.map(render).joined() }

    static func plainText(_ blocks: [TDObject]) -> String {
        blocks.map { block in
            var parts: [String] = []
            for key in ["title", "subtitle", "author", "header", "text", "footer", "kicker", "expression", "credit"] {
                if let text = block.object(key), !text.type.hasPrefix("pageBlock") { parts.append(InstantPageBuilder.plainText(text.object("text") ?? text)) }
                else if let text = block.string(key) { parts.append(text) }
            }
            for item in block.objects("items") { parts.append([item.string("label"), plainText(item.objects("blocks"))].compactMap { $0 }.joined(separator: " ")) }
            for row in block.fields["cells"] as? [[[String: Any]]] ?? [] {
                parts.append(row.map { InstantPageBuilder.plainText(TDObject($0).object("text")) }.joined(separator: "\t"))
            }
            parts.append(plainText(block.objects("blocks")))
            return parts.filter { !$0.isEmpty }.joined(separator: "\n")
        }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static func render(_ block: TDObject) -> String {
        func text(_ key: String) -> String { html(block.object(key)) }
        func paragraph(_ html: String, _ attributes: String = "") -> String { html.isEmpty ? "" : "<p\(attributes)>\(html)</p>\n" }
        let small = " class=\"details\""
        switch block.type {
        case "pageBlockTitle": return "<h1>\(text("title"))</h1>\n"
        case "pageBlockSubtitle": return "<h3>\(text("subtitle"))</h3>\n"
        case "pageBlockHeader": return "<h2>\(text("header"))</h2>\n"
        case "pageBlockSubheader": return "<h3>\(text("subheader"))</h3>\n"
        case "pageBlockKicker": return "<h4>\(text("kicker"))</h4>\n"
        case "pageBlockSectionHeading":
            let level = max(1, min(6, block.int("size") ?? 2))
            return "<h\(level)>\(text("text"))</h\(level)>\n"
        case "pageBlockParagraph": return paragraph(text("text"))
        case "pageBlockThinking": return paragraph(text("text"), small)
        case "pageBlockFooter": return paragraph(text("footer"), small)
        case "pageBlockAuthorDate": return paragraph(text("author"), small)
        case "pageBlockPreformatted": return "<pre>\(escapePlain(InstantPageBuilder.plainText(block.object("text")), convertNewlines: false))</pre>\n"
        case "pageBlockMathematicalExpression": return "<pre>\(escapePlain(block.string("expression") ?? "", convertNewlines: false))</pre>\n"
        case "pageBlockDivider": return "<hr>\n"
        case "pageBlockList":
            let items = block.objects("items")
            let ordered = items.contains { item in item.string("label")?.contains { $0.isNumber || $0.isLetter } == true }
            let inner = items.map { item -> String in
                let box = item.bool("has_checkbox") ? (item.bool("is_checked") ? "&#9745; " : "&#9744; ") : ""
                return "<li>\(box)\(render(item.objects("blocks")))</li>\n"
            }.joined()
            return ordered ? "<ol>\n\(inner)</ol>\n" : "<ul>\n\(inner)</ul>\n"
        case "pageBlockBlockQuote", "pageBlockExpandableBlockQuote": return "<blockquote>\n\(render(block.objects("blocks")))\(paragraph(text("credit"), small))</blockquote>\n"
        case "pageBlockPullQuote": return "<blockquote>\n<p>\(text("text"))</p>\n\(paragraph(text("credit"), small))</blockquote>\n"
        case "pageBlockTable":
            var result = text("caption").isEmpty ? "" : "<h4>\(text("caption"))</h4>\n"
            result += "<table>\n"
            for row in block.fields["cells"] as? [[[String: Any]]] ?? [] {
                result += "<tr>\n"
                for cell in row.map(TDObject.init) {
                    let tag = cell.bool("is_header") ? "th" : "td", columns = cell.int("colspan") ?? 1, rows = cell.int("rowspan") ?? 1
                    result += "<\(tag)\(columns > 1 ? " colspan=\"\(columns)\"" : "")\(rows > 1 ? " rowspan=\"\(rows)\"" : "")>\(html(cell.object("text")))</\(tag)>\n"
                }
                result += "</tr>\n"
            }
            return result + "</table>\n"
        case "pageBlockDetails": return "<details\(block.bool("is_open") ? " open" : "")>\n<summary>\(text("header"))</summary>\n\(render(block.objects("blocks")))</details>\n"
        case "pageBlockCover": return block.object("cover").map(render) ?? ""
        default: return ""
        }
    }

    static func html(_ text: TDObject?) -> String {
        guard let text else { return "" }
        let inner = { html(text.object("text")) }
        func link(_ href: String?) -> String { href.flatMap { $0.isEmpty ? nil : safeHref($0) }.map { "<a href=\"\(escapeAttribute($0))\">\(inner())</a>" } ?? inner() }
        switch text.type {
        case "richTextPlain": return escapePlain(text.string("text") ?? "", convertNewlines: true)
        case "richTexts": return text.objects("texts").map(html).joined()
        case "richTextBold": return "<strong>\(inner())</strong>"
        case "richTextItalic": return "<em>\(inner())</em>"
        case "richTextUnderline": return "<u>\(inner())</u>"
        case "richTextStrikethrough": return "<s>\(inner())</s>"
        case "richTextFixed": return "<code>\(inner())</code>"
        case "richTextSubscript": return "<sub>\(inner())</sub>"
        case "richTextSuperscript": return "<sup>\(inner())</sup>"
        case "richTextMarked": return "<mark>\(inner())</mark>"
        case "richTextSpoiler": return "<span class=\"spoiler hidden\" onclick=\"ShowSpoiler(this)\"><span>\(inner())</span></span>"
        case "richTextUrl": return link(text.string("url"))
        case "richTextEmailAddress": return link("mailto:" + (text.string("email_address") ?? ""))
        case "richTextPhoneNumber": return link("tel:" + (text.string("phone_number") ?? ""))
        case "richTextMathematicalExpression": return "<code>\(escapePlain(text.string("expression") ?? "", convertNewlines: false))</code>"
        case "richTextCustomEmoji": return escapePlain(text.string("alternative_text") ?? "", convertNewlines: false)
        default: return text.object("text") != nil ? inner() : escapePlain(text.string("text") ?? "", convertNewlines: true)
        }
    }
}

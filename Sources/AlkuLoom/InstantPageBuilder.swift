import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The colours and sizes of an Instant View page (the Mac's InstantPageTheme: light and dark, standard size).
public struct InstantPageStyle: Equatable {
    public var dark: Bool
    public var serif: Bool
    /// The app theme's own colours the page borrows: grayBackground, grayText, text, border.
    public var grayBackground = "#f3f4f5", grayText = "#999999", appText = "#000000", border = "#e6e6e6"

    public init(dark: Bool, serif: Bool) { self.dark = dark; self.serif = serif }

    /// The colours of code in a known language.
    var codeTones: CodeTones?

    public init(palette: Palette, serif: Bool) {
        self.init(dark: palette.isDark, serif: serif)
        codeTones = CodeTones(palette: palette.withoutBubbles, incoming: true)
        grayBackground = palette["grayBackground"].hex
        grayText = palette["grayText"].hex
        appText = palette["text"].hex
        border = palette["border"].hex
    }

    struct Attributes { var size: CGFloat, lineHeight: Double, color: String, medium = false }

    var background: String { dark ? "#000000" : "#ffffff" }
    var text: String { dark ? "#b0b0b0" : "#000000" }
    var secondary: String { dark ? "#6a6a6a" : "#79828b" }
    var link: String { dark ? "#5ac8fa" : "#007ee5" }
    var linkHighlight: String { dark ? "#5ac8fa33" : "#007ee512" }
    var marker: String { dark ? "#313131" : "#fef3bc" }
    var code: String { dark ? "#131313" : "#f5f8fc" }
    var tableBorder: String { dark ? "#303030" : "#e2e2e2" }
    var tableHeader: String { dark ? "#131313" : "#f4f4f4" }
    var control: String { dark ? "#303030" : "#c7c7cd" }

    var kicker: Attributes { Attributes(size: 15, lineHeight: 1.2, color: text) }
    var header: Attributes { Attributes(size: 24, lineHeight: 1.2, color: text) }
    var subheader: Attributes { Attributes(size: 19, lineHeight: 1.2, color: text) }
    var paragraph: Attributes { Attributes(size: 17, lineHeight: 1.35, color: text) }
    var caption: Attributes { Attributes(size: 15, lineHeight: 1.35, color: secondary) }
    var credit: Attributes { Attributes(size: 13, lineHeight: 1.35, color: secondary) }
    var table: Attributes { Attributes(size: 15, lineHeight: 1.35, color: text) }
    var article: Attributes { Attributes(size: 18, lineHeight: 1.35, color: text) }

    /// headingTextAttributes(level:): 1 and 2 are the header and the subheader; the rest step down from 20.
    func heading(_ level: Int) -> Attributes {
        switch level {
        case ...1: return header
        case 2: return subheader
        default: return Attributes(size: floor([20, 19, 18, 17][min(level, 6) - 3] * 19 / 22), lineHeight: 1.2, color: text, medium: true)
        }
    }
}

/// A picture, video or sound of an article.
public struct InstantPageMedia {
    public var kind: String
    /// The message content the viewer or the player shows it with.
    public var content: TDObject
}

/// What the article's document (instantPage.article.loom) draws, and the media its tiles name.
public struct InstantPageDocument {
    public var record: Value = .null
    /// In reading order: `openMedia`'s index.
    public var media: [InstantPageMedia] = []
    /// The audio blocks by their audioId (the file's id).
    public var audio: [String: TDObject] = [:]
    /// The picture files by id, with TDLib's small preview.
    public var pictures: [Int64: (file: TDObject, mini: String?)] = [:]
}

/// Turns TDLib's `webPageInstantView` into the record of the Mac's article document (InstantPageDocumentBuilder).
/// Left out, as on the Mac: the "join this channel" banner. Drawn more simply: formulas as their source, a document
/// as its name, an embedded page without a poster as its link.
public final class InstantPageBuilder {
    private let style: InstantPageStyle
    private let strings: Strings
    private let width: CGFloat
    private let texts: HostTexts
    /// Whether a picture's file is here already: its image name changes when it comes, so the page draws it again.
    private let isLoaded: (TDObject) -> Bool

    private var out = InstantPageDocument()
    private var blocks: [Value] = []
    private var links: [String: Value] = [:]
    private var anchors: [String: Value] = [:]
    private var slideshows: [Value] = []
    private var counters: [String: Int] = [:]
    private var rtl = false, lastTextRTL = false
    private var pageUrl = ""

    /// Where a block stands: its insets, the collapsible sections and embedded posts around it.
    private struct Place {
        var top: CGFloat = 0, bottom: CGFloat = 0
        var leading: CGFloat = 17, trailing: CGFloat = 17
        var cover = false
        var details: [(index: Int, initial: Bool)] = []
        var depth = 0
        var barX: CGFloat = 0
    }

    public init(style: InstantPageStyle, strings: Strings, width: CGFloat, texts: HostTexts, isLoaded: @escaping (TDObject) -> Bool) {
        self.style = style
        self.strings = strings
        self.width = max(200, width)
        self.texts = texts
        self.isLoaded = isLoaded
    }

    public func build(_ page: TDObject?, url: String, title: String, site: String, anchor: String = "") -> InstantPageDocument {
        pageUrl = Self.split(url).base
        rtl = page?.bool("is_rtl") ?? false
        append(page?.objects("blocks") ?? [], Place())
        out.record = .record([
            "ready": .bool(page != nil), "pageUrl": .string(pageUrl), "title": .string(title), "websiteName": .string(site),
            "isComplete": .bool(page?.bool("is_full") ?? false), "rtl": .bool(rtl), "serif": .bool(style.serif),
            "backgroundColor": .string(style.background), "textColor": .string(style.text), "secondaryColor": .string(style.secondary),
            "linkColor": .string(style.link), "codeBg": .string(style.code), "codeHeaderBg": .string(style.link + "33"),
            "separatorColor": .string(style.secondary), "controlColor": .string(style.control), "grayBg": .string(style.grayBackground),
            "ringBackground": .string("#00000099"), "detailsArrowColor": .string(style.grayText),
            "blocks": .list(blocks), "links": .record(LoomRecord(links)), "anchors": .record(LoomRecord(anchors)), "storedDetails": .record([:]),
            "initialAnchor": .string(anchor), "savedScrollBlockId": .string(""), "savedScrollOffset": .double(0),
            "highlightVersion": .int(0), "slideshows": .list(slideshows),
        ])
        return out
    }

    /// "https://site/page#part" as its two halves, the anchor decoded.
    public static func split(_ url: String) -> (base: String, anchor: String) {
        guard let mark = url.firstIndex(of: "#") else { return (url, "") }
        let anchor = String(url[url.index(after: mark)...])
        return (String(url[..<mark]), anchor.removingPercentEncoding ?? anchor)
    }

    public static func containsRTL(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x590...0x8FF).contains($0.value) || (0xFB1D...0xFDFF).contains($0.value) || (0xFE70...0xFEFF).contains($0.value) }
    }

    // MARK: - Spacing

    /// spacingBetweenBlocks (InstantPageLayoutSpacings.swift) for a page of its own (fitToWidth off).
    static func spacing(_ upper: String?, _ lower: String?) -> CGFloat {
        func name(_ type: String?) -> String? { type.map { String($0.dropFirst("pageBlock".count)) } }
        let up = name(upper), low = name(lower)
        let quotes: Set<String> = ["BlockQuote", "ExpandableBlockQuote"], headers: Set<String> = ["Header", "Subheader", "SectionHeading"]
        guard let up else {
            guard let low else { return 0 }
            return ["Cover", "ChatLink", "Details", "Anchor"].contains(low) ? 0 : 25
        }
        guard let low else { return up == "RelatedArticles" ? 0 : up == "Thinking" ? 2 : 25 }
        let formula = "MathematicalExpression"
        if low == "Cover" || low == "ChatLink" || (up == "Details" && low == "Details") || up == "RelatedArticles" || low == "Anchor" { return 0 }
        if up == "Divider" || low == "Divider" { return 25 }
        if quotes.contains(up) || quotes.contains(low) { return 27 }
        if up == "Unsupported" || low == "Unsupported" { return 10 }
        if up == "PullQuote" || low == "PullQuote" { return 27 }
        if low == "Title" { return up == "Kicker" || up == "Cover" ? 16 : 20 }
        if low == "AuthorDate" { return up == "Title" || up == "Subtitle" ? 18 : 20 }
        let opening = up == "Title" || up == "AuthorDate"
        switch low {
        case "Paragraph":
            if opening { return 34 }
            if headers.contains(up) || up == "Paragraph" { return 25 }
            if up == "List" { return 31 }
            if up == formula { return 19 }
        case "SectionHeading" where up == "SectionHeading" || up == "Paragraph": return 32
        case "List":
            if up == "Paragraph" || headers.contains(up) { return 31 }
            return opening ? 34 : up == "Preformatted" ? 19 : 25
        case formula: return opening ? 34 : headers.contains(up) ? 25 : up == "List" ? 31 : up == "Paragraph" ? 19 : 20
        default: break
        }
        if up == "Preformatted" || low == "Preformatted" { return 19 }
        if headers.contains(low) { return 32 }
        return up == "ButtonRow" && low == "ButtonRow" ? 6 : 20
    }

    // MARK: - Blocks

    private func next(_ counter: String) -> Int {
        defer { counters[counter, default: 0] += 1 }
        return counters[counter, default: 0]
    }

    private func add(_ kind: String, _ id: String, _ place: Place, _ fields: [String: Value]) {
        var record: [String: Value] = [
            "id": .string(id), "kind": .string(kind), "topSpacing": .num(place.top), "bottomSpacing": .num(place.bottom),
            "leadingInset": .num(place.leading), "trailingInset": .num(place.trailing),
            "detailsPath": .list(place.details.map { .record(["index": .int($0.index), "initial": .bool($0.initial)]) }),
            "embedDepth": .int(place.depth), "embedBarX": .num(place.barX),
        ]
        record.merge(fields) { $1 }
        blocks.append(.record(LoomRecord(record)))
    }

    /// `first` and `last` replace the spacing before the first block and after the last one (inside a list or a post).
    private func append(_ list: [TDObject], _ place: Place, first: CGFloat? = nil, last: CGFloat? = nil) {
        var previous: String?
        for (index, block) in list.enumerated() {
            var here = place
            here.top = index == 0 ? first ?? Self.spacing(nil, block.type) : Self.spacing(previous, block.type)
            here.bottom = index == list.count - 1 ? last ?? Self.spacing(block.type, nil) : 0
            if append(block, here) { previous = block.type }
        }
    }

    /// Whether the block drew something the next one keeps its distance from.
    @discardableResult
    private func append(_ block: TDObject, _ place: Place) -> Bool {
        switch block.type {
        case "pageBlockCover":
            guard let inner = block.object("cover") else { return false }
            var place = place
            place.cover = true
            return append(inner, place)
        case "pageBlockTitle": return text(block.object("title"), style.header, place)
        case "pageBlockSubtitle": return text(block.object("subtitle"), style.subheader, place)
        case "pageBlockKicker": return text(block.object("kicker"), style.kicker, place)
        case "pageBlockHeader": return text(block.object("header"), style.header, place)
        case "pageBlockSubheader": return text(block.object("subheader"), style.subheader, place)
        case "pageBlockSectionHeading": return text(block.object("text"), style.heading(Int(block.int("size") ?? 3)), place)
        case "pageBlockParagraph", "pageBlockThinking": return text(block.object("text"), style.paragraph, place)
        case "pageBlockFooter": return text(block.object("footer"), style.caption, place)
        case "pageBlockMathematicalExpression":
            let source = block.string("expression") ?? ""
            if let formula = MathFormula.make(source, size: style.paragraph.size, display: true)?.fitted(room(place)) {
                let size = CGSize(width: formula.width, height: ceil(formula.ascent + formula.descent) + 2)
                let name = "instantPage:formula:\(style.paragraph.color):\(Int(style.paragraph.size)):\(Int(room(place))):" + Data(source.utf8).base64EncodedString()
                media("media", place, nil, size: size, ["tile": drawnTile("formula", name, size, kind: "photo", event: nil)])
                return true
            }
            return text(Self.plain(block.string("expression") ?? ""), style.paragraph, place)
        case "pageBlockAuthorDate": return authorDate(block, place)
        case "pageBlockPreformatted": return code(block, place)
        case "pageBlockDivider":
            let room = max(40, width - (place.depth > 0 ? place.leading + place.trailing : 0))
            add("divider", nextId(), place, ["lineWidth": .num(floor(room / 2))])
            return true
        case "pageBlockList": return list(block, place)
        case "pageBlockBlockQuote", "pageBlockExpandableBlockQuote":
            return quote("blockQuote", Self.joined(block.objects("blocks")), credit: block.object("credit"), place)
        case "pageBlockPullQuote": return quote("pullQuote", block.object("text"), credit: block.object("credit"), place)
        case "pageBlockDetails": return details(block, place)
        case "pageBlockRelatedArticles": return related(block, place)
        case "pageBlockEmbeddedPost": return post(block, place)
        case "pageBlockPhoto", "pageBlockVideo", "pageBlockAnimation":
            guard let shown = tile(block, place) else { return false }
            media("media", place, block.object("caption"), size: shown.size, ["tile": shown.tile])
            return true
        case "pageBlockCollage": return collage(block, place)
        case "pageBlockSlideshow": return slideshow(block, place)
        case "pageBlockMap": return map(block, place)
        case "pageBlockEmbedded": return embedded(block, place)
        case "pageBlockAudio", "pageBlockVoiceNote": return audio(block, place)
        case "pageBlockDocument":
            guard let name = block.object("document")?.string("file_name"), !name.isEmpty else { return false }
            let drawn = text(Self.plain("📄 " + name), style.paragraph, place)
            standaloneCaption(block.object("caption"), place)
            return drawn
        case "pageBlockTable": return table(block, place)
        case "pageBlockAnchor":
            let id = nextId()
            register(block.string("name") ?? "", id, place, reference: false)
            var place = place
            place.top = 0; place.bottom = 0
            add("anchor", id, place, [:])
            return false
        default: return false
        }
    }

    private func nextId() -> String { "block_\(next("block"))" }

    private func text(_ rich: TDObject?, _ attributes: InstantPageStyle.Attributes, _ place: Place, align: String? = nil) -> Bool {
        let id = nextId()
        let shown = convert(rich, attributes, id, place)
        guard !shown.runs.isEmpty else { return false }
        lastTextRTL = shown.rtl
        add("text", id, place, [
            "spans": shown.spans, "plainText": .string(shown.plain), "fontSize": .num(attributes.size), "lineHeight": .double(attributes.lineHeight),
            "color": .string(attributes.color), "align": .string(align ?? side(shown)),
        ])
        return true
    }

    private func side(_ shown: Converted) -> String { shown.rtl || rtl ? "trailing" : "leading" }

    private func authorDate(_ block: TDObject, _ place: Place) -> Bool {
        let author = block.object("author"), date = Int(block.int("publish_date") ?? 0)
        let day = Self.plain(dateText(date))
        let shown: TDObject?
        if Self.plainText(author).isEmpty { shown = date == 0 ? nil : day } else if date == 0 { shown = author } else {
            // "%1$@ • %2$@", in the language's order.
            let format = strings("InstantPage.AuthorAndDateTitle", fallback: "%1$@ • %2$@")
            var parts: [[String: Any]] = [], rest = Substring(format)
            while let found = ["%1$@", "%2$@"].compactMap({ rest.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) {
                parts.append(Self.plain(String(rest[..<found.lowerBound])).fields)
                parts.append((rest[found] == "%1$@" ? author ?? day : day).fields)
                rest = rest[found.upperBound...]
            }
            parts.append(Self.plain(String(rest)).fields)
            shown = TDObject("richTexts", ["texts": parts])
        }
        guard let shown else { return false }
        return text(shown, style.caption, place, align: rtl || lastTextRTL ? "trailing" : nil)
    }

    private func dateText(_ date: Int) -> String {
        guard date != 0 else { return "" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: strings.language)
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return formatter.string(from: Date(timeIntervalSince1970: Double(date)))
    }

    private func code(_ block: TDObject, _ place: Place) -> Bool {
        let id = nextId(), language = (block.string("language") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var place = place
        if place.depth == 0 { place.leading = 0; place.trailing = 0 }
        add("preformatted", id, place, [
            "hasHeader": .bool(!language.isEmpty), "language": .string(language),
            "spans": convert(block.object("text"), style.paragraph, id, place, mono: true, language: language).spans, "fontSize": .num(style.paragraph.size),
        ])
        return true
    }

    private func list(_ block: TDObject, _ place: Place) -> Bool {
        let items = block.objects("items")
        guard !items.isEmpty else { return false }
        let size = style.paragraph.size
        // TDLib labels every item: "•", or its number as the page writes it ("1.", "b)"); a checkbox replaces the label.
        let markers = items.map { item -> String in
            if item.bool("has_checkbox") { return item.bool("is_checked") ? "☑" : "☐" }
            let label = item.string("label") ?? ""
            return label == "•" || label.isEmpty ? "" : label
        }
        let ordered = markers.contains { !$0.isEmpty }
        let markerWidth = markers.map { $0.isEmpty ? 0 : ceil(measure($0, size).width) }.max() ?? 0
        let gap: CGFloat = ordered ? 12 : 20
        for (index, item) in items.enumerated() {
            var here = place
            here.top = index == 0 ? place.top : 18
            here.bottom = index == items.count - 1 ? place.bottom : 0
            var inner = item.objects("blocks")
            // The first paragraph stands beside the marker, whatever else the item holds goes under it.
            let first = inner.first?.type == "pageBlockParagraph" || inner.first?.type == "pageBlockThinking" ? inner.removeFirst().object("text") : Self.plain(" ")
            let id = nextId(), shown = convert(first, style.paragraph, id, here)
            var line = here
            if !inner.isEmpty { line.bottom = 0 }
            add("listItem", id, line, [
                "ordered": .bool(ordered), "marker": .string(markers[index].isEmpty && ordered ? "•" : markers[index]),
                "markerWidth": .num(max(12, markerWidth)), "markerSpacing": .num(gap),
                "bulletOffsetY": .num(max(2, floor((size * 1.32 - 6) / 2))), "spans": shown.spans, "fontSize": .num(size), "align": .string(side(shown)),
            ])
            if !inner.isEmpty {
                var nested = here
                nested.leading += gap + (ordered ? max(12, markerWidth) : 0)
                append(inner, nested, first: 10, last: here.bottom)
            }
        }
        return true
    }

    private func quote(_ kind: String, _ rich: TDObject?, credit: TDObject?, _ place: Place) -> Bool {
        let id = nextId()
        let shown = convert(rich, style.paragraph, id, place, italic: true), caption = convert(credit, style.caption, id, place)
        guard !shown.runs.isEmpty || !caption.runs.isEmpty else { return false }
        add(kind, id, place, [
            "spans": shown.spans, "fontSize": .num(style.paragraph.size), "hasCaption": .bool(!caption.runs.isEmpty), "captionSpans": caption.spans,
            "captionFontSize": .num(style.caption.size), "align": .string(side(shown)),
        ])
        return true
    }

    private func details(_ block: TDObject, _ place: Place) -> Bool {
        let index = next("details"), id = nextId(), open = block.bool("is_open")
        let shown = convert(block.object("header"), style.paragraph, id, place)
        var head = place
        head.bottom = 0
        add("detailsHeader", id, head, [
            "detailsIndex": .int(index), "initialExpanded": .bool(open), "spans": shown.spans, "plainText": .string(shown.plain),
            "fontSize": .num(style.paragraph.size), "align": .string(side(shown)),
        ])
        var inner = place
        inner.details.append((index, open))
        append(block.objects("blocks"), inner)
        return true
    }

    private func related(_ block: TDObject, _ place: Place) -> Bool {
        let id = nextId(), articles = block.objects("articles")
        var head = place
        head.bottom = 0
        let title = TDObject("richTextBold", ["text": (block.object("header") ?? Self.plain("")).fields])
        add("relatedHeader", id, head, ["spans": convert(title, style.paragraph, id, place).spans, "fontSize": .num(style.paragraph.size),
                                        "align": .string(rtl ? "trailing" : "leading")])
        for (index, article) in articles.enumerated() {
            let last = index == articles.count - 1
            var row = place
            row.top = 0; row.bottom = last ? place.bottom : 0
            let author = article.string("author") ?? "", date = Int(article.int("publish_date") ?? 0)
            let picture = picture(article.object("photo"), for: 100)
            add("relatedArticle", nextId(), row, [
                "articleIndex": .int(next("article")), "title": .string(article.string("title") ?? ""), "titleFontSize": .num(style.article.size),
                "author": author.isEmpty ? .null : .string(author), "dateText": date == 0 ? .null : .string(dateText(date)),
                "description": .string(author.isEmpty && date == 0 ? article.string("description") ?? "" : ""), "descFontSize": .num(style.caption.size),
                "hasCover": .bool(picture != nil), "coverImage": .string(picture?.name ?? ""), "url": .string(article.string("url") ?? ""),
                // Telegram keeps these pages: a click stays in the reader.
                "webpageId": .string("page"), "isLast": .bool(last),
            ])
        }
        return true
    }

    private func post(_ block: TDObject, _ place: Place) -> Bool {
        let author = block.string("author") ?? "", date = dateText(Int(block.int("date") ?? 0))
        if !author.isEmpty || !date.isEmpty {
            var head = place
            head.bottom = 10
            let avatar = author.isEmpty ? nil : picture(block.object("author_photo"), for: 100)
            add("postEmbedHeader", nextId(), head, [
                "hasAvatar": .bool(avatar != nil),
                "avatar": avatar.map { drawnTile("avatar", $0.name, CGSize(width: 50, height: 50), radius: 25, kind: "avatar", event: nil) } ?? .record([:]),
                "author": .string(author), "dateText": .string(date), "fontSize": .num(style.paragraph.size), "captionFontSize": .num(style.caption.size),
            ])
        }
        var inner = place
        inner.leading += 20
        inner.depth += 1
        inner.barX = place.leading
        append(block.objects("blocks"), inner, first: 0, last: 4)
        standaloneCaption(block.object("caption"), place)
        return true
    }

    private func standaloneCaption(_ caption: TDObject?, _ place: Place) {
        let words = caption?.object("text"), credit = caption?.object("credit")
        let hasWords = !Self.plainText(words).isEmpty, hasCredit = !Self.plainText(credit).isEmpty
        var place = place
        let bottom = place.bottom
        if hasWords { place.top = 14; place.bottom = hasCredit ? 0 : bottom; _ = text(words, style.caption, place) }
        if hasCredit { place.top = hasWords ? 10 : 14; place.bottom = bottom; _ = text(credit, style.credit, place) }
    }

    // MARK: - Media

    private func room(_ place: Place) -> CGFloat { max(40, width - (place.depth > 0 ? place.leading + place.trailing : 0)) }

    private func media(_ kind: String, _ place: Place, _ caption: TDObject?, size: CGSize, id: String? = nil, _ extra: [String: Value]) {
        let id = id ?? nextId()
        var fields: [String: Value] = [
            "itemKey": .string(id), "blocked": .bool(false), "mediaWidth": .num(size.width), "mediaHeight": .num(size.height),
            "isCover": .bool(place.cover), "captionInset": .num(place.leading),
        ]
        fields.merge(extra) { $1 }
        fields.merge(captionFields(caption, id, place)) { $1 }
        add(kind, id, place, fields)
    }

    private func captionFields(_ caption: TDObject?, _ id: String, _ place: Place) -> [String: Value] {
        let words = convert(caption?.object("text"), style.caption, id, place), credit = convert(caption?.object("credit"), style.credit, id, place)
        return ["hasCaption": .bool(!words.runs.isEmpty), "captionSpans": words.spans, "captionAlign": .string(side(words)), "captionFontSize": .num(style.caption.size),
                "hasCredit": .bool(!credit.runs.isEmpty), "creditSpans": credit.spans, "creditAlign": .string(side(words)), "creditFontSize": .num(style.credit.size)]
    }

    /// A photo's file for a picture about `pixels` wide.
    private func picture(_ photo: TDObject?, for pixels: Int) -> (name: String, size: CGSize)? {
        let sizes = (photo?.objects("sizes") ?? []).filter { ($0.int("width") ?? 0) > 0 }.sorted { ($0.int("width") ?? 0) < ($1.int("width") ?? 0) }
        guard let largest = sizes.last, let shown = sizes.first(where: { Int($0.int("width") ?? 0) >= pixels }) ?? sizes.last,
              let file = shown.object("photo") else { return nil }
        return (name(file, mini: photo?.object("minithumbnail")), CGSize(width: CGFloat(largest.int("width") ?? 0), height: CGFloat(largest.int("height") ?? 0)))
    }

    private func name(_ file: TDObject, mini: TDObject?) -> String {
        let id = file.int("id") ?? 0
        out.pictures[id] = (file, mini?.string("data"))
        return "instantPage:\(id):\(isLoaded(file) ? 1 : 0)"
    }

    private func drawnTile(_ key: String, _ image: String, _ size: CGSize, radius: CGFloat = 0, kind: String, event: Value?) -> Value {
        .record(["key": .string("\(key)_\(next("item"))"), "native": .bool(false), "image": .string(image), "kind": .string(kind), "w": .num(size.width), "h": .num(size.height),
                 "radius": .num(radius), "pin": .string(""), "pinW": .int(0), "pinH": .int(0), "gif": .string(""), "tappable": .bool(event != nil),
                 "event": event ?? .record([:])])
    }

    /// fittedMediaSize: into the page's width and 1200 high; a cover fills the width, cut at 3:5.
    private func fitted(_ size: CGSize, _ place: Place) -> CGSize {
        let room = room(place)
        guard size.width > 0, size.height > 0 else { return CGSize(width: room, height: floor(room * 3 / 5)) }
        if place.cover { return CGSize(width: room, height: max(1, min(floor(size.height * room / size.width), floor(room * 3 / 5)))) }
        let k = min(room / size.width, 1200 / size.height)
        return CGSize(width: max(1, floor(size.width * k)), height: max(1, floor(size.height * k)))
    }

    /// A photo's, video's or animation's tile; `square` cuts it for a collage.
    private func tile(_ block: TDObject, _ place: Place, square: CGFloat? = nil) -> (tile: Value, size: CGSize)? {
        let image: String, pixels: CGSize, content: TDObject, kind: String
        switch block.type {
        case "pageBlockPhoto":
            guard let photo = block.object("photo"), let found = picture(photo, for: Int(square ?? room(place)) * 2) else { return nil }
            (image, pixels, kind) = (found.name, found.size, "photo")
            content = TDObject("messagePhoto", ["photo": photo.fields])
        case "pageBlockVideo", "pageBlockAnimation":
            let key = block.type == "pageBlockVideo" ? "video" : "animation"
            guard let video = block.object(key) else { return nil }
            pixels = CGSize(width: CGFloat(video.int("width") ?? 0), height: CGFloat(video.int("height") ?? 0))
            image = video.object("thumbnail")?.object("file").map { name($0, mini: video.object("minithumbnail")) } ?? ""
            kind = "video"
            content = TDObject(key == "video" ? "messageVideo" : "messageAnimation", [key: video.fields])
        default: return nil
        }
        let index = out.media.count
        var full = content.fields
        full["caption"] = ["@type": "formattedText", "text": Self.plainText(block.object("caption")?.object("text")), "entities": [Any]()]
        out.media.append(InstantPageMedia(kind: kind, content: TDObject(content.type, full)))
        let size = square.map { CGSize(width: $0, height: $0) } ?? fitted(pixels, place)
        // A photo that is a link opens its page, as in a browser.
        let url = block.string("url") ?? ""
        let event: Value = url.isEmpty ? .record(["kind": .string("gallery"), "mediaIndex": .int(index), "slideIndex": .int(0)])
            : .record(["kind": .string("externalUrl"), "url": .string(url)])
        return (drawnTile(kind, image, size, kind: kind, event: event), size)
    }

    private func collage(_ block: TDObject, _ place: Place) -> Bool {
        let inner = block.objects("blocks"), room = max(60, room(place))
        guard !inner.isEmpty else { return false }
        let perRow = max(1, Int(min((room / 150).rounded(), CGFloat(inner.count))))
        let side = floor((room - 2 * CGFloat(perRow - 1)) / CGFloat(perRow) * 2) / 2
        let tiles = inner.compactMap { tile($0, place, square: side)?.tile }
        guard !tiles.isEmpty else { return false }
        let rows = stride(from: 0, to: tiles.count, by: perRow).map { start -> Value in
            .record(["id": .string("row_\(start / perRow)"), "tiles": .list(Array(tiles[start ..< min(start + perRow, tiles.count)]))])
        }
        media("collage", place, block.object("caption"), size: CGSize(width: room, height: side), ["rows": .list(rows)])
        return true
    }

    private func slideshow(_ block: TDObject, _ place: Place) -> Bool {
        let first = out.media.count
        var slides: [Value] = [], height: CGFloat = 0
        for item in block.objects("blocks") where item.type == "pageBlockPhoto" {
            guard let shown = tile(item, place), case .record(let fields) = shown.tile, let image = fields["image"] else { continue }
            height = max(height, shown.size.height)
            slides.append(.record(["id": .string("slide_\(next("item"))"), "image": image]))
        }
        guard !slides.isEmpty else { return false }
        let id = nextId()
        media("slideshow", place, block.object("caption"), size: CGSize(width: room(place), height: height), id: id,
              ["slides": .list(slides), "slideCount": .int(slides.count), "firstMediaIndex": .int(first)])
        if slides.count > 1 { slideshows.append(.record(["key": .string(id), "count": .int(slides.count)])) }
        return true
    }

    /// The map as TDLib draws it for this place: `InstantPageLibrary` asks for the picture by the name.
    private func map(_ block: TDObject, _ place: Place) -> Bool {
        guard let point = block.object("location"), let latitude = point.double("latitude"), let longitude = point.double("longitude") else { return false }
        let size = fitted(CGSize(width: CGFloat(block.int("width") ?? 0), height: CGFloat(block.int("height") ?? 0)), place)
        let image = "instantPage:map:\(latitude),\(longitude),\(block.int("zoom") ?? 15),\(Int(size.width)),\(Int(size.height))"
        media("media", place, block.object("caption"), size: size, ["tile": drawnTile("map", image, size, radius: 5, kind: "map", event: .record([
            "kind": .string("map"), "lat": .double(latitude), "lon": .double(longitude)]))])
        return true
    }

    /// A page inside the page. There is no browser view here: its poster, or its address, opens it outside.
    private func embedded(_ block: TDObject, _ place: Place) -> Bool {
        var url = block.string("url") ?? ""
        if Lockdown.rule(.webEmbeds) == .never {
            _ = text(Self.plain(Strings.shared("Lockdown.Blocked.WebEmbeds")), style.paragraph, place)
            standaloneCaption(block.object("caption"), place)
            return true
        }
        if url.lowercased().contains("youtube") { url = url.replacingOccurrences(of: "embed/", with: "watch?v=") }
        if !url.isEmpty, let poster = picture(block.object("poster_photo"), for: Int(width) * 2) {
            let pixels = CGSize(width: CGFloat(block.int("width") ?? 0), height: CGFloat(block.int("height") ?? 0))
            let size = fitted(pixels.width > 0 && pixels.height > 0 ? pixels : poster.size, place)
            media("media", place, block.object("caption"), size: size, ["tile": drawnTile("embed", poster.name, size, kind: "video", event: .record([
                "kind": .string("externalUrl"), "url": .string(url)]))])
            return true
        }
        let drawn = !url.isEmpty && text(TDObject("richTextUrl", ["text": Self.plain(url).fields, "url": url, "is_cached": false]), style.paragraph, place)
        standaloneCaption(block.object("caption"), place)
        return drawn
    }

    private func audio(_ block: TDObject, _ place: Place) -> Bool {
        let voice = block.object("voice_note"), sound = block.object("audio")
        guard let file = voice?.object("voice") ?? sound?.object("audio"), let fileId = file.int("id") else { return false }
        out.audio["\(fileId)"] = file
        let title = sound?.string("title") ?? "", artist = sound?.string("performer") ?? ""
        let name = title.isEmpty ? sound?.string("file_name") ?? "" : title
        var spans: [Value] = [.record(["text": .string(name), "weight": .string("medium"), "color": .string(style.appText)])]
        if !artist.isEmpty { spans.append(.record(["text": .string(" - " + artist), "color": .string(style.grayText)])) }
        media("audio", place, block.object("caption"), size: CGSize(width: width, height: 48), [
            "audioId": .string("\(fileId)"), "hasTitle": .bool(!name.isEmpty), "titleSpans": .list(name.isEmpty ? [] : spans),
            "titlePlain": .string(artist.isEmpty ? name : name + " - " + artist), "textColor": .string(style.appText), "grayColor": .string(style.grayText),
            "borderColor": .string(style.border), "playImage": .string("instantPage:play"), "pauseImage": .string("instantPage:pause"),
        ])
        return true
    }

    // MARK: - Tables

    private struct Cell {
        var object: TDObject
        var row: Int, column: Int, rows: Int, columns: Int
        var text: Converted
        var isEmpty: Bool { text.runs.isEmpty }
    }

    /// layoutInstantPageTable: the columns between their narrowest and widest contents, stretched to the page or, when
    /// even the narrowest do not fit, scrolled.
    private func table(_ block: TDObject, _ place: Place) -> Bool {
        let rows = (block.fields["cells"] as? [[[String: Any]]] ?? []).map { $0.map { TDObject($0) } }
        guard !rows.isEmpty else { return false }
        let id = nextId(), attributes = style.table
        let caption = convert(block.object("caption"), style.caption, id, place)
        let line = ceil(attributes.size * 1.35), padX: CGFloat = 24, padY: CGFloat = 28
        let border: CGFloat = block.bool("is_bordered") ? 1 : 0, striped = block.bool("is_striped")
        let room = max(120, width - place.leading - place.trailing)

        // Where each cell stands once the spans of the rows above are taken.
        var taken: Set<[Int]> = [], cells: [Cell] = [], columnCount = 0
        let widest = rows.map { $0.reduce(0) { $0 + max(1, min(100, Int($1.int("colspan") ?? 1))) } }.max() ?? 1
        for (r, row) in rows.enumerated() {
            var c = 0
            for object in row {
                while taken.contains([r, c]) { c += 1 }
                let columns = max(1, min(widest, Int(object.int("colspan") ?? 1))), spanned = max(1, min(rows.count - r, Int(object.int("rowspan") ?? 1)))
                for y in r ..< r + spanned { for x in c ..< c + columns { taken.insert([y, x]) } }
                cells.append(Cell(object: object, row: r, column: c, rows: spanned, columns: columns, text: convert(object.object("text"), attributes, id, place)))
                c += columns
                columnCount = max(columnCount, c)
            }
        }
        guard columnCount > 0 else { return false }

        var narrow = [CGFloat](repeating: 1, count: columnCount), wide = narrow
        let limit = max(40, room - padX)
        func widths(_ cell: Cell) -> (CGFloat, CGFloat) {
            guard !cell.isEmpty else { return (1, 1) }
            let words = cell.text.plain.split(whereSeparator: \.isWhitespace).map { measure(String($0), attributes.size, bold: true).width }.max() ?? 0
            let least = min(limit, ceil(words)) + padX
            return (least, max(least, min(limit, ceil(measure(cell.text, attributes.size, limit).width)) + padX))
        }
        for cell in cells where cell.columns == 1 {
            let (least, most) = widths(cell)
            narrow[cell.column] = max(narrow[cell.column], least)
            wide[cell.column] = max(wide[cell.column], most)
        }
        for cell in cells where cell.columns > 1 {
            let (least, most) = widths(cell), span = cell.column ..< cell.column + cell.columns
            for (widths, wanted) in [(\Pair.narrow, least), (\Pair.wide, most)] {
                var pair = Pair(narrow: narrow, wide: wide)
                let missing = wanted - span.reduce(0) { $0 + pair[keyPath: widths][$1] }
                if missing > 0 { for x in span { pair[keyPath: widths][x] += ceil(missing / CGFloat(cell.columns)) } }
                (narrow, wide) = (pair.narrow, pair.wide)
            }
        }
        let whole = room - border, most = wide.reduce(0, +), least = narrow.reduce(0, +)
        var columns: [CGFloat]
        if most <= whole {
            columns = wide.map { $0 + floor((whole - most) * $0 / most) }
        } else if least < whole {
            // Every column its narrowest, the rest shared by how much more each wants.
            let wanting = max(1, zip(wide, narrow).reduce(0) { $0 + $1.0 - $1.1 })
            columns = zip(narrow, wide).map { $0 + floor((whole - least) * ($1 - $0) / wanting) }
        } else {
            columns = narrow
        }
        if least < whole { columns[columnCount - 1] += whole - columns.reduce(0, +) }

        // The rows' heights, then what the cells over several rows still need, in their last one.
        var heights = [CGFloat](repeating: 0, count: rows.count)
        func contentHeight(_ cell: Cell) -> CGFloat {
            guard !cell.isEmpty else { return 0 }
            let w = (cell.column ..< cell.column + cell.columns).reduce(0) { $0 + columns[$1] } - padX
            return CGFloat(measure(cell.text, attributes.size, w).lines) * line
        }
        let contents = cells.map(contentHeight)
        for (cell, height) in zip(cells, contents) where cell.rows == 1 && height > 0 { heights[cell.row] = max(heights[cell.row], height + padY) }
        for (cell, height) in zip(cells, contents) where cell.rows > 1 && height > 0 {
            let end = cell.row + cell.rows - 1, have = heights[cell.row ... end].reduce(0, +)
            if height + padY > have { heights[end] += height + padY - have }
        }

        let total = columns.reduce(0, +) + border, tall = heights.reduce(0, +) + border
        var drawn: [Value] = []
        for (index, cell) in cells.enumerated() {
            let w = (cell.column ..< cell.column + cell.columns).reduce(0) { $0 + columns[$1] }, h = heights[cell.row ..< cell.row + cell.rows].reduce(0, +)
            guard h > 0 else { continue }
            var x = columns[..<cell.column].reduce(0, +)
            let y = heights[..<cell.row].reduce(0, +)
            var left = cell.column == 0, right = cell.column + cell.columns == columnCount
            if rtl { x = total - border - x - w; swap(&left, &right) }
            let top = cell.row == 0, bottom = cell.row + cell.rows == rows.count
            let textY: CGFloat
            switch cell.object.object("valign")?.type {
            case "pageBlockVerticalAlignmentMiddle": textY = (h - contents[index]) / 2
            case "pageBlockVerticalAlignmentBottom": textY = h - contents[index] - padY / 2
            default: textY = padY / 2
            }
            let align = cell.object.object("align")?.type
            func corner(_ on: Bool) -> Value { .int(on ? 5 : 0) }
            drawn.append(.record([
                "i": .string("\(id)_cell_\(index)"), "x": .num(place.leading + x), "y": .num(y), "w": .num(w + border), "h": .num(h + border),
                "tx": .num(padX / 2 + border / 2), "ty": .num(textY + border / 2), "tw": .num(max(1, w - padX)), "lh": .num(line),
                "hasText": .bool(!cell.isEmpty), "spans": cell.text.spans,
                "align": .string(align == "pageBlockHorizontalAlignmentCenter" ? "center" : align == "pageBlockHorizontalAlignmentRight" ? "trailing" : "leading"),
                "filled": .bool(cell.object.bool("is_header") || (striped && cell.row % 2 == 0)), "rounded": .bool((top || bottom) && (left || right)),
                "tl": corner(top && left), "tr": corner(top && right), "bl": corner(bottom && left), "br": corner(bottom && right),
            ]))
        }
        add("table", id, place, [
            "hasTitle": .bool(!caption.runs.isEmpty), "titleSpans": caption.spans, "captionFontSize": .num(style.caption.size), "cells": .list(drawn),
            "contentWidth": .num(place.leading + total + place.trailing), "tableHeight": .num(tall), "rtl": .bool(rtl), "flat": .bool(false),
            "fontSize": .num(attributes.size), "textColor": .string(attributes.color), "fillColor": .string(style.tableHeader),
            "borderColor": .string(style.tableBorder), "borderWidth": .num(border),
        ])
        return true
    }

    private struct Pair { var narrow: [CGFloat], wide: [CGFloat] }

    private func measure(_ text: String, _ size: CGFloat, bold: Bool = false) -> (width: CGFloat, lines: Int) {
        let font = LoomShapedFont.systemFont(ofSize: size, weight: bold ? .medium : .regular)
        let shaped = texts.shape("ip:\(size):\(bold):\(text)", [TextPiece(text, font, .black)], maxWidth: 100_000)
        return (shaped.size.width, shaped.lines)
    }

    private func measure(_ text: Converted, _ size: CGFloat, _ width: CGFloat) -> (width: CGFloat, lines: Int) {
        let pieces = text.runs.map { TextPiece($0.text, .systemFont(ofSize: $0.style.size ?? size, weight: $0.style.weight == nil ? .regular : .semibold), .black) }
        // A little narrower than it will have: the document breaks the lines itself.
        let shaped = texts.shape("ipt:\(size):\(Int(width)):\(text.plain)", pieces, maxWidth: max(20, width - 1))
        return (shaped.size.width + 2, max(1, shaped.lines))
    }

    // MARK: - Rich text

    private struct SpanStyle: Equatable {
        var weight: String?
        var italic = false, mono = false, underline = false, strike = false, spoiler = false
        var size: CGFloat?
        var color: String?, background: String?, link: String?
    }

    private struct Converted {
        var runs: [(text: String, style: SpanStyle, emoji: String?)] = []
        var plain = "", rtl = false
        var spans: Value = .list([])
    }

    private func register(_ name: String, _ block: String, _ place: Place, reference: Bool) {
        guard !name.isEmpty, anchors[name] == nil else { return }
        anchors[name] = .record(["blockId": .string(block), "details": .list(place.details.map { .int($0.index) }), "offset": .int(-10), "reference": .bool(reference)])
    }

    private func convert(_ rich: TDObject?, _ base: InstantPageStyle.Attributes, _ block: String, _ place: Place, italic: Bool = false, mono: Bool = false, language: String? = nil) -> Converted {
        var out = Converted()
        func add(_ text: String, _ style: SpanStyle) {
            guard !text.isEmpty else { return }
            if let last = out.runs.last, last.emoji == nil, last.style == style { out.runs[out.runs.count - 1].text += text } else { out.runs.append((text, style, nil)) }
        }
        func target(_ url: String, page: Bool = false) -> String {
            let key = "link_\(next("link"))"
            links[key] = .record(["url": .string(url), "webpageId": .string(page ? "page" : "")])
            return key
        }
        func walk(_ node: TDObject?, _ style: SpanStyle) {
            guard let node else { return }
            let inner = node.object("text")
            var next = style
            func link(_ url: String, page: Bool = false) {
                next.color = self.style.link
                if !url.isEmpty { next.link = target(url, page: page) }
                if page { next.background = self.style.linkHighlight }
                walk(inner, next)
            }
            switch node.type {
            case "richTextPlain": add(node.string("text") ?? "", style)
            case "richTexts": for part in node.objects("texts") { walk(part, style) }
            case "richTextBold": next.weight = "bold"; walk(inner, next)
            case "richTextItalic": next.italic = true; walk(inner, next)
            case "richTextUnderline": next.underline = true; walk(inner, next)
            case "richTextStrikethrough": next.strike = true; walk(inner, next)
            case "richTextFixed": next.mono = true; walk(inner, next)
            case "richTextSpoiler": next.spoiler = true; walk(inner, next)
            case "richTextMarked": next.background = self.style.marker; walk(inner, next)
            case "richTextSubscript", "richTextSuperscript": next.size = ((style.size ?? base.size) * 0.85).rounded(); walk(inner, next)
            case "richTextUrl": link(node.string("url") ?? "", page: node.bool("is_cached"))
            case "richTextEmailAddress": link("mailto:" + (node.string("email_address") ?? ""))
            case "richTextPhoneNumber": link("tel:" + (node.string("phone_number") ?? ""))
            case "richTextMention": link("https://t.me/" + (node.string("username") ?? "").replacingOccurrences(of: "@", with: ""))
            case "richTextMentionName": link("tg://user?id=\(node.int("user_id") ?? 0)")
            case "richTextHashtag", "richTextCashtag", "richTextBotCommand", "richTextBankCardNumber", "richTextTonAddress": link("")
            case "richTextCustomEmoji":
                let alternative = node.string("alternative_text") ?? ""
                out.runs.append((alternative.isEmpty ? " " : alternative, style, "\(node.int("custom_emoji_id") ?? 0)"))
            case "richTextMathematicalExpression": add(node.string("expression") ?? "", style)
            case "richTextReference": register(node.string("name") ?? "", block, place, reference: true); walk(inner, style)
            case "richTextAnchor": register(node.string("name") ?? "", block, place, reference: false)
            case "richTextReferenceLink": link(pageUrl + "#" + (node.string("reference_name") ?? ""))
            case "richTextAnchorLink": link(pageUrl + "#" + (node.string("anchor_name") ?? ""))
            case "richTextIcon": break
            case "richTextButton": add(node.object("button")?.string("text") ?? "", style)
            default: walk(inner, style)
            }
        }
        var start = SpanStyle()
        start.weight = base.medium ? "medium" : nil
        start.italic = italic
        start.mono = mono
        walk(rich, start)
        out.plain = out.runs.map(\.text).joined()
        if let language, let tones = style.codeTones, out.runs.count == 1, out.runs[0].style.color == nil, let parts = CodeColors.shared.spans(out.plain, language: language) {
            let units = Array(out.plain.utf16), style = out.runs[0].style
            var at = 0
            out.runs = []
            for part in parts where part.start >= at && part.end <= units.count && !(part.end < units.count && UTF16.isTrailSurrogate(units[part.end])) && !UTF16.isTrailSurrogate(units[part.start]) {
                // Loom keeps so many spans in a text: the rest stays in one colour.
                guard out.runs.count < LoomSpans.maxSpans - 3 else { break }
                add(String(decoding: units[at..<part.start], as: UTF16.self), style)
                var colored = style
                colored.color = tones.color(part.kind).hex
                add(String(decoding: units[part.start..<part.end], as: UTF16.self), colored)
                at = part.end
            }
            add(String(decoding: units[at...], as: UTF16.self), style)
        }
        out.rtl = Self.containsRTL(out.plain)
        // Loom keeps so many spans in a text; the rest of a longer one is plain.
        let most = LoomSpans.maxSpans
        var runs = out.runs
        if runs.count > most {
            let rest = runs[(most - 1)...].map(\.text).joined()
            runs = Array(runs[..<(most - 1)]) + [(rest, SpanStyle(), nil)]
        }
        out.spans = .list(runs.map { run in
            var span: [String: Value] = ["text": .string(run.text)]
            if let weight = run.style.weight { span["weight"] = .string(weight) }
            for (key, on) in [("italic", run.style.italic), ("mono", run.style.mono), ("underline", run.style.underline), ("strike", run.style.strike),
                              ("spoiler", run.style.spoiler)] where on { span[key] = .bool(true) }
            if let size = run.style.size { span["size"] = .num(size) }
            for (key, value) in [("color", run.style.color), ("background", run.style.background), ("link", run.style.link), ("emoji", run.emoji)] {
                if let value { span[key] = .string(value) }
            }
            return .record(LoomRecord(span))
        })
        return out
    }

    static func plain(_ text: String) -> TDObject { TDObject("richTextPlain", ["text": text]) }

    /// The words of a rich text.
    public static func plainText(_ rich: TDObject?) -> String {
        guard let rich else { return "" }
        switch rich.type {
        case "richTextPlain": return rich.string("text") ?? ""
        case "richTexts": return rich.objects("texts").map { plainText($0) }.joined()
        case "richTextCustomEmoji": return rich.string("alternative_text") ?? ""
        case "richTextMathematicalExpression": return rich.string("expression") ?? ""
        case "richTextButton": return rich.object("button")?.string("text") ?? ""
        default: return plainText(rich.object("text"))
        }
    }

    /// instantPageRichTextFromBlocks: a quote's blocks as one text, a line each.
    static func joined(_ blocks: [TDObject]) -> TDObject {
        var parts: [[String: Any]] = []
        func add(_ text: TDObject?) {
            guard let text else { return }
            if !parts.isEmpty { parts.append(plain("\n").fields) }
            parts.append(text.fields)
        }
        for block in blocks {
            switch block.type {
            case "pageBlockList":
                for item in block.objects("items") {
                    add(TDObject("richTexts", ["texts": [plain((item.string("label") ?? "•") + " ").fields, joined(item.objects("blocks")).fields]]))
                }
            case "pageBlockBlockQuote", "pageBlockExpandableBlockQuote", "pageBlockDetails":
                add(block.object("header")); add(joined(block.objects("blocks"))); add(block.object("credit").flatMap { plainText($0).isEmpty ? nil : $0 })
            default:
                add(["text", "title", "subtitle", "header", "subheader", "kicker", "footer"].lazy.compactMap { block.object($0) }.first)
            }
        }
        return TDObject("richTexts", ["texts": parts])
    }
}

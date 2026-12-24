import AlkuCore
import Foundation
import TDClient

extension DemoServer {
    /// Demo mode's article for every address: each kind of block the reader draws.
    public func installInstantView() {
        server.on("getWebPageInstantView") { request in
            let url = request.string("url") ?? ""
            if url.contains("nothing") { return TDObject("error", ["code": 404, "message": "Not Found"]) }
            return Self.article(second: url.contains("second"))
        }
    }

    typealias Rich = [String: Any]
    private static func plain(_ s: String) -> Rich { ["@type": "richTextPlain", "text": s] }
    private static func rich(_ type: String, _ s: String, _ more: Rich = [:]) -> Rich { ["@type": "richText" + type, "text": plain(s)].merging(more) { $1 } }
    private static func texts(_ list: Rich...) -> Rich { ["@type": "richTexts", "texts": list] }
    private static func block(_ type: String, _ fields: Rich = [:]) -> Rich { ["@type": "pageBlock" + type].merging(fields) { $1 } }
    private static func paragraph(_ s: String) -> Rich { block("Paragraph", ["text": plain(s)]) }
    private static func caption(_ s: String = "", _ credit: String = "") -> Rich { ["@type": "pageBlockCaption", "text": plain(s), "credit": plain(credit)] }
    private static func photo(_ id: Int) -> Rich {
        ["@type": "photo", "sizes": [["@type": "photoSize", "type": "x", "width": 320, "height": 240,
                                      "photo": ["@type": "file", "id": id, "local": ["@type": "localFile", "is_downloading_completed": true, "path": "demo"]]]]]
    }
    private static func picture(_ id: Int, _ words: Rich = caption()) -> Rich { block("Photo", ["photo": photo(id), "caption": words, "url": "", "has_spoiler": false]) }

    static func article(second: Bool) -> TDObject {
        func item(_ label: String, _ blocks: Rich..., check: Bool? = nil) -> Rich {
            ["@type": "pageBlockListItem", "label": label, "blocks": blocks, "has_checkbox": check != nil, "is_checked": check ?? false, "value": 0, "type": ""]
        }
        func cell(_ s: String, header: Bool = false, align: String = "Left", columns: Int = 1, rows: Int = 1) -> Rich {
            ["@type": "pageBlockTableCell", "text": plain(s), "is_header": header, "colspan": columns, "rowspan": rows,
             "align": ["@type": "pageBlockHorizontalAlignment" + align], "valign": ["@type": "pageBlockVerticalAlignmentMiddle"]]
        }
        let first: [Rich] = [
            block("Cover", ["cover": picture(50_101, caption("Threads on a loom", "Photo: Demo"))]),
            block("Kicker", ["kicker": plain("Engineering")]),
            block("Title", ["title": plain("Running Loom documents on Linux")]),
            block("Subtitle", ["subtitle": plain("One interface, two systems")]),
            block("AuthorDate", ["author": plain("Marina"), "publish_date": 1_700_000_000]),
            block("Paragraph", ["text": texts(
                plain("The Linux host draws the "), rich("Bold", "same documents"), plain(" as macOS, with "), rich("Italic", "Cairo"), plain(" and "),
                rich("Fixed", "HarfBuzz"), plain(". See "), rich("Url", "the second article", ["url": "https://loom.example.org/second", "is_cached": true]), plain(", "),
                rich("Url", "the project's page", ["url": "https://loom.example.org/", "is_cached": false]), plain(" or "),
                rich("AnchorLink", "the table below", ["anchor_name": "numbers", "url": "https://loom.example.org/linux#numbers"]), plain(". "),
                rich("Marked", "Marked"), plain(", "), rich("Strikethrough", "struck"), plain(", "), rich("Underline", "underlined"), plain(", H"), rich("Subscript", "2"), plain("O."))]),
            block("Header", ["header": plain("What works")]),
            block("List", ["items": [item("•", paragraph("Lists, menus and windows")), item("•", paragraph("Text that wraps to a second line when the window is as narrow as this one usually is on a small screen"))]]),
            block("List", ["items": [item("1.", paragraph("Build it")), item("2.", paragraph("Open it"), paragraph("A second paragraph of the same item."))]]),
            block("List", ["items": [item("", paragraph("Tables"), check: true), item("", paragraph("Embedded pages"), check: false)]]),
            block("BlockQuote", ["blocks": [paragraph("If it looks different, it is a bug.")], "credit": plain("The team")]),
            block("Preformatted", ["text": plain("Text(\"Hello\")\n    .font(size: 17)\n    .color(.text)"), "language": "loom"]),
            block("Anchor", ["name": "numbers"]),
            block("Subheader", ["subheader": plain("Numbers")]),
            block("Table", ["caption": plain("Frames per second"), "is_bordered": true, "is_striped": true, "is_compact": false, "cells": [
                [cell("Screen", header: true), cell("macOS", header: true, align: "Center"), cell("Linux", header: true, align: "Center")],
                [cell("Chat list"), cell("120", align: "Right"), cell("120", align: "Right")],
                [cell("History", rows: 2), cell("118", align: "Right"), cell("112", align: "Right")],
                [cell("the same with animations, in both", align: "Center", columns: 2)],
            ]]),
            block("Details", ["header": plain("How it was measured"), "is_open": false, "blocks": [paragraph("On one laptop, with the window at 1112 by 860.")]]),
            block("PullQuote", ["text": plain("Same rows, same icons, same palette."), "credit": plain("Marina")]),
            block("Slideshow", ["blocks": [picture(50_102), picture(50_103), picture(50_104)], "caption": caption("Three evenings")]),
            block("Collage", ["blocks": [picture(50_105), picture(50_106), picture(50_107), picture(50_108), picture(50_109)], "caption": caption("The window at different hours")]),
            block("Divider"),
            block("Embedded", ["url": "https://video.example.org/embed/1", "html": "", "poster_photo": photo(50_110), "width": 640, "height": 360, "caption": caption("A recording"),
                               "is_full_width": false, "allow_scrolling": false]),
            block("EmbeddedPost", ["url": "https://social.example.org/1", "author": "Alexey", "author_photo": photo(50_111), "date": 1_700_100_000, "blocks": [paragraph("Tried it on my old ThinkPad. It flies.")], "caption": caption()]),
            block("Footer", ["footer": plain("Demo article; nothing here is real.")]),
            block("RelatedArticles", ["header": plain("Read more"), "articles": [
                ["@type": "pageBlockRelatedArticle", "url": "https://loom.example.org/second", "title": "Menus outside the window", "description": "", "photo": photo(50_112), "author": "Marina", "publish_date": 1_699_000_000],
                ["@type": "pageBlockRelatedArticle", "url": "https://loom.example.org/second", "title": "Fonts", "description": "How the text got its shape", "author": "", "publish_date": 0],
            ]]),
        ]
        let short: [Rich] = [block("Title", ["title": plain("Menus outside the window")]), paragraph("A menu is a window of its own, so it may reach past the edge of the one that opened it.")]
        return TDObject("webPageInstantView", ["blocks": second ? short : first, "view_count": 1200, "version": 2, "is_rtl": false, "is_full": true,
                                               "feedback_link": ["@type": "internalLinkTypeSavedMessages"]])
    }
}

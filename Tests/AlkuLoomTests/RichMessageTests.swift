@testable import AlkuCore
import Foundation
import TDClient
import XCTest

final class RichMessageTests: XCTestCase {
    private func plain(_ text: String) -> [String: Any] { ["@type": "richTextPlain", "text": text] }
    private func message(_ blocks: [[String: Any]], full: Bool = true) -> HistoryMessage {
        HistoryMessage(TDObject("message", ["id": 7, "chat_id": 1, "date": 5, "content": [
            "@type": "messageRichMessage", "message": ["@type": "richMessage", "blocks": blocks, "is_rtl": false, "is_full": full] as [String: Any]] as [String: Any]]))
    }
    /// Each entity as "type:words".
    private func entities(_ message: HistoryMessage) -> [String] {
        let words = message.text as NSString
        return (message.content?.object("text")?.objects("entities") ?? []).map {
            ($0.object("type")?.type.replacingOccurrences(of: "textEntityType", with: "") ?? "") + ":"
                + words.substring(with: NSRange(location: Int($0.int("offset") ?? 0), length: Int($0.int("length") ?? 0)))
        }
    }

    func testBlocksBecomeTextWithEntities() {
        let list: [String: Any] = ["@type": "pageBlockList", "items": [
            ["@type": "pageBlockListItem", "label": "1.", "blocks": [["@type": "pageBlockParagraph", "text": plain("Flour")] as [String: Any]]] as [String: Any],
            ["@type": "pageBlockListItem", "label": "", "has_checkbox": true, "is_checked": true, "blocks": [["@type": "pageBlockParagraph", "text": plain("Salt")] as [String: Any]]] as [String: Any],
        ]]
        let shown = message([
            ["@type": "pageBlockSectionHeading", "size": 1, "text": plain("Bread 🍞")],
            ["@type": "pageBlockParagraph", "text": ["@type": "richTexts", "texts": [plain("See "), ["@type": "richTextUrl", "url": "https://x.example", "text": ["@type": "richTextBold", "text": plain("this")] as [String: Any]] as [String: Any]]] as [String: Any]],
            list,
            ["@type": "pageBlockPreformatted", "language": "swift", "text": plain("let a = 1")],
            ["@type": "pageBlockPhoto", "caption": ["@type": "pageBlockCaption", "text": plain("A loaf")] as [String: Any]],
        ])
        XCTAssertEqual(shown.text, "Bread 🍞\n\nSee this\n\n1. Flour\n☑ Salt\n\nlet a = 1\n\n🖼 A loaf")
        XCTAssertEqual(Set(entities(shown)), ["Bold:Bread 🍞", "TextUrl:this", "Bold:this", "PreCode:let a = 1"])
        XCTAssertTrue(shown.hasFormatting)
        XCTAssertFalse(shown.isCutRich)
    }

    func testCutMessageIsCompleted() {
        var shown = message([["@type": "pageBlockParagraph", "text": plain("Begin")]], full: false)
        XCTAssertTrue(shown.isCutRich)
        XCTAssertEqual(shown.text, "Begin\n…")
        shown.complete(TDObject("richMessage", ["blocks": [["@type": "pageBlockBlockQuote", "blocks": [["@type": "pageBlockParagraph", "text": plain("All of it")] as [String: Any]]] as [String: Any]], "is_full": true]))
        XCTAssertFalse(shown.isCutRich)
        XCTAssertEqual(entities(shown), ["BlockQuote:All of it"])
    }

    func testTable() {
        func cell(_ s: String, header: Bool = false) -> [String: Any] { ["@type": "pageBlockTableCell", "text": plain(s), "is_header": header] }
        let shown = message([["@type": "pageBlockTable", "caption": plain("Times"), "cells": [[cell("Day", header: true), cell("Hour", header: true)], [cell("Mon"), cell("9")]]]])
        XCTAssertEqual(shown.text, "Times\nDay  |  Hour\nMon  |  9")
        XCTAssertEqual(entities(shown), ["Bold:Times", "Bold:Day", "Bold:Hour"])
    }
}

@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

private extension Value {
    var asRecord: LoomRecord? { if case .record(let record) = self { return record }; return nil }
}

@MainActor
final class InstantViewTests: XCTestCase {
    private func build(_ page: TDObject, width: CGFloat = 720) -> InstantPageDocument {
        InstantPageBuilder(style: InstantPageStyle(dark: false, serif: false), strings: Strings(language: "en"), width: width, texts: HostTexts()) { _ in true }
            .build(page, url: "https://loom.example.org/linux#x", title: "T", site: "Loom")
    }
    private func blocks(_ document: InstantPageDocument) -> [LoomRecord] { document.record.asRecord?["blocks"]?.asList?.compactMap(\.asRecord) ?? [] }
    private func plain(_ s: String) -> [String: Any] { ["@type": "richTextPlain", "text": s] }

    func testEveryDemoBlockIsDrawn() {
        let document = build(DemoServer.article(second: false)), list = blocks(document)
        let kinds = Set(list.compactMap { $0["kind"]?.asString })
        XCTAssertEqual(kinds, ["media", "text", "listItem", "blockQuote", "preformatted", "anchor", "table", "detailsHeader", "pullQuote", "slideshow", "collage", "divider",
                               "postEmbedHeader", "relatedHeader", "relatedArticle"])
        XCTAssertEqual(document.record.asRecord?["pageUrl"]?.asString, "https://loom.example.org/linux")
        XCTAssertNotNil(document.record.asRecord?["anchors"]?.asRecord?["numbers"])
        // The cover, three slides and five collage pictures; the embedded page's poster is no gallery picture.
        XCTAssertEqual(document.media.count, 9)
        XCTAssertEqual(Set(list.compactMap { $0["id"]?.asString }).count, list.count)
        let hidden = list.first { $0["detailsPath"]?.asList?.isEmpty == false }
        XCTAssertEqual(hidden?["plainText"]?.asString, "On one laptop, with the window at 1112 by 860.")
    }

    func testSpacing() {
        XCTAssertEqual(InstantPageBuilder.spacing(nil, "pageBlockCover"), 0)
        XCTAssertEqual(InstantPageBuilder.spacing("pageBlockCover", "pageBlockTitle"), 16)
        XCTAssertEqual(InstantPageBuilder.spacing("pageBlockTitle", "pageBlockAuthorDate"), 18)
        XCTAssertEqual(InstantPageBuilder.spacing("pageBlockAuthorDate", "pageBlockParagraph"), 34)
        XCTAssertEqual(InstantPageBuilder.spacing("pageBlockParagraph", "pageBlockParagraph"), 25)
        XCTAssertEqual(InstantPageBuilder.spacing("pageBlockParagraph", "pageBlockBlockQuote"), 27)
        XCTAssertEqual(InstantPageBuilder.spacing("pageBlockRelatedArticles", nil), 0)
    }

    func testTableFillsThePageAndHonoursSpans() throws {
        let table = try XCTUnwrap(blocks(build(DemoServer.article(second: false))).first { $0["kind"]?.asString == "table" })
        XCTAssertEqual(table["contentWidth"]?.asDouble, 720)
        let cells = table["cells"]?.asList?.compactMap(\.asRecord) ?? []
        XCTAssertEqual(cells.count, 9 + 1)
        func number(_ cell: LoomRecord, _ key: String) -> Double { cell[key]?.asDouble ?? -1 }
        let tall = cells[6], wide = cells[9]
        XCTAssertEqual(number(tall, "y") + number(tall, "h"), table["tableHeight"]?.asDouble)
        XCTAssertEqual(number(wide, "x"), number(tall, "x") + number(tall, "w") - 1)
        XCTAssertEqual(number(wide, "x") + number(wide, "w"), 720 - 17)
    }

    func testAWideTableScrolls() throws {
        let row = (0..<12).map { ["@type": "pageBlockTableCell", "text": plain("incomprehensibility\($0)"), "colspan": 1, "rowspan": 1] as [String: Any] }
        let page = TDObject("webPageInstantView", ["blocks": [["@type": "pageBlockTable", "cells": [row], "is_bordered": false]]])
        XCTAssertGreaterThan(try XCTUnwrap(blocks(build(page)).first?["contentWidth"]?.asDouble), 1500)
    }

    func testReaderStackAndMissingPage() async throws {
        let demo = DemoServer()
        demo.log = { _ in }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("instant-\(UUID().uuidString)")
        let account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        demo.installInstantView()
        let reader = InstantView(account: account, strings: Strings(language: "en"), palette: try XCTUnwrap(Palette.builtIn("day")), settings: LocalSettings(url: folder.appendingPathComponent("s.json")))
        var outside: [String] = [], closed = false
        reader.onOpenOutside = { outside.append($0) }
        reader.onClose = { closed = true }
        func settle() async throws { try await Task.sleep(nanoseconds: 200_000_000) }
        reader.open(url: "https://loom.example.org/linux")
        try await settle()
        XCTAssertEqual(reader.current?.title, "Running Loom documents on Linux")
        XCTAssertEqual(reader.current?.site, "loom.example.org")
        let first = try XCTUnwrap(reader.current)
        reader.open(link: "https://loom.example.org/second", from: first, cached: true)
        try await settle()
        XCTAssertEqual(reader.stack.count, 2)
        // A page Telegram has not got opens outside and leaves the stack as it was.
        reader.open(url: "https://nothing.example.org", fallback: "https://other.example.org")
        try await settle()
        XCTAssertEqual(reader.stack.count, 2)
        XCTAssertEqual(outside, ["https://other.example.org"])
        reader.back()
        XCTAssertTrue(reader.current === first)
        reader.closed()
        reader.open(url: "https://nothing.example.org")
        try await settle()
        XCTAssertTrue(closed)
        XCTAssertTrue(demo.server.requests("getWebPageInstantView").allSatisfy { !$0.bool("only_local") })
    }

    func testPreviewButton() {
        XCTAssertEqual(ChatHistoryLibrary.previewAction(TDObject("linkPreview", ["instant_view_version": 2]))?.instant, true)
        XCTAssertEqual(ChatHistoryLibrary.previewAction(TDObject("linkPreview", ["type": ["@type": "linkPreviewTypeUser"]]))?.key, "Chat.Message.SendMessage")
        XCTAssertNil(ChatHistoryLibrary.previewAction(TDObject("linkPreview", ["type": ["@type": "linkPreviewTypeArticle"]])))
    }
}

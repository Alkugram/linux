@testable import AlkuCore
import Foundation
import TDClient
import XCTest

final class TextStyleTests: XCTestCase {
    func text(_ string: String, _ runs: (TextStyle, Range<Int>)...) -> FormattedText { FormattedText(string, runs: runs.map { TextRun($0.0, $0.1) }) }

    func testEveryStyleSurvivesTDLib() {
        let styles: [TextStyle] = [.bold, .italic, .underline, .strikethrough, .spoiler, .code, .pre(""), .pre("swift"), .quote(collapsed: false), .quote(collapsed: true),
                                   .link("https://a.b"), .mention(7), .date(1_700_000_000, .init()), .date(5, .init(relative: true)), .date(5, .init(time: .short, date: .long, weekday: true)), .customEmoji(9)]
        for style in styles {
            let content = text("x", (style, 0..<1))
            XCTAssertEqual(content.runs, [TextRun(style, 0..<1)])
            XCTAssertEqual(TDSchema.shared?.problems(TDObject("sendMessage", ["chat_id": 1, "input_message_content": ["@type": "inputMessageText", "text": content.td] as [String: Any]])) ?? [], [])
        }
        // What TDLib finds by itself is not the user's formatting.
        XCTAssertTrue(FormattedText("#a", entities: [TDObject("textEntity", ["offset": 0, "length": 2, "type": ["@type": "textEntityTypeHashtag"]])]).formatted.entities.isEmpty)
    }

    func testRunsJoinAndNest() {
        let content = text("abcdef", (.bold, 2..<4), (.italic, 3..<5), (.bold, 0..<2), (.bold, 5..<9), (.link("a"), 0..<6))
        XCTAssertEqual(content.runs, [TextRun(.link("a"), 0..<6), TextRun(.bold, 0..<4), TextRun(.italic, 3..<5), TextRun(.bold, 5..<6)])
        XCTAssertEqual(text("⭐⭐", (.customEmoji(1), 0..<1), (.customEmoji(1), 1..<2)).runs.count, 2)
    }

    func testToggling() {
        let hello = FormattedText("👋🏽 hello")
        let bold = hello.toggled(.bold, in: 5..<10)
        XCTAssertEqual(bold.text.runs, [TextRun(.bold, 5..<10)])
        XCTAssertEqual(bold.selection, 5..<10)
        // Part of it has it: all of it gets it. All of it has it: it goes, from the selection only.
        XCTAssertEqual(bold.text.toggled(.bold, in: 0..<7).text.runs, [TextRun(.bold, 0..<10)])
        XCTAssertEqual(bold.text.toggled(.bold, in: 6..<8).text.runs, [TextRun(.bold, 5..<6), TextRun(.bold, 8..<10)])
        XCTAssertTrue(hello.toggled(.bold, in: 3..<3).text.runs.isEmpty)
        // An emoji without the style does not count, unless it is all there is.
        let emoji = text("a⭐b", (.customEmoji(1), 1..<2), (.bold, 0..<1), (.bold, 2..<3))
        XCTAssertTrue(emoji.has(.bold, in: 0..<3))
        XCTAssertFalse(emoji.has(.bold, in: 1..<2))
    }

    func testAQuoteTakesWholeLines() {
        let quote = FormattedText("one two three").toggled(.quote(collapsed: false), in: 4..<7)
        XCTAssertEqual(quote.text.text, "one \ntwo\n three")
        XCTAssertEqual(quote.selection, 5..<8)
        XCTAssertEqual(quote.text.runs, [TextRun(.quote(collapsed: false), 5..<8)])
        XCTAssertEqual(quote.text.collapsing(true, in: 6..<6).runs, [TextRun(.quote(collapsed: true), 5..<8)])
        XCTAssertTrue(quote.text.toggled(.quote(collapsed: false), in: 6..<7).text.runs.isEmpty, "a quote goes as a whole")
        XCTAssertEqual(FormattedText("a\nb").toggled(.quote(collapsed: false), in: 2..<3).text.text, "a\nb")
    }

    func testLinksDatesAndClearing() {
        let bold = text("see the docs now", (.bold, 0..<16), (.quote(collapsed: false), 0..<16))
        let link = bold.linked("https://a.b", title: "manual", in: 8..<12)
        XCTAssertEqual(link.text.text, "see the manual now")
        XCTAssertEqual(link.selection, 8..<14)
        XCTAssertEqual(link.text.runs, [TextRun(.quote(collapsed: false), 0..<18), TextRun(.bold, 0..<8), TextRun(.link("https://a.b"), 8..<14), TextRun(.bold, 14..<18)])
        XCTAssertTrue(link.text.linked("", title: "manual", in: 8..<14).text.run(.link, touching: 8..<14) == nil)
        let date = FormattedText("at noon").dated(99, .init(), in: 3..<7)
        XCTAssertEqual(date.text.runs, [TextRun(.date(99, .init()), 3..<7)])
        XCTAssertEqual(date.text.dated(100, .init(), in: 3..<7).text.runs, [TextRun(.date(100, .init()), 3..<7)])
        let mixed = text("ab⭐cd", (.bold, 0..<2), (.italic, 1..<5), (.customEmoji(1), 2..<3))
        XCTAssertEqual(mixed.cleared(in: 4..<5).runs, [TextRun(.bold, 0..<2), TextRun(.customEmoji(1), 2..<3)])
    }

    func testMarkdown() {
        func read(_ string: String) -> (String, [TextRun]) { let result = FormattedText(string).readingMarkdown; return (result.text, result.runs) }
        func expect(_ string: String, _ plain: String, _ runs: (TextStyle, Range<Int>)..., line: UInt = #line) {
            let got = read(string)
            XCTAssertEqual(got.0, plain, line: line)
            XCTAssertEqual(got.1, runs.map { TextRun($0.0, $0.1) }, line: line)
        }
        expect("**bold** and __it__", "bold and it", (.bold, 0..<4), (.italic, 9..<11))
        expect("🎉 ~~no~~, ||yes||!", "🎉 no, yes!", (.strikethrough, 3..<5), (.spoiler, 7..<10))
        expect("use `a**b**` now", "use a**b** now", (.code, 4..<10))
        expect("2**3**4", "2**3**4")
        expect("** no **", " no ", (.bold, 0..<4))
        expect("**a\nb**", "**a\nb**")
        expect("**open", "**open")
        expect("snake__case__name", "snake__case__name")
        expect("```swift\nlet a = 1\n```", "let a = 1", (.pre("swift"), 0..<9))
        expect("run:\n```\nls\n```\ndone", "run:\nls\ndone", (.pre(""), 5..<7))
        expect("```one line```", "one line", (.pre(""), 0..<8))
        expect("```swift```", "swift", (.pre(""), 0..<5))
        expect("```never closed", "```never closed")
        expect("````\na ``` b\n````", "a ``` b", (.pre(""), 0..<7))
        // A formatted part is taken as it is.
        XCTAssertEqual(text("**a**", (.link("x"), 0..<5)).readingMarkdown.text, "**a**")
        XCTAssertEqual(text("**a** b", (.bold, 6..<7)).readingMarkdown.runs, [TextRun(.bold, 0..<1), TextRun(.bold, 2..<3)])
    }

    func testBlocksAreWrittenOutForEditing() {
        let code = text("see\nlet a = 1\nok", (.pre("swift"), 4..<13), (.bold, 0..<3))
        let written = code.writingBlocks
        XCTAssertEqual(written.text, "see\n```swift\nlet a = 1\n```\nok")
        XCTAssertEqual(written.runs, [TextRun(.bold, 0..<3)])
        XCTAssertEqual(written.readingMarkdown, code)
        let ticks = text("a ``` b", (.pre(""), 0..<7))
        XCTAssertEqual(ticks.writingBlocks.readingMarkdown, ticks)
        XCTAssertEqual(text("x", (.bold, 0..<1)).writingBlocks.text, "x")
    }

    func testMarkdownOnAHostileTextIsQuick() {
        let start = Date()
        for unit in ["**a ", "`", "```", "||x", "__ __"] { _ = FormattedText(String(repeating: unit, count: 16_000 / unit.count)).readingMarkdown }
        XCTAssertLessThan(Date().timeIntervalSince(start), 20)
    }

    func testDraftsKeepTheWholeReply() throws {
        let quote = SendOptions.Quote(text("ab cd", (.bold, 0..<4), (.link("x"), 3..<5)), 3..<5)
        XCTAssertEqual(quote.entities.count, 1, "a quote keeps no links")
        let draft = ChatDraft(text("hi", (.italic, 0..<2)), reply: .message(5, chat: 9, quote: quote))
        let td = TDObject(try XCTUnwrap(draft.td()))
        XCTAssertEqual(ChatDraft(td), draft)
        XCTAssertNotEqual(ChatDraft(td), ChatDraft(draft.content, replyTo: 5))
        XCTAssertEqual(TDSchema.shared?.problems(TDObject("setChatDraftMessage", ["chat_id": 1, "draft_message": td.fields])) ?? [], [])
    }

    func testEditRequests() {
        var edit = MessageEdit(text("hi", (.bold, 0..<2)))
        edit.linkPreview = .init(disabled: true)
        var requests = [edit.request(1, 2)]
        XCTAssertEqual(requests[0].type, "editMessageText")
        XCTAssertEqual(requests[0].object("input_message_content")?.object("link_preview_options")?.bool("is_disabled"), true)
        edit.caption = true
        edit.captionAbove = true
        requests.append(edit.request(1, 2))
        XCTAssertEqual(requests[1].bool("show_caption_above_media"), true)
        edit.media = ["@type": "inputMessagePhoto", "photo": ["@type": "inputPhoto", "photo": ["@type": "inputFileLocal", "path": "/a.jpg"] as [String: Any]] as [String: Any]]
        requests.append(edit.request(1, 2))
        XCTAssertEqual(requests[2].type, "editMessageMedia")
        XCTAssertEqual(requests[2].object("input_message_content")?.object("caption")?.string("text"), "hi")
        for request in requests { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], []) }
    }
}

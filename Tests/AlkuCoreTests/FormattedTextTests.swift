@testable import AlkuCore
import Foundation
import TDClient
import XCTest

final class FormattedTextTests: XCTestCase {
    func bold(_ offset: Int, _ length: Int) -> TDObject { TDObject("textEntity", ["offset": offset, "length": length, "type": ["@type": "textEntityTypeBold"]]) }
    func spans(_ text: FormattedText) -> [String] {
        text.entities.map { let units = Array(text.text.utf16), a = Int($0.int("offset")!), n = Int($0.int("length")!); return String(decoding: units[a..<a + n], as: UTF16.self) }
    }

    func testEditingMovesEntities() {
        let text = FormattedText("one two three", entities: [bold(4, 3)])
        XCTAssertEqual(spans(text.edited(to: "zero one two three")), ["two"], "typed before")
        XCTAssertEqual(spans(text.edited(to: "one two three four")), ["two"], "typed after")
        XCTAssertEqual(spans(text.edited(to: "one twoo three")), ["two"], "typed at its end")
        XCTAssertEqual(spans(text.edited(to: "one t-wo three")), ["t-wo"], "typed inside")
        XCTAssertEqual(spans(text.edited(to: "one t three")), ["t"], "its end deleted")
        XCTAssertEqual(spans(text.edited(to: "one  three")), [], "deleted")
        XCTAssertEqual(spans(text.edited(to: "")), [])
        XCTAssertEqual(spans(FormattedText("😀 two", entities: [bold(3, 3)]).edited(to: "😀😀 two")), ["two"], "UTF-16 units")
    }

    func testSliceTrimAndJoin() {
        let text = FormattedText("  ab cd\n", entities: [bold(0, 4), bold(5, 3)])
        XCTAssertEqual(text.trimmed.text, "ab cd")
        XCTAssertEqual(spans(text.trimmed), ["ab", "cd"])
        XCTAssertEqual(spans(FormattedText("x") + text.trimmed), ["ab", "cd"])
        XCTAssertTrue(FormattedText(" \n ").trimmed.isEmpty)
    }

    func testLongTextGoesInParts() {
        let word = String(repeating: "a", count: 9)
        let text = FormattedText(Array(repeating: word, count: 100).joined(separator: " "), entities: [bold(0, 999)])
        let parts = text.parts(limit: 64)
        XCTAssertTrue(parts.allSatisfy { $0.length <= 64 && !$0.text.hasPrefix(" ") && $0.text.hasSuffix(word) && spans($0) == [$0.text] })
        XCTAssertEqual(parts.map(\.text).joined(separator: " "), text.text)
        XCTAssertEqual(FormattedText(String(repeating: "😀", count: 5)).parts(limit: 3).map(\.text), ["😀", "😀", "😀", "😀", "😀"])
        XCTAssertEqual(FormattedText("aaaa\nbb cc").parts(limit: 8).map(\.text), ["aaaa", "bb cc"])
        XCTAssertEqual(FormattedText("  ").parts(limit: 8), [])
    }
}

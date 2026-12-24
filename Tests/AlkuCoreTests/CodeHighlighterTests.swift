@testable import AlkuCore
import Foundation
import XCTest

final class CodeHighlighterTests: XCTestCase {
    private func parts(_ code: String, _ language: String) -> [String] {
        let units = Array(code.utf16)
        return (CodeHighlighter.spans(code, language: language) ?? []).map { "\($0.kind):" + String(decoding: units[$0.start..<$0.end], as: UTF16.self) }
    }

    func testSwift() {
        XCTAssertEqual(parts("let a = \"x\" // hi", "swift"), ["keyword:let", "operator:=", "string:\"x\"", "comment:// hi"])
        XCTAssertEqual(parts("func go(_ n: Int) -> Bool { n > 0x1F }", "Swift").filter { !$0.hasPrefix("punct") },
                       ["keyword:func", "function:go", "className:Int", "operator:->", "className:Bool", "operator:>", "number:0x1F"])
        XCTAssertEqual(parts("/* a /* b */ c */ x", "swift"), ["comment:/* a /* b */ c */"])
        XCTAssertEqual(parts("\"\"\"\na \"b\"\n\"\"\"\nnil", "swift"), ["string:\"\"\"\na \"b\"\n\"\"\"", "boolean:nil"])
    }

    func testOthers() {
        XCTAssertEqual(parts("def f(x): return None # no", "py"), ["keyword:def", "function:f", "punctuation:(", "punctuation:):", "keyword:return", "boolean:None", "comment:# no"])
        XCTAssertEqual(parts("{\"a\": [1, true]}", "json"), ["punctuation:{", "property:\"a\"", "punctuation::", "punctuation:[", "number:1", "punctuation:,", "boolean:true", "punctuation:]}"])
        XCTAssertEqual(parts("x = a / b; y = /[/]+/g.test(s)", "js").filter { $0.hasPrefix("string") }, ["string:/[/]+/g"])
        XCTAssertEqual(parts("<b id=\"x\">&lt;</b>", "html"), ["punctuation:<", "tag:b", "attributeName:id", "punctuation:=", "attributeValue:\"x\"", "punctuation:>", "operator:&lt;",
                                                             "punctuation:</", "tag:b", "punctuation:>"])
        XCTAssertEqual(parts("select A from b", "SQL"), ["keyword:select", "keyword:from"])
        XCTAssertEqual(parts("+a\n-b\n c", "diff"), ["inserted:+a", "deleted:-b"])
        XCTAssertEqual(parts("name: loom # x\non: true", "yml"), ["property:name", "punctuation::", "comment:# x", "property:on", "punctuation::", "boolean:true"])
        XCTAssertEqual(parts("fn a<'b>() -> char { 'c' }", "rust").filter { !$0.hasPrefix("punct") && !$0.hasPrefix("oper") }, ["keyword:fn", "function:a", "symbol:'b", "builtin:char", "string:'c'"])
        XCTAssertEqual(parts(".a { color: #fff; }", "css"), ["constant:.a", "punctuation:{", "property:color", "punctuation::", "number:#fff", "punctuation:;", "punctuation:}"])
    }

    func testWhatIsNotColored() {
        XCTAssertNil(CodeHighlighter.spans("a", language: "klingon"))
        XCTAssertNil(CodeHighlighter.spans("a", language: String(repeating: "s", count: 10_000)))
        XCTAssertNil(CodeHighlighter.spans(String(repeating: "a", count: CodeHighlighter.maximumBytes + 1), language: "c"))
        XCTAssertEqual(CodeHighlighter.spans("", language: "c"), [])
    }

    /// Texts made to be slow or to break the scanner, in every language: always in order, inside the text, and quick.
    func testHostileTexts() {
        let size = CodeHighlighter.maximumBytes / 4
        let seeds = ["\"", "'", "\"\\", "\\", "/*", "/", "/[", "<", "<a ", "<a b='", "<!--", "&", "${", "$", "((((", "'a", "\"\\\n", "#include <", "`${`", "\"\"\"", "-", "@", "1e+", "a-", "\u{1F600}\\\"", "\u{0}", "\r\n:", "{-", "x:"]
        let languages = Array(CodeHighlighter.grammars.keys) + ["html", "xml", "css", "diff", "yaml", "ini", "docker", "makefile"]
        var slowest = (0.0, "")
        for language in languages {
            for seed in seeds {
                let code = String(repeating: seed, count: size / seed.utf8.count), started = Date()
                let spans = CodeHighlighter.spans(code, language: language)
                let took = Date().timeIntervalSince(started)
                if took > slowest.0 { slowest = (took, "\(language) \(seed)") }
                XCTAssertNotNil(spans)
                var end = 0
                for span in spans ?? [] {
                    XCTAssertGreaterThanOrEqual(span.start, end)
                    XCTAssertGreaterThan(span.end, span.start)
                    end = span.end
                }
                XCTAssertLessThanOrEqual(end, code.utf16.count, "\(language) \(seed)")
                XCTAssertLessThanOrEqual(spans?.count ?? 0, CodeHighlighter.maximumSpans)
            }
        }
        // Generous: tests run without optimization on a busy machine. A scanner that goes back would need minutes.
        XCTAssertLessThan(slowest.0, 5, slowest.1)
    }
}

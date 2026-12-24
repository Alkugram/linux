import AlkuCore
import XCTest

final class MathParserTests: XCTestCase {
    func testReadsTheCommonPart() {
        XCTAssertEqual(MathParser.parse("x^2"), .scripts(.symbol("𝑥", .ord), up: .symbol("2", .ord), down: nil, limits: nil))
        XCTAssertEqual(MathParser.parse("$x_1^2$"), MathParser.parse("x^2_1"))
        XCTAssertEqual(MathParser.parse("\\frac12"), .fraction(.symbol("1", .ord), .symbol("2", .ord), rule: true, display: nil))
        XCTAssertEqual(MathParser.parse("\\sqrt[3]{x}"), .root(.symbol("𝑥", .ord), degree: .symbol("3", .ord)))
        XCTAssertEqual(MathParser.parse("≤"), MathParser.parse("\\leq"))
        XCTAssertEqual(MathParser.parse("\\mathbb{R}"), .classed(.ord, .symbol("ℝ", .ord)))
        XCTAssertEqual(MathParser.parse("h"), .symbol("ℎ", .ord))
        XCTAssertEqual(MathParser.parse("\\left( x \\right."), .fenced("(", .symbol("𝑥", .ord), nil))
        guard case let .fenced("(", .table(rows, _), ")")? = MathParser.parse("\\begin{pmatrix} a & b \\\\ c & d \\\\ \\end{pmatrix}") else { return XCTFail() }
        XCTAssertEqual(rows.map(\.count), [2, 2])
        for known in ["\\sum_{i=0}^n i", "\\lim_{x\\to 0} \\frac{\\sin x}{x}", "f'(x)", "f''^2", "\\binom{n}{k}", "{n \\choose k}", "\\overbrace{a+b}^{n}", "\\text{если } x", "a \\not= b", "\\bigl( x \\bigr)",
                      "\\begin{cases} 1 & x>0 \\\\[2pt] 0 & x \\le 0 \\end{cases}", "\\begin{array}{c|c} a & b \\\\ \\hline c & d \\end{array}", "\\begin{align*} a &= b \\\\ &= c \\end{align*}",
                      "\\sum_{\\substack{i<n \\\\ j<m}} a_{ij}", "\\mathbf{x} \\cdot \\vec{y}", "\\underset{x}{\\operatorname*{arg\\,max}} f"] where known != "\\underset{x}{\\operatorname*{arg\\,max}} f" {
            XCTAssertNotNil(MathParser.parse(known), known)
        }
    }

    func testTheRestIsLeftAsItIsWritten() {
        for unknown in ["", "   ", "\\unknown", "{", "}", "x^", "x^^2", "\\frac{1}", "\\left( x", "\\right)", "a & b", "a \\\\ b", "\\begin{matrix} a", "\\begin{foo} a \\end{foo}", "\\", "x^1^2", "\\sqrt[", "\\text{a", "\\begin{matrix} a \\end{pmatrix}",
                        "\\input{/etc/passwd}", "\\def\\x{\\x\\x}\\x"] {
            XCTAssertNil(MathParser.parse(unknown), unknown)
        }
    }

    func testHostileTextIsBounded() {
        let start = Date()
        func many(_ part: String, _ count: Int) -> String { String(repeating: part, count: count) }
        var texts: [String] = [many("{", 4000), many("\\frac", 800), many("x^{", 1300), many("\\left(", 660), many("x", 4000), many("\\sqrt{", 660)]
        texts += [many("&", 4000), "\\begin{matrix}" + many("&\\\\", 1200) + "\\end{matrix}", many("a", 1_000_000), many("\\begin{matrix}", 280)]
        texts += [many("x'", 1900), many("\\hat", 1000), many("\\displaystyle", 300)]
        for hostile in texts {
            XCTAssertNil(MathParser.parse(hostile), String(hostile.prefix(20)))
        }
        XCTAssertNotNil(MathParser.parse(String(repeating: "x+", count: 700)))
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }
}

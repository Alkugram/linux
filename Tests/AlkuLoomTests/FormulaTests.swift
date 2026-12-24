@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import TDClient
import XCTest

final class FormulaTests: XCTestCase {
    func testLaysOutByTeXsRules() throws {
        let x = try XCTUnwrap(MathFormula.make("x", size: 13, display: false))
        let square = try XCTUnwrap(MathFormula.make("x^2", size: 13, display: false))
        XCTAssertGreaterThan(square.width, x.width)
        XCTAssertGreaterThan(square.ascent, x.ascent)
        XCTAssertGreaterThan(try XCTUnwrap(MathFormula.make("x_2", size: 13, display: false)).descent, x.descent)
        // A formula of its own is taller: its sum has the bounds over and under.
        let sum = "\\sum_{n=1}^{m} n"
        let line = try XCTUnwrap(MathFormula.make(sum, size: 13, display: false)), alone = try XCTUnwrap(MathFormula.make(sum, size: 13, display: true))
        XCTAssertGreaterThan(alone.ascent + alone.descent, (line.ascent + line.descent) * 1.5)
        // Brackets grow with what they hold, past the font's ready sizes too.
        let rows = Array(repeating: "x", count: 14).joined(separator: " \\\\ ")
        let tall = try XCTUnwrap(MathFormula.make("\\begin{pmatrix}\(rows)\\end{pmatrix}", size: 13, display: true))
        XCTAssertGreaterThan(tall.ascent + tall.descent, 200)
        XCTAssertEqual(tall.ascent, tall.descent, accuracy: 20)
        // Minus as a sign stands closer than minus between two numbers.
        XCTAssertLessThan(try XCTUnwrap(MathFormula.make("-1", size: 13, display: false)).width + x.width, try XCTUnwrap(MathFormula.make("x-1", size: 13, display: false)).width)
        XCTAssertNil(MathFormula.make("\\unknown", size: 13, display: true))
        XCTAssertNotNil(MathFormula.make("\\text{если } x", size: 13, display: true))
    }

    func testFits() throws {
        let long = try XCTUnwrap(MathFormula.make(Array(repeating: "x", count: 40).joined(separator: "+"), size: 13, display: true))
        XCTAssertLessThanOrEqual(long.fitted(300).width, 300)
        XCTAssertLessThan(long.fitted(300).ascent, long.ascent)
        XCTAssertTrue(long.fitted(10_000) === long)
    }

    func testStandsInAText() throws {
        let formatted = RichMessage.formatted(DemoServer.formulas), palette = try XCTUnwrap(Palette.builtIn("day"))
        let pieces = MessageText(palette: palette, incoming: true, font: .systemFont(ofSize: 13), copyLabel: "").pieces(try XCTUnwrap(formatted.string("text")), entities: formatted.objects("entities"))
        XCTAssertEqual(pieces.filter { $0.formula != nil }.count, 8)
        XCTAssertEqual(pieces.filter { $0.formula?.display == true }.count, 4)
        // What is not known stays code; a copy takes what was written.
        XCTAssertTrue(pieces.contains { $0.text == "\\unknown{x}" && $0.formula == nil })
        XCTAssertTrue(pieces.contains { $0.source == "ax^2 + bx + c = 0" })
        let shaped = HostTexts().shape("f", pieces, maxWidth: 400)
        XCTAssertLessThanOrEqual(shaped.size.width, 400)
        XCTAssertGreaterThan(shaped.size.height, 250)
        // The room a formula takes is its width.
        let formula = try XCTUnwrap(MathFormula.make("a+b+c", size: 13, display: false))
        func width(_ with: Bool) -> CGFloat {
            var middle = TextPiece("x", .systemFont(ofSize: 13), .clear)
            if with { middle.formula = formula }
            return HostTexts().shape("w", [TextPiece("ab", .systemFont(ofSize: 13), .clear), middle, TextPiece("cd", .systemFont(ofSize: 13), .clear)], maxWidth: 1000).size.width
        }
        let plain = HostTexts().shape("w", [TextPiece("x", .systemFont(ofSize: 13), .clear)], maxWidth: 1000).size.width
        XCTAssertEqual(width(true) - width(false), formula.width - plain, accuracy: 2.5)
    }

    func testInAnArticle() throws {
        XCTAssertNotNil(MathFormula.make("\\frac{a}{b}", size: 17, display: true)?.image(color: .clear, scale: 2))
    }

    /// Nothing people write makes it slow.
    func testHostileTextIsQuick() {
        let start = Date()
        let powers: String = Array(repeating: "x^2", count: 700).joined()
        let fractions: String = Array(repeating: "\\frac{1}{x}", count: 300).joined()
        let deep: String = String(repeating: "\\frac{", count: 20) + "x" + String(repeating: "}{2}", count: 20)
        let table: String = "\\begin{matrix}" + Array(repeating: "a & b & c", count: 200).joined(separator: "\\\\") + "\\end{matrix}"
        let roots: String = String(repeating: "\\sqrt{", count: 22) + "x" + String(repeating: "}", count: 22)
        let sources: [String] = [powers, fractions, deep, table, roots]
        for source in sources {
            _ = MathFormula.make(source, size: 13, display: true)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }
}

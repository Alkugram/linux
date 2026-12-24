import TDClient

extension DemoServer {
    /// What formulas look like: some in a line of words, some alone, one that is not known.
    public static let formulas: TDObject = {
        func plain(_ s: String) -> [String: Any] { ["@type": "richTextPlain", "text": s] }
        func math(_ s: String) -> [String: Any] { ["@type": "richTextMathematicalExpression", "expression": s] }
        func block(_ s: String) -> [String: Any] { ["@type": "pageBlockMathematicalExpression", "expression": s] }
        func paragraph(_ parts: [[String: Any]]) -> [String: Any] { ["@type": "pageBlockParagraph", "text": ["@type": "richTexts", "texts": parts] as [String: Any]] }
        return TDObject("richMessage", ["is_rtl": false, "is_full": true, "blocks": [
            paragraph([plain("The roots of "), math("ax^2 + bx + c = 0"), plain(" for "), math("a \\neq 0"), plain(" are")]),
            block("x_{1,2} = \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}"),
            block("\\sum_{n=1}^{\\infty} \\frac{1}{n^2} = \\frac{\\pi^2}{6}, \\qquad \\int_0^{\\infty} e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}"),
            block("A = \\begin{pmatrix} \\alpha & \\beta \\\\ \\gamma & \\delta \\end{pmatrix}, \\quad |x| = \\begin{cases} x & \\text{если } x \\ge 0 \\\\ -x & \\text{иначе} \\end{cases}"),
            block("\\begin{aligned} \\nabla \\cdot \\vec{E} &= \\frac{\\rho}{\\varepsilon_0} \\\\ \\hat{H}\\psi &= i\\hbar\\,\\partial_t \\psi \\end{aligned}"),
            paragraph([plain("In a line "), math("\\frac{1}{1+\\frac{1}{x}}"), plain(" and "), math("\\sqrt[3]{\\mathbb{R}^n}"), plain(", not known: "), math("\\unknown{x}")]),
        ] as [[String: Any]]])
    }()

    /// A recipe with a heading, a list, a quote, a table and code; not `full`: its first two blocks.
    public static func richMessage(full: Bool) -> TDObject {
        func plain(_ s: String) -> [String: Any] { ["@type": "richTextPlain", "text": s] }
        func paragraph(_ parts: [[String: Any]]) -> [String: Any] { ["@type": "pageBlockParagraph", "text": ["@type": "richTexts", "texts": parts] as [String: Any]] }
        func item(_ label: String, _ s: String, check: Bool? = nil) -> [String: Any] {
            ["@type": "pageBlockListItem", "label": label, "has_checkbox": check != nil, "is_checked": check ?? false, "blocks": [paragraph([plain(s)])]]
        }
        func cell(_ s: String, header: Bool = false) -> [String: Any] { ["@type": "pageBlockTableCell", "text": plain(s), "is_header": header, "colspan": 1, "rowspan": 1] }
        let blocks: [[String: Any]] = [
            ["@type": "pageBlockSectionHeading", "size": 1, "text": plain("Rye bread")],
            paragraph([plain("Made from "), ["@type": "richTextBold", "text": plain("wholemeal rye")], plain(", see "),
                       ["@type": "richTextUrl", "url": "https://loom.example.org/rye", "text": plain("the full recipe"), "is_cached": false], plain(".")]),
            ["@type": "pageBlockList", "items": [item("", "500 g rye flour", check: true), item("", "400 ml warm water", check: false)]],
            ["@type": "pageBlockList", "items": [item("1.", "Mix and leave overnight"), item("2.", "Bake at 230°")]],
            ["@type": "pageBlockBlockQuote", "blocks": [paragraph([plain("Never cut it hot.")])], "credit": plain("Grandmother")],
            ["@type": "pageBlockTable", "caption": plain("Times"), "cells": [[cell("Step", header: true), cell("Hours", header: true)], [cell("Rise"), cell("12")], [cell("Bake"), cell("1")]]],
            ["@type": "pageBlockPreformatted", "language": "sh", "text": plain("timer 12h && oven 230")],
        ]
        return TDObject("richMessage", ["blocks": full ? blocks : Array(blocks.prefix(2)), "is_rtl": false, "is_full": full])
    }
}

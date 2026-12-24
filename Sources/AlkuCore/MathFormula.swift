import Foundation

/// How a symbol stands beside its neighbours (TeX's atom types).
public enum MathClass: Int, Sendable { case ord, op, bin, rel, open, close, punct, inner }

/// A formula, read from TeX.
public indirect enum MathNode: Equatable, Sendable {
    case symbol(Unicode.Scalar, MathClass)
    /// ∑, ∫ and the like, larger in a formula of its own; `limits`: its bounds then stand over and under it.
    case big(Unicode.Scalar, limits: Bool)
    /// sin, lim, max: upright, spaced as an operator.
    case word(String, limits: Bool)
    case text(String)
    case list([MathNode])
    case fraction(MathNode, MathNode, rule: Bool, display: Bool?)
    case root(MathNode, degree: MathNode?)
    case scripts(MathNode, up: MathNode?, down: MathNode?, limits: Bool?)
    /// Brackets as tall as what is between them; nil: none on that side.
    case fenced(Unicode.Scalar?, MathNode, Unicode.Scalar?)
    case bar(Unicode.Scalar)
    /// A bracket of a given height, in ems.
    case sized(Unicode.Scalar, Double, MathClass)
    case table([[MathNode]], MathTable)
    case accent(Unicode.Scalar, MathNode, wide: Bool)
    case line(MathNode, over: Bool)
    case brace(MathNode, over: Bool)
    case box(MathNode)
    /// A space in ems.
    case space(Double)
    case style(MathStyle, MathNode)
    case classed(MathClass, MathNode)
}

public enum MathStyle: Int, Sendable { case display, text, script, small }

public struct MathTable: Equatable, Sendable {
    public enum Side: Sendable { case left, center, right }
    /// The columns' sides; the last one serves the columns after it.
    public var sides: [Side] = [.center]
    /// The room between two columns, in ems.
    public var gap = 1.0
    /// aligned: pairs of columns touch, right then left.
    public var paired = false
    /// Its cells are formulas of their own (aligned), or small (substack).
    public var style: MathStyle = .text
    /// After which columns a line stands ("c|c").
    public var lines: Set<Int> = []
}

/// Reads the part of TeX's mathematics that people write in messages. What it does not know makes the whole formula nil: it is
/// then shown as it was written. The work is bounded: the text's length, its depth and the count of its parts have limits.
public struct MathParser {
    public static let longest = 4000, deepest = 24, most = 1500

    public static func parse(_ source: String) -> MathNode? {
        guard source.utf8.count <= longest else { return nil }
        var parser = MathParser(source)
        guard let node = try? parser.list(until: .end), parser.at == parser.input.count else { return nil }
        if case let .list(items) = node, items.isEmpty { return nil }
        return node
    }

    private struct Unknown: Error {}
    private enum End: Equatable { case end, brace, bracket, right, cell(String) }

    private let input: [Unicode.Scalar]
    private var at = 0, depth = 0, count = 0
    /// \mathbf and its kin.
    private var font: MathLetters = .normal

    private init(_ source: String) {
        var text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in [("$$", "$$"), ("\\[", "\\]"), ("\\(", "\\)"), ("$", "$")] where text.count > open.count + close.count && text.hasPrefix(open) && text.hasSuffix(close) {
            text = String(text.dropFirst(open.count).dropLast(close.count))
            break
        }
        input = Array(text.unicodeScalars)
    }

    private var next: Unicode.Scalar? { at < input.count ? input[at] : nil }

    private mutating func blanks() {
        while let c = next {
            if c.properties.isWhitespace { at += 1 } else if c == "%" { while let c = next, c != "\n" { at += 1 } } else { return }
        }
    }

    /// After a backslash: letters, or one other character.
    private mutating func command() throws -> String {
        guard let first = next else { throw Unknown() }
        at += 1
        guard first.isASCIILetter else { return String(first) }
        var name = String(first)
        while let c = next, c.isASCIILetter { name.unicodeScalars.append(c); at += 1 }
        return name
    }

    private func peekCommand() -> String? {
        guard next == "\\" else { return nil }
        var copy = self
        copy.at += 1
        return try? copy.command()
    }

    private mutating func add(_ node: MathNode, to items: inout [MathNode]) throws {
        count += 1
        if count > Self.most { throw Unknown() }
        items.append(node)
    }

    private mutating func list(until end: End) throws -> MathNode {
        depth += 1
        defer { depth -= 1 }
        if depth > Self.deepest { throw Unknown() }
        var items: [MathNode] = []
        while true {
            blanks()
            guard let c = next else {
                if end == .end { break }
                throw Unknown()
            }
            if c == "}" { if end == .brace { break }; throw Unknown() }
            if c == "]", end == .bracket { break }
            if c == "&" { if case .cell = end { break }; throw Unknown() }
            if let name = peekCommand() {
                if name == "right" { if end == .right { break }; throw Unknown() }
                if name == "\\" || name == "cr" || name == "end" {
                    if case .cell = end { break }
                    throw Unknown() // (lines without an environment too)
                }
                if name == "over" || name == "choose" || name == "atop" {
                    at += 1 + name.count
                    let below = try list(until: end)
                    let made = MathNode.fraction(.list(items), below, rule: name == "over", display: nil)
                    return .list([name == "choose" ? .fenced("(", made, ")") : made])
                }
                if let style = Self.styles[name] {
                    at += 1 + name.count
                    let rest = try list(until: end)
                    try add(.style(style, rest), to: &items)
                    return .list(items)
                }
            }
            if c == "^" || c == "_" || c == "'" { try script(&items); continue }
            if let node = try atom() { try add(node, to: &items) }
        }
        return items.count == 1 ? items[0] : .list(items)
    }

    /// The scripts after the last item; x^a_b and x_b^a are the same.
    private mutating func script(_ items: inout [MathNode]) throws {
        var base = items.popLast() ?? .list([]), limits: Bool?
        if case let .scripts(inner, up, down, own) = base, up == nil, down == nil { base = inner; limits = own }
        var up: MathNode?, down: MathNode?
        while true {
            blanks()
            if next == "'" {
                guard up == nil else { throw Unknown() }
                var primes: [MathNode] = []
                while next == "'" { at += 1; try add(.symbol("′", .ord), to: &primes) }
                blanks()
                if next == "^" { at += 1; try add(argument(), to: &primes) }
                up = .list(primes)
            } else if next == "^" {
                guard up == nil else { throw Unknown() }
                at += 1
                up = try argument()
            } else if next == "_" {
                guard down == nil else { throw Unknown() }
                at += 1
                down = try argument()
            } else { break }
        }
        try add(.scripts(base, up: up, down: down, limits: limits), to: &items)
    }

    /// `{…}`, or the one thing that comes next.
    private mutating func argument() throws -> MathNode {
        blanks()
        guard let c = next else { throw Unknown() }
        if c == "{" { return try group() }
        if ["}", "^", "_", "&"].contains(c) { throw Unknown() }
        depth += 1
        defer { depth -= 1 }
        if depth > Self.deepest { throw Unknown() }
        guard let node = try atom() else { throw Unknown() }
        return node
    }

    private mutating func group() throws -> MathNode {
        at += 1
        let node = try list(until: .brace)
        at += 1
        return node
    }

    /// The characters between braces, as they are.
    private mutating func raw() throws -> String {
        blanks()
        guard next == "{" else { throw Unknown() }
        at += 1
        var level = 1, text = String.UnicodeScalarView()
        while let c = next {
            at += 1
            if c == "\\", let escaped = next, !escaped.isASCIILetter { text.append(escaped); at += 1; continue }
            if c == "\\" { throw Unknown() }
            if c == "{" { level += 1; continue }
            if c == "}" { level -= 1; if level == 0 { return String(text) }; continue }
            if c != "$" { text.append(c == "~" ? " " : c) }
        }
        throw Unknown()
    }

    /// One bracket after \left, \right or \big; nil: ".".
    private mutating func bracket() throws -> Unicode.Scalar? {
        blanks()
        guard let c = next else { throw Unknown() }
        if c == "\\" {
            at += 1
            let name = try command()
            guard let found = Self.brackets[name] else { throw Unknown() }
            return found
        }
        at += 1
        switch c {
        case ".": return nil
        case "<": return "⟨"
        case ">": return "⟩"
        case "(", ")", "[", "]", "|", "/", "‖", "⟨", "⟩", "⌊", "⌋", "⌈", "⌉": return c
        default: throw Unknown()
        }
    }

    private mutating func atom() throws -> MathNode? {
        guard let c = next else { throw Unknown() }
        if c == "{" {
            let outer = font
            defer { font = outer }
            return .classed(.ord, try group())
        }
        at += 1
        if c == "\\" { return try named(command()) }
        switch c {
        case "~": return .space(0.333)
        case "+": return .symbol("+", .bin)
        case "-", "−": return .symbol("−", .bin)
        case "*": return .symbol("∗", .bin)
        case "=", "<", ">", ":": return .symbol(c, .rel)
        case ",", ";": return .symbol(c, .punct)
        case "(", "[": return .symbol(c, .open)
        case ")", "]", "!", "?": return .symbol(c, .close)
        case "#", "$", "^", "_", "&", "}": throw Unknown()
        case "'": return .symbol("′", .ord)
        default:
            if let known = Self.bySign[c] { return known }
            return .symbol(font.letter(c), .ord)
        }
    }

    private mutating func named(_ name: String) throws -> MathNode? {
        if let known = Self.symbols[name] {
            if case let .symbol(c, .ord) = known { return .symbol(font.letter(c), .ord) }
            return known
        }
        if Self.words.contains(name) { return .word(name, limits: false) }
        if let word = Self.limitWords[name] { return .word(word, limits: true) }
        if let space = Self.spaces[name] { return .space(space) }
        if let letters = MathLetters.commands[name] {
            let outer = font
            font = letters
            defer { font = outer }
            return .classed(.ord, try argument())
        }
        if let letters = MathLetters.switches[name] { font = letters; return nil }
        if let accent = Self.accents[name] { return .accent(accent.0, try argument(), wide: accent.1) }
        if let size = Self.sizes[name] { return try bracket().map { .sized($0, size.0, size.1) } }
        switch name {
        case "frac", "cfrac": return .fraction(try argument(), try argument(), rule: true, display: name == "cfrac" ? true : nil)
        case "dfrac", "tfrac": return .fraction(try argument(), try argument(), rule: true, display: name == "dfrac")
        case "binom", "dbinom", "tbinom": return .fenced("(", .fraction(try argument(), try argument(), rule: false, display: name == "binom" ? nil : name == "dbinom"), ")")
        case "sqrt":
            blanks()
            var degree: MathNode?
            if next == "[" { at += 1; degree = try list(until: .bracket); at += 1 }
            return .root(try argument(), degree: degree)
        case "text", "textrm", "mbox", "textnormal", "hbox", "textup": return .text(try raw())
        case "operatorname":
            let limits = next == "*"
            if limits { at += 1 }
            return .word(try raw(), limits: limits)
        case "left":
            let open = try bracket()
            let inner = try list(until: .right)
            at += 6
            return .fenced(open, inner, try bracket())
        case "middle": return try bracket().map { .bar($0) }
        case "overline": return .line(try argument(), over: true)
        case "underline": return .line(try argument(), over: false)
        case "overbrace": return .scripts(.brace(try argument(), over: true), up: nil, down: nil, limits: true)
        case "underbrace": return .scripts(.brace(try argument(), over: false), up: nil, down: nil, limits: true)
        case "boxed", "fbox": return .box(try argument())
        case "overset", "stackrel":
            let over = try argument()
            return .classed(.rel, .scripts(try argument(), up: over, down: nil, limits: true))
        case "underset":
            let under = try argument()
            return .classed(.rel, .scripts(try argument(), up: nil, down: under, limits: true))
        case "mathop": return .classed(.op, try argument())
        case "mathbin": return .classed(.bin, try argument())
        case "mathrel": return .classed(.rel, try argument())
        case "mathord", "mathinner": return .classed(.ord, try argument())
        case "pmod": return .list([.space(0.444), .symbol("(", .open), .word("mod", limits: false), .space(0.333), try argument(), .symbol(")", .close)])
        case "bmod", "mod": return .classed(.bin, .text("mod"))
        case "not":
            guard case let .symbol(c, kind)? = try atom(), let struck = Self.struck[c] else { throw Unknown() }
            return .symbol(struck, kind)
        case "limits", "nolimits", "nonumber", "notag", "displaylimits", "relax": return nil
        case "tag": return .list([.space(2), .text("(" + (try raw()) + ")")])
        case "begin": return try environment(raw())
        case "substack":
            blanks()
            guard next == "{" else { throw Unknown() }
            at += 1
            return try rows(closing: "", MathTable(gap: 0, style: .script))
        default: throw Unknown()
        }
    }

    private mutating func environment(_ name: String) throws -> MathNode {
        let plain = name.hasSuffix("*") ? String(name.dropLast()) : name
        var table = MathTable()
        switch plain {
        case "matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "smallmatrix":
            if plain == "smallmatrix" { table.style = .script; table.gap = 0.5 }
            let body = try rows(closing: name, table)
            switch plain {
            case "pmatrix": return .fenced("(", body, ")")
            case "bmatrix": return .fenced("[", body, "]")
            case "Bmatrix": return .fenced("{", body, "}")
            case "vmatrix": return .fenced("|", body, "|")
            case "Vmatrix": return .fenced("‖", body, "‖")
            default: return body
            }
        case "cases", "rcases":
            table.sides = [.left]
            let body = try rows(closing: name, table)
            return plain == "cases" ? .fenced("{", body, nil) : .fenced(nil, body, "}")
        case "array":
            table.sides = []
            for c in try raw().unicodeScalars {
                switch c {
                case "l": table.sides.append(.left)
                case "c": table.sides.append(.center)
                case "r": table.sides.append(.right)
                case "|": table.lines.insert(table.sides.count)
                case " ": break
                default: throw Unknown()
                }
            }
            guard !table.sides.isEmpty, table.sides.count <= 64 else { throw Unknown() }
            return try rows(closing: name, table)
        case "aligned", "align", "split", "alignedat", "eqnarray":
            if plain == "alignedat" { _ = try raw() }
            table.sides = [.right, .left]
            table.paired = true
            table.gap = 2
            table.style = .display
            return try rows(closing: name, table)
        case "gathered", "gather", "equation", "multline":
            table.style = .display
            return try rows(closing: name, table)
        default: throw Unknown()
        }
    }

    /// The rows up to \end{name}; `closing` empty: up to a brace.
    private mutating func rows(closing name: String, _ table: MathTable) throws -> MathNode {
        depth += 1
        defer { depth -= 1 }
        if depth > Self.deepest { throw Unknown() }
        var rows: [[MathNode]] = [[]]
        while true {
            while peekCommand() == "hline" { at += 6; blanks() }
            let cell: MathNode
            if name.isEmpty {
                // \substack's braces end it: a cell must not swallow them.
                var items: [MathNode] = []
                while true {
                    blanks()
                    guard let c = next else { throw Unknown() }
                    if c == "}" || c == "&" || peekCommand() == "\\" { break }
                    if c == "^" || c == "_" || c == "'" { try script(&items); continue }
                    if let node = try atom() { try add(node, to: &items) }
                }
                cell = .list(items)
            } else { cell = try list(until: .cell(name)) }
            count += 1
            if count > Self.most { throw Unknown() }
            rows[rows.count - 1].append(cell)
            guard let c = next else { throw Unknown() }
            if c == "&" { at += 1; continue }
            if c == "}" { at += 1; break }
            at += 1
            if try command() == "end" {
                guard try raw() == name else { throw Unknown() }
                break
            }
            blanks()
            if next == "[" { while let c = next, c != "]" { at += 1 }; at = min(input.count, at + 1) } // \\[4pt]
            rows.append([])
        }
        // A break after the last row makes no row.
        if rows.count > 1, let last = rows.last, last.allSatisfy({ $0 == .list([]) }) { rows.removeLast() }
        guard rows.contains(where: { !$0.isEmpty }) else { throw Unknown() }
        return .table(rows, table)
    }
}

extension Unicode.Scalar {
    var isASCIILetter: Bool { (65...90).contains(value) || (97...122).contains(value) }
}

/// The alphabets of mathematics, as Unicode has them.
enum MathLetters {
    case normal, roman, bold, boldItalic, italic, script, fraktur, double, sans, mono

    static let commands: [String: MathLetters] = ["mathrm": .roman, "mathbf": .bold, "boldsymbol": .boldItalic, "bm": .boldItalic, "mathit": .italic, "mathcal": .script, "mathscr": .script,
                                                  "mathfrak": .fraktur, "mathbb": .double, "mathsf": .sans, "mathtt": .mono, "mathnormal": .normal, "textbf": .bold, "textit": .italic, "texttt": .mono]
    static let switches: [String: MathLetters] = ["rm": .roman, "bf": .bold, "it": .italic, "cal": .script]

    private static let holes: [UInt32: UInt32] = [
        0x1D455: 0x210E, 0x1D49D: 0x212C, 0x1D4A0: 0x2130, 0x1D4A1: 0x2131, 0x1D4A3: 0x210B, 0x1D4A4: 0x2110, 0x1D4A7: 0x2112, 0x1D4A8: 0x2133, 0x1D4AD: 0x211B, 0x1D4BA: 0x212F, 0x1D4BC: 0x210A,
        0x1D4C4: 0x2134, 0x1D506: 0x212D, 0x1D50B: 0x210C, 0x1D50C: 0x2111, 0x1D515: 0x211C, 0x1D51D: 0x2128, 0x1D53A: 0x2102, 0x1D53F: 0x210D, 0x1D545: 0x2115, 0x1D547: 0x2119, 0x1D548: 0x211A,
        0x1D549: 0x211D, 0x1D551: 0x2124,
    ]

    func letter(_ c: Unicode.Scalar) -> Unicode.Scalar {
        let v = c.value
        var base: UInt32?
        switch v {
        case 65...90, 97...122:
            let start: UInt32?
            switch self {
            case .roman: start = nil
            case .normal, .italic: start = 0x1D434
            case .bold: start = 0x1D400
            case .boldItalic: start = 0x1D468
            case .script: start = 0x1D49C
            case .fraktur: start = 0x1D504
            case .double: start = 0x1D538
            case .sans: start = 0x1D5A0
            case .mono: start = 0x1D670
            }
            base = start.map { v <= 90 ? $0 + v - 65 : $0 + 26 + v - 97 }
        case 48...57:
            switch self {
            case .bold, .boldItalic: base = 0x1D7CE + v - 48
            case .double: base = 0x1D7D8 + v - 48
            case .sans: base = 0x1D7E2 + v - 48
            case .mono: base = 0x1D7F6 + v - 48
            default: break
            }
        case 0x3B1...0x3C9: // α…ω
            switch self {
            case .bold: base = 0x1D6C2 + v - 0x3B1
            case .boldItalic: base = 0x1D736 + v - 0x3B1
            case .roman: break
            default: base = 0x1D6FC + v - 0x3B1
            }
        case 0x391...0x3A9 where self == .bold || self == .boldItalic: base = (self == .bold ? 0x1D6A8 : 0x1D71C) + v - 0x391
        default:
            // ϵ ϑ ϰ ϕ ϱ ϖ
            if let index = [0x3F5, 0x3D1, 0x3F0, 0x3D5, 0x3F1, 0x3D6].firstIndex(of: v), self != .roman { base = (self == .bold ? 0x1D6DC : self == .boldItalic ? 0x1D750 : 0x1D716) + UInt32(index) }
        }
        return base.flatMap { Unicode.Scalar(Self.holes[$0] ?? $0) } ?? c
    }
}

extension MathParser {
    static let styles: [String: MathStyle] = ["displaystyle": .display, "textstyle": .text, "scriptstyle": .script, "scriptscriptstyle": .small]
    static let words: Set<String> = ["sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "coth", "log", "ln", "lg", "exp", "arg", "deg", "dim", "hom", "ker"]
    static let limitWords: [String: String] = ["lim": "lim", "max": "max", "min": "min", "sup": "sup", "inf": "inf", "det": "det", "gcd": "gcd", "Pr": "Pr", "limsup": "lim sup", "liminf": "lim inf"]
    static let spaces: [String: Double] = [",": 1.0 / 6, "thinspace": 1.0 / 6, ":": 4.0 / 18, ">": 4.0 / 18, "medspace": 4.0 / 18, ";": 5.0 / 18, "thickspace": 5.0 / 18, "!": -1.0 / 6, " ": 0.333,
                                           "quad": 1, "qquad": 2, "enspace": 0.5]
    static let accents: [String: (Unicode.Scalar, Bool)] = ["hat": ("\u{302}", false), "widehat": ("\u{302}", true), "tilde": ("\u{303}", false), "widetilde": ("\u{303}", true), "bar": ("\u{304}", false),
                                                           "vec": ("\u{20D7}", false), "overrightarrow": ("\u{20D7}", true), "dot": ("\u{307}", false), "ddot": ("\u{308}", false), "check": ("\u{30C}", false),
                                                           "breve": ("\u{306}", false), "acute": ("\u{301}", false), "grave": ("\u{300}", false), "mathring": ("\u{30A}", false)]
    static let sizes: [String: (Double, MathClass)] = {
        var all: [String: (Double, MathClass)] = [:]
        for (name, size) in [("big", 1.2), ("Big", 1.8), ("bigg", 2.4), ("Bigg", 3.0)] {
            all[name] = (size, .ord); all[name + "l"] = (size, .open); all[name + "r"] = (size, .close); all[name + "m"] = (size, .rel)
        }
        return all
    }()
    static let brackets: [String: Unicode.Scalar] = ["{": "{", "}": "}", "|": "‖", "lbrace": "{", "rbrace": "}", "langle": "⟨", "rangle": "⟩", "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉", "vert": "|", "Vert": "‖",
                                                     "lvert": "|", "rvert": "|", "lVert": "‖", "rVert": "‖", "lbrack": "[", "rbrack": "]", "uparrow": "↑", "downarrow": "↓", "backslash": "\\"]
    static let struck: [Unicode.Scalar: Unicode.Scalar] = ["=": "≠", "∈": "∉", "≡": "≢", "⊂": "⊄", "⊆": "⊈", "∃": "∄", "∼": "≁", "≈": "≉", "<": "≮", ">": "≯", "≤": "≰", "≥": "≱", "∣": "∤", "∥": "∦"]

    static let symbols: [String: MathNode] = {
        var all: [String: MathNode] = [:]
        func add(_ kind: MathClass, _ words: String) {
            let parts = words.split(separator: " ")
            for i in stride(from: 0, to: parts.count - 1, by: 2) { all[String(parts[i])] = .symbol(parts[i + 1].unicodeScalars.first!, kind) }
        }
        add(.ord, "alpha α beta β gamma γ delta δ epsilon ϵ varepsilon ε zeta ζ eta η theta θ vartheta ϑ iota ι kappa κ varkappa ϰ lambda λ mu μ nu ν xi ξ omicron ο pi π varpi ϖ rho ρ varrho ϱ sigma σ varsigma ς tau τ upsilon υ phi ϕ varphi φ chi χ psi ψ omega ω")
        add(.ord, "Gamma Γ Delta Δ Theta Θ Lambda Λ Xi Ξ Pi Π Sigma Σ Upsilon Υ Phi Φ Psi Ψ Omega Ω")
        add(.ord, "infty ∞ partial ∂ nabla ∇ hbar ℏ ell ℓ Re ℜ Im ℑ aleph ℵ beth ℶ wp ℘ emptyset ∅ varnothing ∅ forall ∀ exists ∃ nexists ∄ neg ¬ lnot ¬ top ⊤ bot ⊥ angle ∠ triangle △ square □ blacksquare ■ prime ′ degree ° dagger † clubsuit ♣ diamondsuit ♢ heartsuit ♡ spadesuit ♠ sharp ♯ flat ♭ natural ♮ checkmark ✓ imath ı jmath ȷ backslash \\ # # % % & & _ _ $ $ vert | Vert ‖ | ‖ ldots … dots … cdots ⋯ vdots ⋮ ddots ⋱ dotsc … dotsb ⋯ S § P ¶ complement ∁ therefore ∴ because ∵")
        add(.bin, "pm ± mp ∓ times × div ÷ cdot ⋅ ast ∗ star ⋆ circ ∘ bullet ∙ cap ∩ cup ∪ sqcap ⊓ sqcup ⊔ wedge ∧ land ∧ vee ∨ lor ∨ setminus ∖ oplus ⊕ ominus ⊖ otimes ⊗ oslash ⊘ odot ⊙ uplus ⊎ ltimes ⋉ rtimes ⋊ diamond ⋄ amalg ⨿")
        add(.rel, "leq ≤ le ≤ leqslant ⩽ geq ≥ ge ≥ geqslant ⩾ neq ≠ ne ≠ ll ≪ gg ≫ equiv ≡ approx ≈ sim ∼ simeq ≃ cong ≅ propto ∝ asymp ≍ doteq ≐ triangleq ≜ coloneqq ≔ in ∈ notin ∉ ni ∋ subset ⊂ supset ⊃ subseteq ⊆ supseteq ⊇ subsetneq ⊊ supsetneq ⊋ mid ∣ nmid ∤ parallel ∥ perp ⟂ vdash ⊢ dashv ⊣ models ⊨ vDash ⊨ prec ≺ succ ≻ preceq ⪯ succeq ⪰ lesssim ≲ gtrsim ≳ bowtie ⋈ colon :")
        add(.rel, "to → rightarrow → leftarrow ← gets ← leftrightarrow ↔ Rightarrow ⇒ Leftarrow ⇐ Leftrightarrow ⇔ implies ⟹ impliedby ⟸ iff ⟺ longrightarrow ⟶ longleftarrow ⟵ longleftrightarrow ⟷ Longrightarrow ⟹ Longleftarrow ⟸ Longleftrightarrow ⟺ mapsto ↦ longmapsto ⟼ uparrow ↑ downarrow ↓ updownarrow ↕ Uparrow ⇑ Downarrow ⇓ nearrow ↗ searrow ↘ swarrow ↙ nwarrow ↖ hookrightarrow ↪ hookleftarrow ↩ rightharpoonup ⇀ rightharpoondown ⇁ leftharpoonup ↼ rightleftharpoons ⇌ leadsto ⇝ rightleftarrows ⇄ twoheadrightarrow ↠")
        add(.open, "{ { lbrace { langle ⟨ lfloor ⌊ lceil ⌈ lvert | lVert ‖ lbrack [ ulcorner ⌜")
        add(.close, "} } rbrace } rangle ⟩ rfloor ⌋ rceil ⌉ rvert | rVert ‖ rbrack ] urcorner ⌝")
        for (name, sign) in [("sum", "∑"), ("prod", "∏"), ("coprod", "∐"), ("bigcup", "⋃"), ("bigcap", "⋂"), ("bigvee", "⋁"), ("bigwedge", "⋀"), ("bigoplus", "⨁"), ("bigotimes", "⨂"), ("bigodot", "⨀"), ("bigsqcup", "⨆"), ("biguplus", "⨄")] {
            all[name] = .big(sign.unicodeScalars.first!, limits: true)
        }
        for (name, sign) in [("int", "∫"), ("iint", "∬"), ("iiint", "∭"), ("oint", "∮"), ("oiint", "∯")] { all[name] = .big(sign.unicodeScalars.first!, limits: false) }
        return all
    }()

    /// Signs typed as themselves: "≤" is "\leq".
    static let bySign: [Unicode.Scalar: MathNode] = {
        var all: [Unicode.Scalar: MathNode] = [:]
        for node in symbols.values {
            switch node {
            case let .symbol(c, kind) where kind != .ord && !c.isASCII: all[c] = node
            case let .big(c, _): all[c] = node
            default: break
            }
        }
        return all
    }()
}

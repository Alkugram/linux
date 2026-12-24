import Foundation

/// The colours of a code block: what each part of it is, by the names of the Mac's CodeHighlightXPC (Prism's tokens).
/// A small scanner of our own for the common languages: one pass over the UTF-16 units that never goes back and uses
/// no regular expressions, so its time grows only with the text's length, whatever the text is.
public enum CodeHighlighter {
    public enum Kind: UInt8, CaseIterable, Sendable {
        case comment, punctuation, property, tag, boolean, number, constant, symbol, deleted, attributeName, string,
             builtin, inserted, `operator`, attributeValue, keyword, function, className, variable
    }

    public struct Span: Equatable, Sendable {
        /// In UTF-16 units.
        public let start: Int, end: Int
        public let kind: Kind
    }

    /// CodeHighlightLimits: longer blocks stay in one colour.
    public static let maximumBytes = 64 * 1024
    /// More parts than this and the rest of the block stays in one colour.
    public static let maximumSpans = 4096

    /// The language as its entity names it, when it is known here.
    public static func language(_ name: String?) -> String? {
        guard let name, !name.isEmpty, name.utf8.prefix(65).count <= 64 else { return nil }
        let lower = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let known = aliases[lower] ?? lower
        return markup.contains(known) || lines.contains(known) || known == "css" || grammars[known] != nil ? known : nil
    }

    /// Nil when the language is not known or the text is too long. Spans are in order and do not overlap.
    public static func spans(_ code: String, language name: String) -> [Span]? {
        guard let language = language(name), code.utf8.prefix(maximumBytes + 1).count <= maximumBytes else { return nil }
        var scanner = Scanner(Array(code.utf16))
        if markup.contains(language) { scanner.markup() }
        else if language == "css" { scanner.css() }
        else if language == "diff" { scanner.diff() }
        else if language == "yaml" || language == "ini" || language == "docker" || language == "makefile" { scanner.lines(language) }
        else if let grammar = grammars[language] { scanner.code(grammar) }
        return scanner.spans
    }

    // MARK: - Languages

    struct Grammar: Sendable {
        var keywords: Set<String>
        var constants: Set<String> = ["true", "false", "null"]
        var builtins: Set<String> = []
        /// What begins a comment to the end of the line.
        var line: [String] = ["//"]
        var block: (String, String)? = ("/*", "*/")
        var nested = false
        /// Quotes of strings on one line, and of strings over several.
        var quotes = "\"'"
        var long = ""
        /// Three quotes in a row begin a long string.
        var triple = false
        /// A backslash hides the next character.
        var escapes = true
        /// `'a` alone is a lifetime (Rust), not an open string.
        var ticks = false
        /// Signs that belong to a name in front of it.
        var variable = ""
        var decorator = ""
        var preprocessor = false
        var regex = false
        var foldsCase = false
        /// Names that begin with a capital letter are types.
        var types = true
        /// A name before a colon is a property (JSON's strings too).
        var properties = false
        /// Letters of a name besides letters, digits and _.
        var letters = ""
    }

    private static func words(_ text: String) -> Set<String> { Set(text.split(separator: " ").map(String.init)) }

    static let markup: Set<String> = ["html", "xml"]
    static let lines: Set<String> = ["diff", "yaml", "ini", "docker", "makefile"]

    static let aliases: [String: String] = [
        "objective-c": "objectivec", "objc": "objectivec", "obj-c": "objectivec", "mm": "objectivec", "m": "objectivec", "h": "c",
        "c++": "cpp", "cc": "cpp", "cxx": "cpp", "hpp": "cpp", "arduino": "cpp", "ino": "cpp", "glsl": "cpp", "hlsl": "cpp", "metal": "cpp",
        "cs": "csharp", "c#": "csharp", "dotnet": "csharp", "js": "javascript", "mjs": "javascript", "cjs": "javascript", "jsx": "javascript", "node": "javascript",
        "ts": "typescript", "tsx": "typescript", "json5": "json", "jsonc": "json", "webmanifest": "json", "py": "python", "python3": "python", "gyp": "python",
        "rb": "ruby", "golang": "go", "rs": "rust", "kt": "kotlin", "kts": "kotlin", "sh": "bash", "shell": "bash", "zsh": "bash", "console": "bash",
        "shell-session": "bash", "sh-session": "bash", "fish": "bash", "ps1": "powershell", "pwsh": "powershell", "bat": "batch", "cmd": "batch",
        "pl": "perl", "hs": "haskell", "ex": "elixir", "exs": "elixir", "scss": "css", "less": "css", "sass": "css", "postcss": "css",
        "htm": "html", "xhtml": "html", "svg": "xml", "mathml": "xml", "plist": "xml", "rss": "xml", "atom": "xml", "vue": "html", "svelte": "html",
        "yml": "yaml", "toml": "ini", "properties": "ini", "conf": "ini", "cfg": "ini", "editorconfig": "ini", "systemd": "ini", "desktop": "ini",
        "dockerfile": "docker", "containerfile": "docker", "make": "makefile", "mk": "makefile", "patch": "diff", "gradle": "groovy",
        "mysql": "sql", "postgresql": "sql", "postgres": "sql", "plsql": "sql", "sqlite": "sql", "tsql": "sql", "gd": "gdscript",
    ]

    static let grammars: [String: Grammar] = {
        let cWords = "auto break case char const continue default do double else enum extern float for goto if inline int long register return short signed sizeof static struct switch typedef union unsigned void volatile while bool"
        let cppWords = cWords + " alignas alignof catch class concept consteval constexpr constinit const_cast co_await co_return co_yield decltype delete dynamic_cast explicit export final friend mutable namespace new noexcept operator override private protected public reinterpret_cast requires static_assert static_cast template this throw try typeid typename using virtual wchar_t"
        let jsWords = "as async await break case catch class const continue debugger default delete do else export extends finally for from function get if implements import in instanceof interface let new of package private protected public return set static super switch this throw try typeof var void while with yield"
        var all: [String: Grammar] = [:]
        all["c"] = Grammar(keywords: words(cWords), constants: ["true", "false", "NULL"], preprocessor: true)
        all["cpp"] = Grammar(keywords: words(cppWords), constants: ["true", "false", "nullptr", "NULL"], preprocessor: true)
        all["objectivec"] = Grammar(keywords: words(cWords + " id self super in instancetype nonatomic strong weak copy assign readonly readwrite"),
                                    constants: ["YES", "NO", "nil", "Nil", "NULL", "true", "false"], decorator: "@", preprocessor: true)
        all["swift"] = Grammar(
            keywords: words("actor any as associatedtype async await break case catch class consuming continue convenience default defer deinit didSet do dynamic else enum extension fallthrough fileprivate final for func get guard if import in indirect infix init inout internal is isolated lazy let mutating nonisolated nonmutating open operator optional override package postfix precedencegroup prefix private protocol public repeat required rethrows return self Self set some static struct subscript super switch throw throws try typealias unowned var weak where while willSet"),
            constants: ["true", "false", "nil"], nested: true, quotes: "\"", triple: true, decorator: "@#")
        all["java"] = Grammar(keywords: words("abstract assert boolean break byte case catch char class const continue default do double else enum exports extends final finally float for goto if implements import instanceof int interface long module native new non-sealed open opens package permits private protected provides public record requires return sealed short static strictfp super switch synchronized this throw throws to transient transitive try uses var void volatile while with yield"),
                              triple: true, decorator: "@")
        all["kotlin"] = Grammar(keywords: words("abstract actual annotation as break by catch class companion const constructor continue crossinline data do dynamic else enum expect external final finally for fun get if import in infix init inline inner interface internal is lateinit noinline object open operator out override package private protected public reified return sealed set super suspend tailrec this throw to try typealias val var vararg when where while"),
                                nested: true, triple: true, decorator: "@")
        all["groovy"] = Grammar(keywords: words("abstract as assert boolean break byte case catch char class const continue def default do double else enum extends final finally float for if implements import in instanceof int interface long native new package private protected public return short static super switch synchronized this throw throws trait try void volatile while"),
                                triple: true, decorator: "@")
        all["scala"] = Grammar(keywords: words("abstract case catch class def do else enum export extends final finally for forSome given if implicit import lazy match new object override package private protected return sealed self super then this throw trait try type using val var while with yield"),
                               nested: true, quotes: "\"", triple: true, decorator: "@")
        all["javascript"] = Grammar(keywords: words(jsWords), constants: ["true", "false", "null", "undefined", "NaN", "Infinity"], long: "`", decorator: "@", regex: true, properties: true, letters: "$")
        all["typescript"] = Grammar(keywords: words(jsWords + " abstract any asserts boolean declare enum infer is keyof namespace never number object readonly require satisfies string symbol type unique unknown"),
                                    constants: ["true", "false", "null", "undefined", "NaN", "Infinity"], long: "`", decorator: "@", regex: true, properties: true, letters: "$")
        all["json"] = Grammar(keywords: [], quotes: "\"'", types: false, properties: true)
        all["python"] = Grammar(keywords: words("and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return try while with yield"),
                                constants: ["True", "False", "None"],
                                builtins: words("abs all any ascii bin bool bytearray bytes callable chr classmethod compile complex delattr dict dir divmod enumerate eval exec filter float format frozenset getattr globals hasattr hash help hex id input int isinstance issubclass iter len list locals map max memoryview min next object oct open ord pow print property range repr reversed round self set setattr slice sorted staticmethod str sum super tuple type vars zip"),
                                line: ["#"], block: nil, triple: true, decorator: "@")
        all["ruby"] = Grammar(keywords: words("alias and begin break case class def defined? do each else elsif end ensure extend for if in include module new next not or private protected public raise redo require rescue retry return self super then throw undef unless until when while yield"),
                              constants: ["true", "false", "nil"], line: ["#"], block: nil, variable: "@$", regex: true)
        all["go"] = Grammar(keywords: words("break case chan const continue default defer else fallthrough for func go goto if import interface map package range return select struct switch type var"),
                            constants: ["true", "false", "nil", "iota"],
                            builtins: words("any append bool byte cap clear close comparable complex complex128 complex64 copy delete error float32 float64 imag int int16 int32 int64 int8 len make max min new panic print println real recover rune string uint uint16 uint32 uint64 uint8 uintptr"),
                            long: "`")
        all["rust"] = Grammar(keywords: words("as async await box break const continue crate dyn else enum extern fn for if impl in let loop match mod move mut pub ref return self static struct super trait type union unsafe use where while"),
                              constants: ["true", "false"],
                              builtins: words("bool char f32 f64 i128 i16 i32 i64 i8 isize str u128 u16 u32 u64 u8 usize Self"), nested: true, long: "\"", ticks: true, preprocessor: false)
        all["rust"]?.quotes = "'"
        all["php"] = Grammar(keywords: words("abstract and array as break callable case catch class clone const continue declare default die do echo else elseif empty enddeclare endfor endforeach endif endswitch endwhile enum eval exit extends final finally fn for foreach function global goto if implements include include_once instanceof insteadof interface isset list match namespace new or parent print private protected public readonly require require_once return self static switch throw trait try unset use var while xor yield"),
                             constants: ["true", "false", "null", "TRUE", "FALSE", "NULL"], line: ["//", "#"], quotes: "", long: "\"'`", variable: "$")
        all["csharp"] = Grammar(keywords: words("abstract as async await base bool break byte case catch char checked class const continue decimal default delegate do double dynamic else enum event explicit extern finally fixed float for foreach get global goto if implicit in init int interface internal is let lock long nameof namespace new object operator orderby out override params partial private protected public readonly record ref required return sbyte sealed select set short sizeof stackalloc static string struct switch this throw try typeof uint ulong unchecked unsafe ushort using value var virtual void volatile when where while with yield"),
                                triple: true, preprocessor: true)
        all["dart"] = Grammar(keywords: words("abstract as assert async await base break case catch class const continue covariant default deferred do dynamic else enum export extends extension external factory final finally for Function get hide if implements import in interface is late library mixin new of on operator part required rethrow return sealed set show static super switch sync this throw try typedef var void when while with yield"),
                              builtins: words("bool double int num String List Map Set Object Future Stream"), triple: true, decorator: "@")
        all["bash"] = Grammar(keywords: words("case coproc do done elif else esac fi for function if in select then time until while"), constants: ["true", "false"],
                              builtins: words("alias awk apt apt-get basename bg break brew cat cd chmod chown clear cp curl cut date declare df diff dirname docker du echo env eval exec exit export fg find git grep head jobs kill less let ln local ls make man mkdir mv nano npm npx pip popd printf ps pushd pwd python python3 read readonly return rm rmdir rsync sed set shift sleep sort source ssh sudo swift systemctl tail tar tee test touch tr trap type typeset umask unalias uname uniq unset unzip wait wc wget which xargs yarn zip"),
                              line: ["#"], block: nil, quotes: "", long: "\"'`", variable: "$", types: false, letters: "-")
        all["powershell"] = Grammar(keywords: words("begin break catch class continue data define do dynamicparam else elseif end exit filter finally for foreach from function if in param process return switch throw trap try until using var while"),
                                    constants: ["$true", "$false", "$null"], line: ["#"], block: ("<#", "#>"), quotes: "", long: "\"'", escapes: false, variable: "$", foldsCase: true, letters: "-")
        all["batch"] = Grammar(keywords: words("call cd copy del do echo else endlocal errorlevel exist exit for goto if in md mkdir move not nul pause rd ren rmdir set setlocal shift start title type"),
                               line: ["::", "rem ", "REM "], block: nil, quotes: "\"", escapes: false, foldsCase: true, types: false)
        all["sql"] = Grammar(keywords: words("add all alter analyze and as asc begin between by cascade case check column commit constraint create cross database default delete desc distinct drop else end except exists explain fetch foreign from full function grant group having if in index inner insert intersect into is join key left like limit natural not offset on or order outer over partition primary procedure references replace returning revoke right rollback row rows select set table then to top transaction trigger truncate union unique update using values view when where window with"),
                             builtins: words("avg bigint blob boolean char coalesce count date datetime decimal double float int integer json jsonb max min now numeric real serial smallint sum text time timestamp uuid varchar"),
                             line: ["--"], quotes: "", long: "'\"`", escapes: false, foldsCase: true, types: false)
        all["lua"] = Grammar(keywords: words("and break do else elseif end for function goto if in local not or repeat return then until while"), constants: ["true", "false", "nil"],
                             builtins: words("assert error getmetatable io ipairs math next os pairs pcall print require select self setmetatable string table tonumber tostring type"),
                             line: ["--"], block: ("--[[", "]]"))
        all["gdscript"] = Grammar(keywords: words("and as assert await break class class_name const continue elif else enum export extends for func if in is match not onready or pass return self signal static super tool var void while yield"),
                                  line: ["#"], block: nil, triple: true, decorator: "@")
        all["perl"] = Grammar(keywords: words("and cmp continue delete die do each else elsif eq eval exists for foreach ge given goto gt if keys last le local lt my ne next no not or our package print redo require return say shift sub undef unless until use when while xor"),
                              constants: [], line: ["#"], block: nil, quotes: "", long: "\"'`", variable: "$@%")
        all["r"] = Grammar(keywords: words("break else for function if in next repeat return while library require"), constants: ["TRUE", "FALSE", "NULL", "NA", "NaN", "Inf"],
                           line: ["#"], block: nil, types: false, letters: ".")
        all["haskell"] = Grammar(keywords: words("case class data default deriving do else forall foreign if import in infix infixl infixr instance let module newtype of qualified then type where"),
                                 constants: ["True", "False", "Nothing"], line: ["--"], block: ("{-", "-}"), nested: true, ticks: true)
        all["elixir"] = Grammar(keywords: words("after alias and case catch cond def defexception defguard defimpl defmacro defmodule defp defprotocol defstruct do else end fn for if import in not or quote raise receive require rescue super throw try unless unquote use when with"),
                                constants: ["true", "false", "nil"], line: ["#"], block: nil, triple: true, variable: "@")
        all["julia"] = Grammar(keywords: words("abstract baremodule begin break catch const continue do else elseif end export finally for function global if import in isa let local macro module mutable primitive quote return struct try type using where while"),
                               constants: ["true", "false", "nothing", "missing"], line: ["#"], block: ("#=", "=#"), nested: true, triple: true, ticks: true, decorator: "@")
        all["zig"] = Grammar(keywords: words("align allowzero and anyframe anytype asm async await break callconv catch comptime const continue defer else enum errdefer error export extern fn for if inline noalias nosuspend opaque or orelse packed pub resume return struct suspend switch test threadlocal try union unreachable usingnamespace var volatile while"),
                             constants: ["true", "false", "null", "undefined"], block: nil, decorator: "@")
        return all
    }()

    // MARK: - The scanner

    private struct Scanner {
        let text: [UInt16]
        var spans: [Span] = []
        var at = 0

        init(_ text: [UInt16]) { self.text = text }

        static func unit(_ character: Character) -> UInt16 { character.utf16.first ?? 0 }
        static func units(_ string: String) -> [UInt16] { Array(string.utf16) }

        func isLetter(_ u: UInt16) -> Bool { (u >= 97 && u <= 122) || (u >= 65 && u <= 90) || u == 95 || u >= 128 }
        func isDigit(_ u: UInt16) -> Bool { u >= 48 && u <= 57 }
        func isSpace(_ u: UInt16) -> Bool { u == 32 || u == 9 || u == 10 || u == 13 }
        func unit(_ index: Int) -> UInt16 { index < text.count ? text[index] : 0 }
        func string(_ from: Int, _ to: Int) -> String { String(decoding: text[from..<to], as: UTF16.self) }
        func has(_ sign: [UInt16], at index: Int) -> Bool {
            guard index + sign.count <= text.count else { return false }
            for i in sign.indices where text[index + i] != sign[i] { return false }
            return true
        }

        /// Parts of one kind beside each other are one.
        mutating func add(_ kind: Kind, _ from: Int, _ to: Int) {
            guard to > from, spans.count < CodeHighlighter.maximumSpans else { return }
            if let last = spans.last, last.kind == kind, last.end == from { spans[spans.count - 1] = Span(start: last.start, end: to, kind: kind) }
            else { spans.append(Span(start: from, end: to, kind: kind)) }
        }

        func lineEnd(_ from: Int) -> Int {
            var i = from
            while i < text.count, text[i] != 10 { i += 1 }
            return i
        }

        /// The end of a string that begins at `from` with `quote`. An unclosed one ends with its line (or the text): what was
        /// looked through is never looked through again.
        func stringEnd(_ from: Int, _ quote: UInt16, escapes: Bool, long: Bool) -> Int {
            var i = from + 1
            while i < text.count {
                if escapes, text[i] == 92 { i += 2; continue }
                if text[i] == quote { return i + 1 }
                if !long, text[i] == 10 { return i }
                i += 1
            }
            return min(i, text.count)
        }

        func end(of close: [UInt16], opening: [UInt16]?, from: Int) -> Int {
            var i = from, depth = 1
            while i < text.count {
                if has(close, at: i) { depth -= 1; i += close.count; if depth == 0 { return i }; continue }
                if let opening, has(opening, at: i) { depth += 1; i += opening.count; continue }
                i += 1
            }
            return text.count
        }

        func numberEnd(_ from: Int) -> Int {
            var i = from
            while i < text.count {
                let u = text[i]
                if isDigit(u) || isLetter(u) && u < 128 { i += 1; continue }
                // 1.5, but not 1..5 or 1.method
                if u == 46, isDigit(unit(i + 1)) { i += 1; continue }
                if u == 43 || u == 45, i > from, text[i - 1] == 101 || text[i - 1] == 69, unit(from + 1) != 120, isDigit(unit(i + 1)) { i += 1; continue }
                break
            }
            return i
        }

        static let typeWords: Set<String> = ["class", "struct", "enum", "interface", "protocol", "extension", "trait", "impl", "type", "typealias", "actor", "module", "namespace", "object",
                                             "record", "new", "extends", "implements"]
        static let functionWords: Set<String> = ["func", "function", "def", "fn", "fun", "sub", "defp", "defmacro"]
        static let shellSigns = Set("?#!@*$".utf16)
        static let brackets = Set("{}[]();,.:".utf16)
        static let operators = Set("+-*/%=<>!&|^~?".utf16)

        mutating func code(_ grammar: Grammar) {
            let line = grammar.line.map(Self.units), block = grammar.block.map { (Self.units($0.0), Self.units($0.1)) }
            let quotes = Set(grammar.quotes.utf16), long = Set(grammar.long.utf16), variable = Set(grammar.variable.utf16), decorator = Set(grammar.decorator.utf16), letters = Set(grammar.letters.utf16)
            /// Whether a slash here divides: after a name, a number or a closing bracket.
            var divides = false
            var previous = "", fresh = true
            while at < text.count {
                let u = text[at]
                if u == 10 { fresh = true; at += 1; continue }
                if isSpace(u) { at += 1; continue }
                defer { fresh = false }
                if let block, has(block.0, at: at) {
                    let end = end(of: block.1, opening: grammar.nested ? block.0 : nil, from: at + block.0.count)
                    add(.comment, at, end); at = end
                    continue
                }
                // In a shell a # inside a word is not a comment.
                if line.contains(where: { has($0, at: at) }), line[0] != [35] || at == 0 || !letters.contains(45) || isSpace(text[at - 1]) || text[at - 1] == 59 {
                    let end = lineEnd(at)
                    add(.comment, at, end); at = end
                    continue
                }
                if grammar.preprocessor, fresh, u == 35 {
                    var end = at + 1
                    while end < text.count, isSpace(text[end]), text[end] != 10 { end += 1 }
                    while end < text.count, isLetter(text[end]) { end += 1 }
                    add(.property, at, end)
                    // #include <a.h>: the name is a string.
                    if string(at, end).hasSuffix("include") {
                        let rest = lineEnd(end)
                        var open = end
                        while open < rest, text[open] != 60 { open += 1 }
                        if open < rest { add(.string, open, rest); end = rest }
                    }
                    at = max(end, at + 1)
                    continue
                }
                if quotes.contains(u) || long.contains(u) {
                    var end: Int
                    if grammar.triple, unit(at + 1) == u, unit(at + 2) == u { end = self.end(of: [u, u, u], opening: nil, from: at + 3) }
                    else if grammar.ticks, u == 39, !(unit(at + 2) == 39 || unit(at + 1) == 92) {
                        end = at + 1
                        while end < text.count, isLetter(text[end]) || isDigit(text[end]) { end += 1 }
                        add(.symbol, at, end); at = end; divides = true
                        continue
                    } else { end = stringEnd(at, u, escapes: grammar.escapes, long: long.contains(u)) }
                    end = max(end, at + 1)
                    var next = end
                    if grammar.properties { while next < text.count, next - end < 16, isSpace(text[next]) { next += 1 } }
                    add(grammar.properties && unit(next) == 58 ? .property : .string, at, end)
                    at = end; divides = true; previous = ""
                    continue
                }
                if isDigit(u) || (u == 46 && isDigit(unit(at + 1)) && !divides) {
                    let end = max(numberEnd(at), at + 1)
                    add(.number, at, end); at = end; divides = true; previous = ""
                    continue
                }
                if variable.contains(u) {
                    var end = at + 1
                    if unit(end) == u { end += 1 }
                    if unit(end) == 123 {
                        let limit = min(text.count, end + 256)
                        while end < limit, text[end] != 125, text[end] != 10 { end += 1 }
                        if unit(end) == 125 { end += 1 }
                    } else {
                        while end < text.count, isLetter(text[end]) || isDigit(text[end]) { end += 1 }
                        if end == at + 1, end < text.count, Self.shellSigns.contains(text[end]) { end += 1 }
                    }
                    if end > at + 1 {
                        add(grammar.constants.contains(string(at, end).lowercased()) ? .boolean : .variable, at, end)
                        at = end; divides = true; previous = ""
                        continue
                    }
                }
                if decorator.contains(u), isLetter(unit(at + 1)) {
                    var end = at + 1
                    while end < text.count, isLetter(text[end]) || isDigit(text[end]) || text[end] == 46 { end += 1 }
                    add(.keyword, at, end); at = end; divides = false; previous = ""
                    continue
                }
                if isLetter(u) || letters.contains(u) && u != 45 {
                    var end = at + 1
                    while end < text.count, isLetter(text[end]) || isDigit(text[end]) || letters.contains(text[end]) { end += 1 }
                    if end - at <= 64 { word(grammar, end, &previous, &divides) } else { divides = true; previous = "" }
                    at = end
                    continue
                }
                if u == 47, grammar.regex, !divides {
                    // Not further than 512 units: an unclosed one is a sign.
                    let limit = min(text.count, at + 512)
                    var end = at + 1, inSet = false, closed = false
                    while end < limit, text[end] != 10 {
                        if text[end] == 92 { end += 2; continue }
                        if text[end] == 91 { inSet = true } else if text[end] == 93 { inSet = false }
                        else if text[end] == 47, !inSet { closed = true; end += 1; break }
                        end += 1
                    }
                    if closed {
                        while end < text.count, end < limit + 8, isLetter(text[end]), text[end] < 128 { end += 1 }
                        add(.string, at, end); at = end; divides = true
                        continue
                    }
                }
                if Self.brackets.contains(u) { add(.punctuation, at, at + 1); divides = u == 41 || u == 93 || u == 125 }
                else if Self.operators.contains(u) { add(.operator, at, at + 1); divides = false }
                if u != 46 { previous = "" }
                at += 1
            }
        }

        /// The word from `at` to `end`: by the grammar's lists, then by its shape and what stands around it.
        private mutating func word(_ grammar: Grammar, _ end: Int, _ previous: inout String, _ divides: inout Bool) {
            let word = string(at, end), known = grammar.foldsCase ? word.lowercased() : word
            divides = true
            let member = at > 0 && text[at - 1] == 46
            defer { previous = known }
            if grammar.constants.contains(known) || (grammar.foldsCase && grammar.constants.contains(word)) { add(.boolean, at, end); return }
            if grammar.keywords.contains(known), !member {
                add(.keyword, at, end)
                divides = known == "self" || known == "this" || known == "super"
                return
            }
            var next = end
            while next < text.count, next - end < 16, text[next] == 32 { next += 1 }
            let after = unit(next)
            if grammar.types, Self.typeWords.contains(previous) { add(.className, at, end); return }
            if Self.functionWords.contains(previous) { add(.function, at, end); return }
            if grammar.builtins.contains(known), !member, !(grammar.letters.contains("-") && at > 0 && text[at - 1] == 45) { add(.builtin, at, end); return }
            if grammar.properties, after == 58, unit(next + 1) != 58, !member { add(.property, at, end); return }
            if after == 40, next == end || grammar.foldsCase { add(.function, at, end); return }
            guard grammar.types, let first = word.utf16.first, first >= 65, first <= 90 else { return }
            let isConstant = word.utf16.count > 1 && word.utf16.allSatisfy { ($0 >= 65 && $0 <= 90) || $0 == 95 || isDigit($0) }
            add(isConstant ? .constant : .className, at, end)
        }

        // MARK: Markup, styles, lines

        mutating func markup() {
            let open = Self.units("<!--"), close = Self.units("-->"), data = Self.units("<![CDATA["), dataEnd = Self.units("]]>")
            while at < text.count {
                if text[at] == 38 { // &amp;
                    var end = at + 1
                    while end < text.count, end - at < 12, isLetter(text[end]) || isDigit(text[end]) || text[end] == 35 { end += 1 }
                    if unit(end) == 59 { add(.operator, at, end + 1); at = end + 1 } else { at += 1 }
                    continue
                }
                guard text[at] == 60 else { at += 1; continue }
                if has(open, at: at) { let end = end(of: close, opening: nil, from: at + 4); add(.comment, at, end); at = end; continue }
                if has(data, at: at) { let end = end(of: dataEnd, opening: nil, from: at + 9); add(.comment, at, end); at = end; continue }
                if unit(at + 1) == 33 || unit(at + 1) == 63 { // <!DOCTYPE …>, <?xml …?>
                    var end = at
                    while end < text.count, text[end] != 62 { end += 1 }
                    end = min(end + 1, text.count)
                    add(.comment, at, end); at = end
                    continue
                }
                var end = at + 1
                if unit(end) == 47 { end += 1 }
                guard isLetter(unit(end)) else { at += 1; continue }
                add(.punctuation, at, end)
                at = end
                while at < text.count, isNamePart(text[at]) { at += 1 }
                add(.tag, end, at)
                while at < text.count, text[at] != 62 {
                    let u = text[at]
                    if u == 60 { break } // the tag never closed
                    if isNamePart(u) {
                        let from = at
                        while at < text.count, isNamePart(text[at]) { at += 1 }
                        add(.attributeName, from, at)
                    } else if u == 61 {
                        add(.punctuation, at, at + 1)
                        at += 1
                        while at < text.count, isSpace(text[at]) { at += 1 }
                        let from = at
                        if unit(at) == 34 || unit(at) == 39 { at = stringEnd(at, text[at], escapes: false, long: true) }
                        else { while at < text.count, !isSpace(text[at]), text[at] != 62 { at += 1 } }
                        add(.attributeValue, from, at)
                    } else { if u == 47 { add(.punctuation, at, at + 1) }; at += 1 }
                }
                if unit(at) == 62, at < text.count { add(.punctuation, at, at + 1); at += 1 }
            }
        }
        private func isNamePart(_ u: UInt16) -> Bool { isLetter(u) || isDigit(u) || u == 45 || u == 58 || u == 46 || u == 64 }

        mutating func css() {
            let open = Self.units("/*"), close = Self.units("*/")
            var depth = 0, value = false
            while at < text.count {
                let u = text[at]
                if isSpace(u) { at += 1; continue }
                if has(open, at: at) { let end = end(of: close, opening: nil, from: at + 2); add(.comment, at, end); at = end; continue }
                if u == 47, unit(at + 1) == 47 { let end = lineEnd(at); add(.comment, at, end); at = end; continue }
                if u == 34 || u == 39 { let end = max(at + 1, stringEnd(at, u, escapes: true, long: false)); add(.string, at, end); at = end; continue }
                if u == 123 { depth += 1; value = false } else if u == 125 { depth = max(0, depth - 1); value = false }
                else if u == 59 { value = false } else if u == 58, depth > 0 { value = true }
                if u == 123 || u == 125 || u == 59 || u == 58 || u == 44 || u == 40 || u == 41 { add(.punctuation, at, at + 1); at += 1; continue }
                var end = at + 1
                while end < text.count, isNamePart(text[end]) && text[end] != 58 || text[end] == 37 || text[end] == 35 { end += 1 }
                if u == 64 { add(.keyword, at, end) }
                else if u == 36 { add(.variable, at, end) }
                else if value { if isDigit(u) || u == 35 || u == 46 || (u == 45 && isDigit(unit(at + 1))) { add(.number, at, end) } else if unit(end) == 40 { add(.function, at, end) } }
                else if isLetter(u) || u == 46 || u == 35 || u == 45 || u == 38 || u == 42 || u == 62 {
                    var next = end
                    while next < text.count, next - end < 16, text[next] == 32 { next += 1 }
                    add(depth > 0 && unit(next) == 58 ? .property : .constant, at, end)
                }
                at = end
            }
        }

        mutating func diff() {
            while at < text.count {
                let end = lineEnd(at), u = text[at]
                if u == 43 { add(unit(at + 1) == 43 && unit(at + 2) == 43 ? .comment : .inserted, at, end) }
                else if u == 45 { add(unit(at + 1) == 45 && unit(at + 2) == 45 ? .comment : .deleted, at, end) }
                else if u == 64 { add(.operator, at, end) }
                else if u != 32 { add(.comment, at, end) }
                at = end + 1
            }
        }

        /// Languages whose every line says one thing: a key and a value, a command and its words.
        mutating func lines(_ language: String) {
            while at < text.count {
                let end = lineEnd(at)
                var i = at
                while i < end, isSpace(text[i]) || (language == "yaml" && text[i] == 45 && isSpace(unit(i + 1))) {
                    if text[i] == 45 { add(.punctuation, i, i + 1) }
                    i += 1
                }
                let u = i < end ? text[i] : 0
                if u == 35 || (u == 59 && language == "ini") { add(.comment, i, end); at = end + 1; continue }
                if language == "ini", u == 91 { add(.className, i, end); at = end + 1; continue }
                var name = i
                if u == 34 || u == 39 { name = min(end, stringEnd(i, u, escapes: true, long: false)) }
                else { while name < end, isNamePart(text[name]) && text[name] != 58 || text[name] == 47 && language != "docker" { name += 1 } }
                var sign = name
                while sign < end, text[sign] == 32 { sign += 1 }
                switch language {
                case "yaml" where name > i && unit(sign) == 58 && (sign + 1 == end || isSpace(unit(sign + 1))),
                     "ini" where name > i && (unit(sign) == 61 || unit(sign) == 58),
                     "makefile" where name > i && fresh(i) && [58, 61, 43, 63].contains(unit(sign)):
                    add(language == "makefile" && unit(sign) == 58 && unit(sign + 1) != 61 ? .function : .property, i, name)
                    add(.punctuation, sign, sign + 1)
                    i = min(end, sign + 1)
                case "docker":
                    let word = string(i, name).uppercased()
                    if ["FROM", "RUN", "CMD", "LABEL", "EXPOSE", "ENV", "ADD", "COPY", "ENTRYPOINT", "VOLUME", "USER", "WORKDIR", "ARG", "ONBUILD", "STOPSIGNAL", "HEALTHCHECK", "SHELL", "AS"].contains(word) { add(.keyword, i, name); i = name }
                default: break
                }
                values(i, end)
                at = end + 1
            }
        }
        /// At the beginning of its line (a makefile's targets).
        private func fresh(_ index: Int) -> Bool { index == 0 || text[index - 1] == 10 }

        private mutating func values(_ from: Int, _ end: Int) {
            var i = from
            while i < end {
                let u = text[i]
                if u == 34 || u == 39 { let close = max(i + 1, min(end, stringEnd(i, u, escapes: true, long: false))); add(.string, i, close); i = close; continue }
                if u == 35, i > 0, isSpace(text[i - 1]) { add(.comment, i, end); return }
                if u == 36 {
                    var close = i + 1
                    let bracket: UInt16 = unit(close) == 123 ? 125 : unit(close) == 40 ? 41 : 0
                    while close < end, bracket != 0 ? text[close] != bracket : isLetter(text[close]) || isDigit(text[close]) { close += 1 }
                    if bracket != 0, close < end { close += 1 }
                    add(.variable, i, max(close, i + 1)); i = max(close, i + 1)
                    continue
                }
                if isLetter(u) || isDigit(u) {
                    var close = i + 1
                    while close < end, isNamePart(text[close]) { close += 1 }
                    if isDigit(u) { add(.number, i, close) }
                    else if close - i <= 5, ["true", "false", "null", "yes", "no", "on", "off"].contains(string(i, close).lowercased()) { add(.boolean, i, close) }
                    i = close
                    continue
                }
                if Self.brackets.contains(u) { add(.punctuation, i, i + 1) } else if Self.operators.contains(u) { add(.operator, i, i + 1) }
                i += 1
            }
        }
    }
}

import AlkuCore
import Foundation

/// Telegram for macOS's strings, looked up by key: Telegram's "macos" language pack for the user's language
/// (`Linux/Langpacks`, what the Mac app downloads), the Mac's own `Localizable.strings` (`Mac/Strings`, AlkuGram's
/// keys) over it, and English under both.
public final class Strings {
    public static let shared = Strings(language: Strings.startLanguage())

    private var table: [String: String] = [:]
    private var fallback: [String: String] = [:]

    public private(set) var language: String

    public init(language: String) {
        self.language = language
        fallback = Strings.read("en")
        table = language == "en" ? fallback : Strings.read(language)
    }

    /// Switches the language (Settings ▸ Language): documents and the host read the new table from here on.
    public func setLanguage(_ code: String) {
        guard code != packId else { return }
        pack = nil
        language = code
        table = code == "en" ? fallback : Strings.read(code)
    }

    /// The downloaded pack in use; nil with a bundled language.
    public private(set) var pack: LanguagePack?
    public var packId: String { pack?.id ?? language }

    /// Switches to a downloaded pack: over the bundled strings of its language. An official one stays under the Mac's own
    /// strings, as the bundled packs do; a community one is over them.
    public func use(_ pack: LanguagePack) {
        self.pack = pack
        language = pack.language
        let bundled = language == "en" ? fallback : Strings.read(language)
        table = bundled.merging(pack.strings) { _, own in own }
        if pack.official { table.merge(Strings.readFile(language, "Mac/Strings")) { _, mac in mac } }
        table = Strings.linuxWords(table, language: language)
    }

    /// The languages there are strings for: English and every bundled language pack.
    public static var available: [String] {
        let folder = Bundle.module.resourceURL?.appendingPathComponent("Linux/Langpacks")
        let files = folder.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? []
        let packs = files.filter { $0.hasSuffix(".strings") }.map { String($0.dropLast(8)) }
        return ["en"] + packs.filter { $0 != "en" }.sorted()
    }

    /// The UI language to start in: the system's when there are strings for it, else English (`offerLanguage` then asks).
    public static func startLanguage(_ environment: [String: String] = systemEnvironment()) -> String {
        let language = systemLanguage(environment)
        return available.contains(language) ? language : "en"
    }

    /// The system's language as a two-letter code; English when it names none.
    public static func systemLanguage(_ environment: [String: String] = systemEnvironment()) -> String { namedLanguage(environment) ?? "en" }

    /// `ALKUGRAM_LANG`, else as gettext reads them: the locale is the first of `LC_ALL`, `LC_MESSAGES` and `LANG` that is set, and
    /// the first of `LANGUAGE` goes before it. nil for `C` / `POSIX` or nothing set.
    public static func namedLanguage(_ environment: [String: String] = systemEnvironment()) -> String? {
        if let forced = environment["ALKUGRAM_LANG"], !forced.isEmpty { return code(forced) }
        if let first = environment["LANGUAGE"]?.split(separator: ":").first, let language = code(String(first)) { return language }
        return ["LC_ALL", "LC_MESSAGES", "LANG"].lazy.compactMap { environment[$0]?.nonEmpty }.first.flatMap(code)
    }

    /// The process's environment; without any locale in it (started by a service) the computer's own settings.
    public static func systemEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment,
                                         files: [String] = ["/etc/locale.conf", "/etc/default/locale"]) -> [String: String] {
        let names = ["LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG"]
        guard !names.contains(where: { environment[$0]?.nonEmpty != nil }), let text = files.lazy.compactMap({ try? String(contentsOfFile: $0, encoding: .utf8) }).first else { return environment }
        var result = environment
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"'")) }
            if parts.count == 2, names.contains(parts[0]) { result[parts[0]] = parts[1] }
        }
        return result
    }

    /// `ru_RU.UTF-8` → `ru`; nil for an empty value, `C` or `POSIX`.
    static func code(_ locale: String) -> String? {
        let base = locale.split(whereSeparator: { "_.@-".contains($0) }).first.map(String.init)?.lowercased() ?? ""
        guard !base.isEmpty, base != "c", base != "posix" else { return nil }
        return base
    }

    /// `4567` → "4,567", as the Mac's `Int.formattedWithSeparator`.
    public static func separated(_ value: Int) -> String { Numbers.separated(value) }

    public func callAsFunction(_ key: String) -> String { table[key] ?? fallback[key] ?? key }

    /// The CLDR plural category Telegram's language packs use for `count` in `language`.
    public static func pluralForm(_ count: Int, language: String) -> String {
        let n = abs(count)
        switch language {
        case "ru", "uk", "be":
            let ten = n % 10, hundred = n % 100
            if ten == 1 && hundred != 11 { return "one" }
            if (2...4).contains(ten) && !(12...14).contains(hundred) { return "few" }
            return "many"
        case "pl":
            let ten = n % 10, hundred = n % 100
            if n == 1 { return "one" }
            if (2...4).contains(ten) && !(12...14).contains(hundred) { return "few" }
            return "many"
        case "cs", "sk":
            return n == 1 ? "one" : (2...4).contains(n) ? "few" : "other"
        case "fr", "pt":
            return n <= 1 ? "one" : "other"
        case "ja", "zh", "ko", "id", "ms", "th", "vi", "fa", "tr":
            return "other"
        default:
            return n == 1 ? "one" : "other"
        }
    }

    /// `key_one` / `key_few` / `key_many` / `key_other` (Telegram's language pack forms) with the count filled in,
    /// as the Mac's `Localization.translate(key:pluralHashes:)`; `separated` writes the number as "4,567".
    public func plural(_ key: String, _ count: Int, separated: Bool = false) -> String {
        let text = pluralTemplate(key, count)
        let number = separated ? Strings.separated(count) : "\(count)"
        return text.replacingOccurrences(of: "%d", with: number).replacingOccurrences(of: "%1$d", with: number).replacingOccurrences(of: "%@", with: number)
    }

    /// The language pack's form of `key` for `count`, with `%d` still in it.
    public func pluralTemplate(_ key: String, _ count: Int) -> String {
        let form = Strings.pluralForm(count, language: pack.flatMap { Strings.code($0.plural) } ?? language)
        let english = Strings.pluralForm(count, language: "en")
        // A pack may have one form for every number under the bare key ("%d д.").
        let only = table[key].flatMap { $0.contains("%") ? $0 : nil }
        return table["\(key)_\(form)"] ?? table["\(key)_other"] ?? only ?? fallback["\(key)_\(english)"] ?? fallback["\(key)_other"] ?? key
    }

    /// For AlkuGram's own strings, which the Mac's tables may not have.
    public func callAsFunction(_ key: String, fallback text: String) -> String { table[key] ?? fallback[key] ?? text }

    /// The language pack (if bundled) with the Mac's own strings for the language over it, and AlkuGram's own
    /// strings that the Mac writes in code (`alkuL(ru, en)`) under both (`Linux/Strings`).
    static func read(_ language: String) -> [String: String] {
        var result = readFile(language, "Linux/Strings")
        result.merge(readFile(language, "Linux/Langpacks")) { _, pack in pack }
        result.merge(readFile(language, "Mac/Strings")) { _, mac in mac }
        return linuxWords(result, language: language)
    }

    static func readFile(_ language: String, _ directory: String) -> [String: String] {
        guard let url = Bundle.module.url(forResource: language, withExtension: "strings", subdirectory: directory),
              let data = try? Data(contentsOf: url) else { return [:] }
        // Telegram for macOS keeps its strings files in UTF-16 with a byte order mark.
        let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
        guard let text = String(data: data, encoding: utf16 ? .utf16 : .utf8) else { return [:] }
        return parse(text)
    }

    /// Parses `"key" = "value";` lines with `\"`, `\n` and `\\` escapes; comments are skipped.
    static func parse(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        var chars = Array(text.unicodeScalars)
        var i = 0
        func readString() -> String? {
            guard i < chars.count, chars[i] == "\"" else { return nil }
            i += 1
            var out = String.UnicodeScalarView()
            while i < chars.count, chars[i] != "\"" {
                if chars[i] == "\\", i + 1 < chars.count {
                    i += 1
                    switch chars[i] {
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    default: out.append(chars[i])
                    }
                } else {
                    out.append(chars[i])
                }
                i += 1
            }
            i += 1
            return String(out)
        }
        func skipSpace() {
            while i < chars.count {
                if chars[i] == "/", i + 1 < chars.count, chars[i + 1] == "*" {
                    i += 2
                    while i + 1 < chars.count, !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                    i += 2
                } else if chars[i] == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                    while i < chars.count, chars[i] != "\n" { i += 1 }
                } else if chars[i].properties.isWhitespace {
                    i += 1
                } else {
                    return
                }
            }
        }
        while i < chars.count {
            skipSpace()
            guard let key = readString() else { i += 1; continue }
            skipSpace()
            guard i < chars.count, chars[i] == "=" else { continue }
            i += 1
            skipSpace()
            guard let value = readString() else { continue }
            skipSpace()
            if i < chars.count, chars[i] == ";" { i += 1 }
            result[key] = value
        }
        chars.removeAll()
        return result
    }
}

import LoomCore

/// What `l10n(...)` in documents reads: Telegram for macOS's strings, with `%@` / `%d` arguments filled in order.
public final class AppEnvironment: LoomEnvironment {
    private let strings: Strings

    public init(strings: Strings) { self.strings = strings }

    public func localized(_ key: String) -> String { strings(key) }

    public func formatted(_ key: String, _ args: [Value]) -> String? {
        var text = strings(key)
        // l10nPlural asks for `key_other` with the count first: pick the language's form, as Telegram for macOS does.
        if key.hasSuffix("_other"), let count = args.first?.asInt {
            let base = String(key.dropLast(6)), form = strings.pluralTemplate(base, count)
            text = form == base ? key : form // A document may ask whether a text exists (news.list.chrome.loom).
        }
        // A text may name only a later argument ("%2$@ per each document"): with one value it is that one, as in the Mac's code.
        if args.count == 1, !text.contains("%1$") { text = text.replacingOccurrences(of: "%2$@", with: "%1$@") }
        for (index, arg) in args.enumerated() {
            let value = arg.text
            for token in ["%\(index + 1)$@", "%\(index + 1)$d", "%\(index + 1)$ld"] { text = text.replacingOccurrences(of: token, with: value) }
            // The next placeholder in the text, whichever kind ("in %d:%@" takes the minutes first).
            let next = ["%@", "%d", "%ld"].compactMap { text.range(of: $0) }.min { $0.lowerBound < $1.lowerBound }
            if let next { text.replaceSubrange(next, with: value) }
        }
        // "%2$@" with one argument ("This chat uses %2$@ of…"): the Mac's strings take the last one.
        if let last = args.last?.text {
            for index in (args.count + 1)...(args.count + 3) { text = text.replacingOccurrences(of: "%\(index)$@", with: last) }
        }
        return text
    }
}

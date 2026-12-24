import CGio
import Foundation

/// Spelling with the desktop's own dictionaries: enchant (which reads hunspell's, aspell's and others), loaded when it is
/// first asked for. A computer without it, or without a dictionary for the language, gets no marks.
public final class SpellChecker {
    /// One language's dictionary.
    public struct Dictionary {
        public var language: String
        public var isRight: (String) -> Bool
        public var suggestions: (String) -> [String]
        public var learn: (String) -> Void
        public init(language: String, isRight: @escaping (String) -> Bool, suggestions: @escaping (String) -> [String] = { _ in [] }, learn: @escaping (String) -> Void = { _ in }) {
            self.language = language; self.isRight = isRight; self.suggestions = suggestions; self.learn = learn
        }
    }
    public private(set) var dictionaries: [Dictionary]
    /// Words let be until the app quits.
    private var ignored: Set<String> = []
    private var known: [String: Bool] = [:]

    public init(_ dictionaries: [Dictionary]) { self.dictionaries = dictionaries }

    /// The dictionaries of the languages (`ru`, `en_US`, `de_DE.UTF-8`), each once; English is always among them.
    public convenience init(languages: [String]) { self.init(Enchant.shared?.dictionaries(languages + ["en"]) ?? []) }

    /// The desktop's languages and the app's.
    public static func languages(_ environment: [String: String] = ProcessInfo.processInfo.environment, app: String?) -> [String] {
        let listed = (environment["LANGUAGE"] ?? "").split(separator: ":").map(String.init)
        let locale = ["LC_ALL", "LC_CTYPE", "LANG"].compactMap { environment[$0] }.first { !$0.isEmpty }
        return (listed + [locale, app].compactMap { $0 }).map { String($0.prefix { $0 != "." && $0 != "@" }).replacingOccurrences(of: "-", with: "_") }
            .filter { !["", "C", "POSIX"].contains($0) }
    }

    // MARK: Words

    /// The words to look at, in UTF-16 units: letters with apostrophes and hyphens inside; no links, names, numbers or tags.
    public static func words(in text: String) -> [Range<Int>] {
        var words: [Range<Int>] = []
        for piece in text.split(omittingEmptySubsequences: false, whereSeparator: \.isWhitespace) {
            guard !piece.isEmpty else { continue }
            // "example.com", "@name", "#tag", "/command", "a_b", "x2".
            let body = piece.drop { !$0.isLetter && !"@#/$".contains($0) }
            guard let first = body.first, first.isLetter, !body.contains(where: { $0.isNumber || "@/_\\=#".contains($0) }) else { continue }
            let inner = body.reversed().drop { !$0.isLetter }.reversed()
            if inner.contains(".") { continue }
            var start: String.Index?
            var index = piece.startIndex
            func end(_ stop: String.Index) {
                guard let from = start else { return }
                start = nil
                var to = stop
                while to > from, !text[text.index(before: to)].isLetter { to = text.index(before: to) }
                let word = text[from..<to]
                // One letter, or an abbreviation in capitals.
                if word.count > 1, word.contains(where: \.isLowercase) { words.append(from.utf16Offset(in: text)..<to.utf16Offset(in: text)) }
            }
            while index < piece.endIndex {
                let c = piece[index]
                if c.isLetter { if start == nil { start = index } } else if start == nil || !"'’-".contains(c) { end(index) }
                index = piece.index(after: index)
            }
            end(piece.endIndex)
        }
        return words
    }

    private static func isCyrillic(_ word: String) -> Bool { word.unicodeScalars.contains { (0x400...0x52F).contains($0.value) } }
    private static func isLatin(_ word: String) -> Bool { word.unicodeScalars.contains { $0.properties.isAlphabetic && $0.value < 0x250 } }

    /// The dictionaries that know the word's letters.
    private func readers(of word: String) -> [Dictionary] {
        let cyrillic = Self.isCyrillic(word), latin = Self.isLatin(word)
        guard cyrillic != latin else { return [] }
        return dictionaries.filter { ["ru", "uk", "be", "bg", "sr", "mk", "kk", "ky", "mn", "tg"].contains(String($0.language.prefix(2))) == cyrillic }
    }

    private static func plain(_ word: String) -> String { word.replacingOccurrences(of: "’", with: "'") }

    /// Whether a dictionary for its letters exists and none has the word.
    public func isWrong(_ word: String) -> Bool {
        let word = Self.plain(word)
        if ignored.contains(word.lowercased()) { return false }
        if let known = known[word] { return known }
        let readers = readers(of: word)
        func right(_ word: String) -> Bool { readers.contains { $0.isRight(word) } }
        let parts = word.split(separator: "-").map(String.init)
        let wrong = !readers.isEmpty && !right(word) && !(parts.count > 1 && parts.allSatisfy { $0.count < 2 || right($0) })
        if known.count > 5000 { known = [:] }
        known[word] = wrong
        return wrong
    }

    /// The misspelled words of a text; the one that ends at `caret` is still being typed.
    public func mistakes(in text: String, caret: Int? = nil) -> [Range<Int>] {
        guard !dictionaries.isEmpty else { return [] }
        let units = Array(text.utf16)
        return Self.words(in: text).filter { $0.upperBound != caret && isWrong(String(decoding: units[$0], as: UTF16.self)) }
    }

    public func suggestions(for word: String) -> [String] {
        var seen: Set<String> = []
        return readers(of: word).flatMap { $0.suggestions(Self.plain(word)) }.filter { seen.insert($0).inserted }
    }

    /// The correction that is made without asking: one letter off, and the only such word.
    public func correction(for word: String) -> String? {
        guard word.count > 3, isWrong(word), word.dropFirst().allSatisfy({ !$0.isUppercase }) else { return nil }
        let near = suggestions(for: word).filter { !$0.contains(" ") && !$0.contains("-") && $0.first?.lowercased() == word.first?.lowercased() && Self.oneEdit(Array(word.lowercased()), Array($0.lowercased())) }
        guard near.count == 1, let first = near.first else { return nil }
        // A name is no correction of an ordinary word.
        return word.first?.isUppercase == true || first == first.lowercased() ? first : nil
    }

    /// One letter added, dropped or changed, or two neighbours swapped.
    static func oneEdit(_ a: [Character], _ b: [Character]) -> Bool {
        guard a != b, abs(a.count - b.count) <= 1 else { return false }
        let head = zip(a, b).prefix { $0 == $1 }.count
        let tail = min(zip(a.reversed(), b.reversed()).prefix { $0 == $1 }.count, min(a.count, b.count) - head)
        let x = a[head..<(a.count - tail)], y = b[head..<(b.count - tail)]
        return x.count <= 1 && y.count <= 1 || x.count == 2 && Array(x) == y.reversed()
    }

    public func ignore(_ word: String) { ignored.insert(Self.plain(word).lowercased()) }

    /// Puts the word into the user's own list of the first dictionary for its letters (`~/.config/enchant`).
    public func learn(_ word: String) {
        readers(of: word).first?.learn(Self.plain(word))
        known = [:]
    }
}

/// libenchant-2, opened by name: the package only recommends it.
private final class Enchant {
    static let shared = Enchant()

    private typealias Pointer = UnsafeMutableRawPointer
    private typealias Request = @convention(c) (Pointer, UnsafePointer<CChar>) -> Pointer?
    private typealias List = @convention(c) (Pointer, @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, Pointer?) -> Void, Pointer?) -> Void
    private typealias Check = @convention(c) (Pointer, UnsafePointer<CChar>, Int) -> Int32
    private typealias Suggest = @convention(c) (Pointer, UnsafePointer<CChar>, Int, UnsafeMutablePointer<Int>?) -> UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?
    private typealias FreeList = @convention(c) (Pointer, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?) -> Void
    private typealias Add = @convention(c) (Pointer, UnsafePointer<CChar>, Int) -> Void
    private let broker: Pointer
    private let request: Request
    private let list: List
    private let check: Check
    private let suggest: Suggest
    private let freeList: FreeList
    private let add: Add
    private var opened: [String: Pointer] = [:]

    private init?() {
        guard let library = dlopen("libenchant-2.so.2", RTLD_NOW | RTLD_LOCAL) else { return nil }
        func symbol<T>(_ name: String, _ type: T.Type) -> T? { dlsym(library, name).map { unsafeBitCast($0, to: type) } }
        guard let start = symbol("enchant_broker_init", (@convention(c) () -> Pointer?).self), let broker = start(),
              let request = symbol("enchant_broker_request_dict", Request.self), let list = symbol("enchant_broker_list_dicts", List.self),
              let check = symbol("enchant_dict_check", Check.self), let suggest = symbol("enchant_dict_suggest", Suggest.self),
              let freeList = symbol("enchant_dict_free_string_list", FreeList.self), let add = symbol("enchant_dict_add", Add.self) else { return nil }
        self.broker = broker; self.request = request; self.list = list; self.check = check; self.suggest = suggest; self.freeList = freeList; self.add = add
    }

    private var installed: [String] {
        final class Tags { var list: [String] = [] }
        let tags = Tags()
        list(broker, { tag, _, _, _, data in if let tag, let data { Unmanaged<Tags>.fromOpaque(data).takeUnretainedValue().list.append(String(cString: tag)) } }, Unmanaged.passUnretained(tags).toOpaque())
        return tags.list.sorted()
    }

    func dictionaries(_ languages: [String]) -> [SpellChecker.Dictionary] {
        let installed = installed
        var tags: [String] = []
        for language in languages {
            let short = String(language.prefix { $0 != "_" })
            guard !tags.contains(where: { $0 == language || $0.prefix(while: { $0 != "_" }) == short }) else { continue }
            if let tag = installed.first(where: { $0 == language }) ?? installed.first(where: { $0 == short + "_US" }) ?? installed.first(where: { $0.prefix { $0 != "_" } == short }) { tags.append(tag) }
        }
        return tags.compactMap { tag in
            guard let dictionary = opened[tag] ?? request(broker, tag) else { return nil }
            opened[tag] = dictionary
            return SpellChecker.Dictionary(language: tag, isRight: { [check] in check(dictionary, $0, $0.utf8.count) <= 0 }, suggestions: { [suggest, freeList] word in
                var count = 0
                guard let found = suggest(dictionary, word, word.utf8.count, &count) else { return [] }
                defer { freeList(dictionary, found) }
                return (0..<count).compactMap { found[$0].map { String(cString: $0) } }
            }, learn: { [add] in add(dictionary, $0, $0.utf8.count) })
        }
    }
}

@testable import AlkuDesktop
import XCTest

final class SpellCheckerTests: XCTestCase {
    private func words(_ text: String) -> [String] { let units = Array(text.utf16); return SpellChecker.words(in: text).map { String(decoding: units[$0], as: UTF16.self) } }

    func testWords() {
        XCTAssertEqual(words("Hello, wrld! It's 😀 a well-known \"thing\"."), ["Hello", "wrld", "It's", "well-known", "thing"])
        XCTAssertEqual(words("see example.com @name #tag /start x2 a_b NATO https://a.b/c слово"), ["see", "слово"])
    }

    func testLanguages() {
        XCTAssertEqual(SpellChecker.languages(["LANG": "ru_RU.UTF-8", "LANGUAGE": "de:en_GB"], app: "pt-br"), ["de", "en_GB", "ru_RU", "pt_br"])
        XCTAssertEqual(SpellChecker.languages(["LANG": "C"], app: nil), [])
    }

    func testMistakesAndCorrections() {
        let english = SpellChecker.Dictionary(language: "en_US", isRight: { ["hello", "world", "well", "known"].contains($0.lowercased()) },
                                              suggestions: { $0 == "wrold" ? ["world", "wrong"] : $0 == "helo" ? ["hello", "help"] : [] })
        let checker = SpellChecker([english])
        XCTAssertEqual(checker.mistakes(in: "hello wrold well-known слово wro", caret: 32), [6..<11])
        XCTAssertEqual(checker.correction(for: "wrold"), "world")
        XCTAssertNil(checker.correction(for: "helo"), "two words are as near")
        checker.ignore("Wrold")
        XCTAssertTrue(checker.mistakes(in: "wrold").isEmpty)
    }

    func testOneEdit() {
        func edit(_ a: String, _ b: String) -> Bool { SpellChecker.oneEdit(Array(a), Array(b)) }
        XCTAssertTrue(edit("helo", "hello")); XCTAssertTrue(edit("helllo", "hello")); XCTAssertTrue(edit("hallo", "hello")); XCTAssertTrue(edit("ehllo", "hello"))
        XCTAssertFalse(edit("hello", "hello")); XCTAssertFalse(edit("hlelo", "hallo")); XCTAssertFalse(edit("abcd", "dcba"))
    }

    /// The image has enchant with hunspell's English dictionary.
    func testEnchant() throws {
        let checker = SpellChecker(languages: ["ru_RU"])
        try XCTSkipIf(checker.dictionaries.isEmpty, "no enchant dictionary here")
        XCTAssertFalse(checker.isWrong("language"))
        XCTAssertTrue(checker.isWrong("langauge"))
        XCTAssertTrue(checker.suggestions(for: "langauge").contains("language"))
        XCTAssertEqual(checker.correction(for: "langauge"), "language")
    }
}

@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

final class LanguagePackTests: SecurityTestCase {
    var answers: DemoSettings!
    var was = ""

    override func setUp() async throws {
        try await super.setUp()
        was = Strings.shared.language
        answers = DemoSettings(server, account: account)
        answers.begin()
        account.onRawUpdate = { [unowned self] in settings.take($0) }
        settings.readLanguages()
        await settle("packs") { settings.server["language.packs"] != nil }
    }

    override func tearDown() async throws {
        bundled(was)
        try await super.tearDown()
    }

    /// The bundled strings, also from a downloaded pack of the same language (setLanguage keeps that one).
    private func bundled(_ code: String) {
        Strings.shared.setLanguage(code == "en" ? "ru" : "en")
        Strings.shared.setLanguage(code)
    }

    private func codes(_ list: [Value]) -> [String] { list.compactMap { if case let .record(row) = $0 { return row["code"]?.asString } else { return nil } } }

    func testAPackIsDownloadedKeptAndUsed() async throws {
        XCTAssertEqual(codes(settings.languagePacks().saved), ["pirate-raw"])
        XCTAssertTrue(codes(settings.languagePacks().official).contains("pt-br"))
        var told = ""
        settings.onLanguage = { told = $0 }
        settings.perform("language.change", [.string("pirate-raw")])
        XCTAssertEqual(settings.languageLoading, "pirate-raw")
        await settle("changed") { told == "pirate-raw" }
        let strings = Strings.shared
        XCTAssertEqual(strings("ChatList.Title"), "Scrolls")
        XCTAssertEqual(strings.language, "en", "stands on English")
        XCTAssertEqual(strings.packId, "pirate-raw")
        XCTAssertEqual(server.requests("getLanguagePackStrings").compactMap { $0.string("language_pack_id") }, ["en", "pirate-raw"])
        XCTAssertEqual(LanguagePack.load("pirate-raw", in: settings.packFolder)?.strings["ChatList.Title"], "Scrolls")

        // Telegram changes a string.
        account.client.onUpdate?(TDObject("updateLanguagePackStrings", ["localization_target": "macos", "language_pack_id": "pirate-raw", "strings": [
            ["@type": "languagePackString", "key": "ChatList.Title", "value": ["@type": "languagePackStringValueOrdinary", "value": "Parchments"] as [String: Any]] as [String: Any]]]))
        await settle("told") { strings("ChatList.Title") == "Parchments" }

        // Removing it goes back to English.
        settings.perform("language.remove", [.string("pirate-raw")])
        await settle("removed") { strings.packId == "en" }
        XCTAssertNil(LanguagePack.load("pirate-raw", in: settings.packFolder))
        XCTAssertEqual(codes(settings.languagePacks().saved), [])
        XCTAssertNotEqual(strings("ChatList.Title"), "Parchments")
    }

    func testWithoutAConnectionTheBundledStringsDo() async throws {
        server.fail("getLanguagePackStrings", "NETWORK")
        bundled("en")
        settings.perform("language.change", [.string("ru")])
        await settle("changed") { Strings.shared.packId == "ru" || settings.languageLoading.isEmpty }
        XCTAssertNil(Strings.shared.pack)
        // One without bundled strings says why.
        var error = ""
        settings.onError = { error = $0 }
        settings.perform("language.change", [.string("pt-br")])
        await settle("refused") { !error.isEmpty }
        XCTAssertEqual(settings.languageLoading, "")
    }

    func testPluralFormsAndDeletedStrings() throws {
        var pack = try XCTUnwrap(LanguagePack(TDObject("languagePackInfo", ["id": "x", "name": "X", "native_name": "X", "plural_code": "ru", "is_official": false, "base_language_pack_id": "ru"])))
        pack.take([TDObject("languagePackString", ["key": "Cats", "value": ["@type": "languagePackStringValuePluralized", "one_value": "%d кот", "few_value": "%d кота", "many_value": "%d котов", "other_value": ""] as [String: Any]])])
        let strings = Strings(language: "en")
        strings.use(pack)
        XCTAssertEqual(strings.plural("Cats", 3), "3 кота")
        pack.take([TDObject("languagePackString", ["key": "Cats", "value": ["@type": "languagePackStringValueDeleted"]])])
        XCTAssertTrue(pack.strings.isEmpty)
    }

    func testALinkShowsThePackBeforeItIsApplied() async throws {
        guard case .language("pirate-raw")? = LinkAction(TDObject("internalLinkTypeLanguagePack", ["language_pack_id": "pirate-raw"]), url: "") as LinkAction? else { return XCTFail() }
        settings.previewLanguage("pirate-raw")
        await settle("preview") { modals.top?.document == "settings.languagepreview" }
        XCTAssertEqual(modals.top?.view.runtime.value(of: "official")?.isTruthy, false)
        var url = ""
        settings.onOpenURL = { url = $0 }
        settings.perform("language.openPlatform", [.string("pirate-raw")])
        XCTAssertEqual(url, "https://translations.telegram.org/pirate-raw/")
        modals.top?.press()
        await settle("applied") { Strings.shared.packId == "pirate-raw" }
        XCTAssertEqual(server.requests("addCustomServerLanguagePack").count, 1)
    }
}

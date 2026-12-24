@testable import AlkuLoom
import AlkuTheme
import LoomCore
import TDClient
import XCTest

final class SettingsPagesTests: XCTestCase {
    /// Every Settings page is a Mac document that compiles against the declared libraries.
    func testPagesCompile() throws {
        let libraries = Screens.declarations(SettingsPages.libraries)
        for document in Set(SettingsPages.all.map(\.document)) + ["alkugram.settings.page", "alkugram.settings.bar"] {
            XCTAssertNoThrow(try Screens.compile(document, libraries: libraries), document)
            do { _ = try Screens.compile(document, libraries: libraries) } catch { print("\(document): \(error)") }
        }
    }
}

final class SettingsDataTests: XCTestCase {
    func testLocalSettingsRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("settings.json")
        let settings = LocalSettings(url: url)
        XCTAssertTrue(settings.bool("alkugram.showEditHistory"), "the Mac's default")
        settings.set("theme", "monochromeDark")
        settings.toggle("alkugram.showEditHistory")
        let reread = LocalSettings(url: url)
        XCTAssertEqual(reread.string("theme"), "monochromeDark")
        XCTAssertFalse(reread.bool("alkugram.showEditHistory"))
    }

    func testConfigLocation() {
        XCTAssertEqual(LocalSettings.defaultURL(["ALKUGRAM_CONFIG_DIR": "/tmp/x"]).path, "/tmp/x/settings.json")
        XCTAssertEqual(LocalSettings.defaultURL(["XDG_CONFIG_HOME": "/cfg"]).path, "/cfg/AlkuGram/settings.json")
    }

    func testPrivacyRule() {
        let rules = TDObject("userPrivacySettingRules", ["rules": [
            ["@type": "userPrivacySettingRuleRestrictUsers", "user_ids": [1, 2]],
            ["@type": "userPrivacySettingRuleAllowContacts"],
            ["@type": "userPrivacySettingRuleAllowPremiumUsers"],
        ]])
        guard case let .record(rule) = SettingsLibrary.privacyRule(rules) else { return XCTFail() }
        XCTAssertEqual(rule["mode"]?.asString, "contacts")
        XCTAssertEqual(rule["denied"]?.asInt, 2)
        XCTAssertEqual(rule["allowed"], .null)
        XCTAssertEqual(rule["premium"], .bool(true))
        guard case let .record(nobody) = SettingsLibrary.privacyRule(TDObject("userPrivacySettingRules", ["rules": [["@type": "userPrivacySettingRuleRestrictAll"]]])) else { return XCTFail() }
        XCTAssertEqual(nobody["mode"]?.asString, "nobody")
    }

    func testSizes() {
        XCTAssertEqual(SettingsLibrary.size(512), "512 B")
        XCTAssertEqual(SettingsLibrary.size(10 * 1_048_576), "10 MB")
        XCTAssertEqual(SettingsLibrary.size(1_288_490_189), "1.2 GB")
    }

    func testLanguageSwitch() {
        let strings = Strings(language: "en")
        XCTAssertTrue(Strings.available.contains("ru"))
        XCTAssertEqual(strings("AlkuGram.Community"), "Community")
        strings.setLanguage("ru")
        XCTAssertEqual(strings.language, "ru")
        XCTAssertEqual(strings("AlkuGram.Community"), "Сообщество")
        XCTAssertEqual(strings("Navigation.back"), "Назад")
    }

    func testThemesHavePalettes() {
        for id in AppearanceSettings.themes { XCTAssertNotNil(Palette.builtIn(id), id) }
    }
}

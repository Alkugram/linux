import AlkuGramBase
import Localization
import TelegramCore
import XCTest
@testable import TelegramStart

final class StartAlkuGramTests: XCTestCase {
    private func show(_ code: String, base: String? = nil) {
        let settings = LocalizationSettings(primaryComponent: LocalizationComponent(languageCode: code, localizedName: code, localization: Localization(version: 1, entries: []), customPluralizationCode: nil),
            secondaryComponent: base.map { LocalizationComponent(languageCode: $0, localizedName: $0, localization: Localization(version: 1, entries: []), customPluralizationCode: nil) })
        applyUILocalization(settings)
    }

    private func words() -> String { alkuL("русский", "English") }

    override func tearDown() {
        show("en")
        super.tearDown()
    }

    func testAlkuGramSpeaksTheLanguageOfTheAppFromTheStart() {
        show("ru")
        StartAlkuGram.followLanguage()
        XCTAssertEqual(words(), "русский")
        show("en")
        StartAlkuGram.followLanguage()
        XCTAssertEqual(words(), "English")
    }

    func testAlkuGramFollowsALaterChange() {
        show("en")
        StartAlkuGram.followLanguage()
        for (code, base, expected) in [("ru", nil, "русский"), ("en", nil, "English"), ("my-pack", "ru", "русский"), ("my-pack", "en", "English")] as [(String, String?, String)] {
            show(code, base: base)
            let changed = expectation(description: code)
            DispatchQueue.main.async { DispatchQueue.main.async { changed.fulfill() } }
            wait(for: [changed], timeout: 5)
            XCTAssertEqual(words(), expected, code)
        }
    }
}

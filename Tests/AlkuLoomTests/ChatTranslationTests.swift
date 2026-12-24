@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// Whole chats' translation on a fake TDLib: Marina's English chat, read in Russian.
@MainActor
final class ChatTranslationTests: XCTestCase {
    var demo: DemoServer!
    var account: Account!
    var history: ChatHistoryLibrary!
    var translation: ChatTranslation!
    var settings: LocalSettings!
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("translate-\(UUID().uuidString)")

    override func setUp() async throws {
        demo = DemoServer()
        demo.log = { _ in }
        demo.installTranslation()
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let avatars = Avatars(account: account, palette: palette, scale: 1)
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: .shared)
        history.loadsFromServer = false
        account.history.insert(Demo.messages(now: Date(timeIntervalSince1970: 1_700_000_000)))
        account.history.insert(Demo.contentMessages(now: 1_700_000_000))
        settings = LocalSettings(url: folder.appendingPathComponent("settings.json"))
        make()
        history.show(2001)
        translation.update()
    }

    func make() {
        translation = ChatTranslation(account: account, history: history, strings: Strings(language: "ru"), settings: settings)
        translation.visible = { [account] in account!.history.messages(2001).map(\.id) }
        translation.isPremium = { true }
    }
    func text(_ id: Int64) -> String { translation.display(account.history.messages(2001).first { $0.id == id }!).text }
    func settle(_ done: () -> Bool) async throws {
        for _ in 0..<200 { if done() { return }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTFail("not settled")
    }

    func testTheBarOffersTheUsersLanguageAndTurnsTranslationOnAndOff() async throws {
        XCTAssertEqual(translation.title(2001), "Перевести (Русский)")
        XCTAssertTrue(demo.server.requests("translateMessageText").isEmpty)
        translation.toggle(2001)
        try await settle { text(10_001) != "Hi! Did you try the Linux build?" }
        XCTAssertEqual(text(10_001), "Привет! Ты пробовал сборку для Linux?")
        XCTAssertEqual(translation.title(2001), "Показать оригинал")
        XCTAssertEqual(TDSchema.shared?.problems(try XCTUnwrap(demo.server.requests("translateMessageText").last)) ?? [], [])
        // Kept for the next start.
        make()
        XCTAssertTrue(translation.isOn(2001))
        translation.toggle(2001)
        XCTAssertEqual(text(10_001), "Hi! Did you try the Linux build?")
    }

    func testWithoutPremiumItOnlySaysSo() {
        translation.isPremium = { false }
        var asked = false
        translation.onPremium = { asked = true }
        translation.toggle(2001)
        XCTAssertTrue(asked)
        XCTAssertFalse(translation.isOn(2001))
        XCTAssertEqual(translation.menu(2001).items.map(\.id), ["translate.hide"])
    }

    func testDoNotTranslateAndHide() async throws {
        translation.pick("translate.hide", 2001)
        try await settle { translation.title(2001) == nil }
        XCTAssertEqual(TDSchema.shared?.problems(try XCTUnwrap(demo.server.requests("toggleChatIsTranslatable").last)) ?? [], [])
        // The chat's own menu still has it, and brings the bar back.
        XCTAssertEqual(translation.chatMenuItems(2001).map(\.id), ["translate"])
        translation.pick("translate.toggle", 2001)
        try await settle { translation.title(2001) != nil }
        translation.pick("translate.ignore", 2001)
        XCTAssertNil(translation.title(2001))
        XCTAssertEqual(translation.ignored, ["ru", "en"])
    }

    func testOneMessage() async throws {
        let message = try XCTUnwrap(account.history.messages(2001).first { $0.id == 10_001 })
        XCTAssertTrue(translation.offers(message))
        let session = try XCTUnwrap(TranslateSession(message, translation: translation))
        XCTAssertEqual(session.from, "en")
        XCTAssertEqual(session.to, "ru")
        session.start()
        try await settle { session.translated != nil }
        XCTAssertEqual(session.translated?.string("text"), "Привет! Ты пробовал сборку для Linux?")
    }
}

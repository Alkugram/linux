@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
@testable import TDClient
import XCTest

/// Telegram's AI for texts on a fake TDLib: what is asked and when, the limit, "always use", the styles.
@MainActor
class AITestCase: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var history: ChatHistoryLibrary!
    var translation: ChatTranslation!
    var styles: TextStyles!
    var pane: ChatPaneLibrary!
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ai-\(UUID().uuidString)")

    override func setUp() async throws {
        let demo = DemoServer()
        demo.log = { _ in }
        server = demo.server
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        account.client.deliver = { $0() }
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day")), avatars = Avatars(account: account, palette: palette, scale: 1), strings = Strings(language: "en")
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: strings)
        history.width = 700
        history.loadsFromServer = false
        translation = ChatTranslation(account: account, history: history, strings: strings, settings: LocalSettings(url: folder.appendingPathComponent("settings.json")))
        styles = TextStyles(account: account)
        pane = ChatPaneLibrary(account: account, avatars: avatars, strings: strings)
        pane.show(2001)
        let store = account.store
        account.client.onUpdate = { [unowned self] in store.apply($0); self.styles.update($0) }
        demo.installAI(limited: false)
        server.reset()
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    func session(_ text: String = "teh plan is ready", chat: Int64? = 2001) -> AIEditorSession {
        let session = AIEditorSession(FormattedText(text, entities: []), account: account, translation: translation, styles: styles, chat: chat)
        session.install(into: Screens.declarations(["translate", "navigate"]))
        return session
    }
    func checked(_ type: String, line: UInt = #line) throws -> [TDObject] {
        let sent = server.requests(type)
        for request in sent { XCTAssertEqual(try XCTUnwrap(TDSchema.shared).problems(request), [], line: line) }
        return sent
    }
}

final class AIEditorTests: AITestCase {
    func testNothingIsAskedBeforeAChoice() throws {
        let session = session()
        var applied: (FormattedText, Bool)?
        session.onApply = { applied = ($0, $1) }
        session.ask() // what the document's opening does
        XCTAssertEqual(server.requests.map(\.type), [])
        XCTAssertEqual(session.result?.text, "teh plan is ready")
        session.perform("setMode", [.string("fix")])
        XCTAssertEqual(try checked("fixTextWithAi").count, 1)
        session.perform("apply", [.bool(true)])
        XCTAssertEqual(applied?.0.text, "the plan is ready")
        XCTAssertEqual(applied?.1, true)
    }

    func testStylesEmojiAndLanguages() throws {
        let session = session()
        session.perform("setStyle", [.string("formal")])
        session.perform("toggleEmojify")
        session.perform("setMode", [.string("translate")])
        session.perform("setTo", [.string("ru")])
        let asked = try checked("composeTextWithAi")
        XCTAssertEqual(asked.first?.string("style_name"), "formal")
        XCTAssertEqual(asked.dropFirst().first?.bool("add_emojis"), true)
        XCTAssertEqual(asked.last?.string("translate_to_language_code"), "ru")
        XCTAssertEqual(session.result?.text, "[ru] teh plan is ready ✨🚀")
        // Asked once: going back costs nothing.
        let count = server.requests.count
        session.perform("setMode", [.string("style")])
        session.perform("toggleEmojify")
        XCTAssertEqual(server.requests.count, count)
        XCTAssertEqual(session.result?.text, "[formal] teh plan is ready")
    }

    func testTheLimitStopsAsking() throws {
        server.fail("composeTextWithAi", "AICOMPOSE_FLOOD_PREMIUM")
        let session = session()
        var told = ""
        session.onNotice = { title, _ in told = title }
        session.perform("setStyle", [.string("formal")])
        XCTAssertTrue(session.limitExceeded)
        XCTAssertEqual(session.result?.text, "teh plan is ready")
        session.perform("setStyle", [.string("short")])
        session.perform("setMode", [.string("fix")])
        XCTAssertEqual(server.requests.count, 1)
        session.perform("showLimitNotice")
        XCTAssertFalse(told.isEmpty)
    }

    func testAlwaysUse() throws {
        let session = session()
        session.perform("toggleAlwaysUse") // nothing is chosen yet
        XCTAssertFalse(session.alwaysUse)
        session.perform("setStyle", [.string("formal")])
        session.perform("toggleAlwaysUse")
        XCTAssertEqual(try checked("setChatTextCompositionParameters").last?.object("text_composition_parameters")?.string("style_name"), "formal")
        XCTAssertEqual(AIEditorSession.parameters(2001, account)?.string("style_name"), "formal")
        // A text is now rewritten on its way, once.
        let rewriter = AIRewriter(account: account, pane: pane)
        pane.rewriter = rewriter
        server.hold("composeTextWithAi")
        pane.field.set("see you soon")
        XCTAssertTrue(rewriter.takes(nil))
        XCTAssertTrue(rewriter.takes(nil))
        XCTAssertEqual(try checked("composeTextWithAi").filter { $0.object("text")?.string("text") == "see you soon" }.count, 1)
        // It cannot be rewritten: the user is told, and Send sends it as it is.
        var failed = false
        rewriter.onFailure = { failed = true }
        server.release("composeTextWithAi", TDObject("error", ["code": 400, "message": "AICOMPOSE_FLOOD_PREMIUM"]))
        XCTAssertTrue(failed)
        XCTAssertEqual(pane.field.content.text, "see you soon")
        XCTAssertFalse(rewriter.takes(nil))
        // What the editor gave goes as it is.
        rewriter.edited(pane.field.content)
        XCTAssertFalse(rewriter.takes(nil))
        session.perform("toggleAlwaysUse")
        XCTAssertNil(AIEditorSession.parameters(2001, account))
        pane.field.set("another text")
        XCTAssertFalse(rewriter.takes(nil))
    }

    func testNeverInASecretChat() throws {
        account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": -5001, "title": "S", "type": ["@type": "chatTypeSecret", "secret_chat_id": 5, "user_id": 2001] as [String: Any],
                                                                 "text_composition_parameters": ["@type": "textCompositionParameters", "style_name": "formal", "fix_text": false, "add_emojis": false, "translate_to_language_code": ""] as [String: Any]] as [String: Any]]))
        pane.show(-5001)
        pane.field.set("secret words")
        XCTAssertFalse(AIRewriter(account: account, pane: pane).takes(nil))
        XCTAssertTrue(server.requests("composeTextWithAi").isEmpty)
    }

    func testStylesOfOnesOwn() throws {
        XCTAssertEqual(styles.all.count, 5)
        var failure: TextStyles.Failure?
        styles.save(nil, title: "Poet", emoji: 5, prompt: "In verse", showsAuthor: true) { failure = $0 }
        XCTAssertNil(failure)
        XCTAssertEqual(try checked("createTextCompositionStyle").count, 1)
        let made = try XCTUnwrap(styles.all.first)
        XCTAssertEqual(made.title, "Poet") // the newest stands first
        styles.save(made.id, title: "Poet 2", emoji: 5, prompt: "In verse", showsAuthor: false) { failure = $0 }
        XCTAssertEqual(try checked("editTextCompositionStyle").count, 1)
        XCTAssertEqual(styles.all.first?.title, "Poet 2")
        styles.delete(made.id, forAll: true)
        XCTAssertEqual(try checked("deleteTextCompositionStyle").count, 1)
        styles.delete("formal", forAll: true) // Telegram's own stay
        XCTAssertEqual(server.requests("deleteTextCompositionStyle").count, 1)
        XCTAssertFalse(styles.official.contains { $0.isCustom })
    }
}

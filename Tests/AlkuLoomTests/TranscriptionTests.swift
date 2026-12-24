@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// Voice messages as text: asked for by the button only, on a fake TDLib.
@MainActor
final class TranscriptionTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var history: ChatHistoryLibrary!
    var transcriptions: Transcriptions!
    var notices: [String] = []

    override func setUp() async throws {
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("transcription-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day")), strings = Strings(language: "en")
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: strings)
        transcriptions = Transcriptions(account: account, strings: strings)
        history.transcriptions = transcriptions
        notices = []
        transcriptions.onNotice = { [unowned self] in notices.append($0) }
        account.history.insert([message()])
        trial(left: 2)
    }

    func trial(left: Int) {
        transcriptions.handle(TDObject("updateSpeechRecognitionTrial", ["max_media_duration": 60, "weekly_count": 2, "left_count": left, "next_reset_date": Int(Date().timeIntervalSince1970) + 9000]))
    }

    func content(_ result: TDObject? = nil, seconds: Int = 10) -> TDObject {
        var note: [String: Any] = ["@type": "voiceNote", "duration": seconds, "voice": ["@type": "file", "id": 5] as [String: Any]]
        if let result { note["speech_recognition_result"] = result.fields }
        return TDObject("messageVoiceNote", ["voice_note": note])
    }

    func message(_ id: Int64 = 7, seconds: Int = 10, once: Bool = false) -> TDObject {
        var fields: [String: Any] = ["@type": "message", "id": id, "chat_id": 3001, "date": 1000, "content": content(seconds: seconds).fields]
        if once { fields["self_destruct_type"] = ["@type": "messageSelfDestructTypeImmediately"] }
        return TDObject(fields)
    }

    func state(_ id: Int64 = 7) -> Transcriptions.State? { account.history.messages(3001).first { $0.id == id }.flatMap { transcriptions.state($0) } }
    func result(_ result: TDObject) { account.history.apply(TDObject("updateMessageContent", ["chat_id": 3001, "message_id": 7, "new_content": content(result).fields])) }
    func settle(_ done: () -> Bool) async { for _ in 0..<100 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) } }

    func testOnlyAClickAsks() async throws {
        history.show(3001)
        history.setNeedsUpdate()
        await settle { false }
        XCTAssertTrue(server.requests("recognizeSpeech").isEmpty, "showing the row asks for nothing")
        XCTAssertEqual(state(), .possible)
        transcriptions.toggle(chatId: 3001, messageId: 7)
        transcriptions.toggle(chatId: 3001, messageId: 7)
        XCTAssertEqual(server.requests("recognizeSpeech").count, 1, "one request while it runs")
        XCTAssertEqual(try XCTUnwrap(TDSchema.shared).problems(server.requests("recognizeSpeech")[0]), [])
        XCTAssertEqual(state(), .loading)
        XCTAssertEqual(notices.count, 1, "how many are left")
        result(TDObject("speechRecognitionResultPending", ["partial_text": "Hel"]))
        XCTAssertEqual(state(), .shown("Hel", pending: true))
        result(TDObject("speechRecognitionResultText", ["text": "Hello"]))
        XCTAssertEqual(state(), .shown("Hello", pending: false))
        transcriptions.toggle(chatId: 3001, messageId: 7)
        XCTAssertEqual(state(), .collapsed)
        transcriptions.toggle(chatId: 3001, messageId: 7)
        XCTAssertEqual(state(), .shown("Hello", pending: false))
        XCTAssertEqual(server.requests("recognizeSpeech").count, 1, "the text is kept")
    }

    func testAFailureIsShown() async {
        server.fail("recognizeSpeech", "MSG_VOICE_MISSING")
        transcriptions.toggle(chatId: 3001, messageId: 7)
        await settle { state() == .failed }
        XCTAssertEqual(state(), .failed)
        transcriptions.toggle(chatId: 3001, messageId: 7)
        XCTAssertEqual(state(), .possible)
    }

    func testWithoutFreeOnesLeftNothingIsAsked() {
        trial(left: 0)
        XCTAssertEqual(state(), .locked)
        transcriptions.toggle(chatId: 3001, messageId: 7)
        XCTAssertTrue(server.requests("recognizeSpeech").isEmpty)
        XCTAssertEqual(notices.count, 1)
    }

    func testWhoHasNoButton() {
        account.history.insert([message(8, seconds: 61), message(9, once: true)])
        XCTAssertNil(state(8), "longer than the trial allows")
        XCTAssertNil(state(9), "played one time")
    }

    /// AlkuGram's Voice as Text.
    func testRevealsByItself() throws {
        let shown = try XCTUnwrap(account.history.messages(3001).first { $0.id == 7 })
        transcriptions.reveal(shown, asks: true)
        XCTAssertTrue(server.requests("recognizeSpeech").isEmpty, "the free tries are the user's")
        let me = try XCTUnwrap(account.store.myId)
        account.store.apply(TDObject("updateUser", ["user": ["@type": "user", "id": me, "first_name": "Me", "is_premium": true, "type": ["@type": "userTypeRegular"] as [String: Any]] as [String: Any]]))
        transcriptions.reveal(shown, asks: false)
        XCTAssertTrue(server.requests("recognizeSpeech").isEmpty, "never for a shot")
        transcriptions.reveal(shown, asks: true)
        transcriptions.reveal(shown, asks: true)
        XCTAssertEqual(server.requests("recognizeSpeech").count, 1)
    }
}

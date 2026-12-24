@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient
import XCTest

/// One-time voice and video messages play in a viewer of their own.
@MainActor
final class SingleTimeMediaTests: XCTestCase {
    var folder: URL!, account: Account!, history: ChatHistoryLibrary!, modals: ModalHost!, once: SingleTimeMedia!, voice: VoicePlayback!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("single-time-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: FakeTDServer()))
        for update in Demo.updates() { account.store.apply(update) }
        let strings = Strings(language: "en"), palette = try XCTUnwrap(Palette.builtIn("day")), theme = AppTheme(palette: palette, scale: 1).loomTheme
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: strings)
        history.loadsFromServer = false
        history.showsWaitingFiles = true
        history.width = 900
        Demo.mediaStates(account)
        history.show(3001)
        modals = ModalHost(strings: strings) { name, libraries in
            var context = LoomUIContext(theme: theme, localize: { strings($0) })
            context.libraries = libraries
            let view = LoomView(document: try Screens.compile(name, libraries: libraries), theme: theme, environment: AppEnvironment(strings: strings), frame: CGRect(x: 0, y: 0, width: 380, height: 900), native: context, trust: .app)
            view.install(libraries: libraries)
            return view
        }
        modals.view.frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        once = SingleTimeMedia(account: account, history: history, modals: modals, palette: { palette })
        once.demoFile = { message in PlayerTrack(chatId: message.chatId, messageId: message.id, content: message.content!, name: "", strings: strings).flatMap { DemoSound.file(for: $0) } }
        voice = VoicePlayback(account: account, history: history, strings: strings, settings: LocalSettings(url: folder.appendingPathComponent("settings.json")))
        voice.onOnce = { [once] in once!.open($0) }
    }

    override func tearDown() async throws {
        modals.closeAll()
        try? FileManager.default.removeItem(at: folder)
    }

    func testItOpensOverTheWholeWindowAndNotInThePlayer() async throws {
        voice.toggle(chatId: 3001, messageId: 50_912)
        XCTAssertNil(voice.track)
        let modal = try XCTUnwrap(modals.top)
        XCTAssertEqual(modal.document, "chat.view_once")
        XCTAssertEqual(modal.view.frame, CGRect(x: 0, y: 0, width: 1000, height: 800))
        let media = modal.view.rect(of: try XCTUnwrap(modal.view.element(id: "media")))
        XCTAssertEqual(media, CGRect(x: 390, y: 370, width: 220, height: 60))
        XCTAssertNotNil(once.sound(of: "3001:50912"))
        // "Delete and Close".
        var dust: CGRect?
        once.onDust = { frame, _ in dust = frame }
        _ = modal.view.handle("close")
        XCTAssertFalse(modals.isOpen)
        // The window fades first.
        for _ in 0..<40 where once.isOpen { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertFalse(once.isOpen)
        if Motion.allowed { XCTAssertEqual(dust, media) }
    }

    func testAVideoIsRoundAndClosesWhenItIsDeleted() throws {
        voice.toggle(chatId: 3001, messageId: 50_913)
        let modal = try XCTUnwrap(modals.top)
        XCTAssertEqual(modal.view.rect(of: try XCTUnwrap(modal.view.element(id: "media"))).size, CGSize(width: 250, height: 250))
        once.handle(TDObject("updateDeleteMessages", ["chat_id": Int64(3001), "message_ids": [Int64(50_913)], "is_permanent": true, "from_cache": false]))
        XCTAssertFalse(modals.isOpen)
    }

    func testOthersPlayAsBefore() {
        XCTAssertTrue(account.history.messages(3001).filter { [50_910, 50_915, 20_004].contains($0.id) }.allSatisfy { !SingleTimeMedia.plays($0) })
    }

    func testSparksLeaveTheEndOfTheWaveform() {
        let layer = OnceSparksLayer { 0.5 }
        for i in 0..<30 { layer.step(Double(i) / 60) }
        XCTAssertGreaterThan(layer.count, 40)
    }
}

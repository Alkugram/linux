@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
@testable import TDClient
import XCTest

/// Lockdown Mode: the Mac's rules, and what each of them stops.
@MainActor
final class LockdownTests: XCTestCase {
    private var demo: DemoServer!, account: Account!, modals: ModalHost!, history: ChatHistoryLibrary!, folder: URL!, before: LocalSettings!
    private var asked: [Lockdown.Question] = [], told: [String] = [], answer = true
    private let friend: Int64 = 9001, stranger: Int64 = 9002, bot: Int64 = 9003

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lockdown-\(UUID().uuidString)")
        before = LocalSettings.shared
        LocalSettings.shared = LocalSettings(url: folder.appendingPathComponent("settings.json"))
        demo = DemoServer()
        demo.log = { _ in }
        account = Account(config: AccountConfig(directory: folder.appendingPathComponent("account"), testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        for (id, contact, type) in [(friend, true, "userTypeRegular"), (stranger, false, "userTypeRegular"), (bot, false, "userTypeBot")] {
            account.store.apply(TDObject("updateUser", ["user": ["@type": "user", "id": id, "first_name": "Person \(id)", "last_name": "", "is_contact": contact, "type": ["@type": type]] as [String: Any]]))
            account.store.apply(TDObject("updateNewChat", ["chat": ["@type": "chat", "id": id, "title": "Person \(id)", "type": ["@type": "chatTypePrivate", "user_id": id]] as [String: Any]]))
        }
        let palette = try XCTUnwrap(Palette.builtIn("day")), theme = AppTheme(palette: palette, scale: 1).loomTheme, strings = Strings.shared
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: strings)
        modals = ModalHost(strings: strings) { name, libraries in
            var context = LoomUIContext(theme: theme, localize: { strings($0) })
            context.libraries = libraries
            let view = LoomView(document: try Screens.compile(name, libraries: libraries), theme: theme, environment: AppEnvironment(strings: strings), frame: .zero, native: context, trust: .app)
            view.install(libraries: libraries)
            return view
        }
        modals.view.frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        (asked, told, answer) = ([], [], true)
        Lockdown.revealed = []
        Lockdown.onChange = []
        Lockdown.confirm = { [unowned self] question, done in asked.append(question); done(answer) }
        Lockdown.tell = { [unowned self] in told.append($0) }
        Lockdown.setEnabled(true)
    }

    override func tearDown() async throws {
        Lockdown.setEnabled(false)
        Lockdown.confirm = nil
        Lockdown.tell = nil
        LocalSettings.shared = before
        try? FileManager.default.removeItem(at: folder)
    }

    private func settle(_ done: () -> Bool) async { for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) } }

    private func message(from user: Int64, _ content: [String: Any], id: Int64 = 5, outgoing: Bool = false) -> HistoryMessage {
        HistoryMessage(TDObject("message", ["id": id << 20, "chat_id": 3001, "date": 1, "is_outgoing": outgoing, "sender_id": ["@type": "messageSenderUser", "user_id": user], "content": content]))
    }
    private func document(_ name: String, _ type: String = "application/octet-stream", from user: Int64 = 9001) -> HistoryMessage {
        message(from: user, ["@type": "messageDocument", "document": ["@type": "document", "file_name": name, "mime_type": type, "document": ["@type": "file", "id": 700, "size": 10]] as [String: Any]])
    }
    private func photo(from user: Int64) -> HistoryMessage {
        message(from: user, ["@type": "messagePhoto", "photo": ["@type": "photo", "minithumbnail": NSNull(), "sizes": [["@type": "photoSize", "type": "x", "width": 100, "height": 100, "photo": ["@type": "file", "id": 701, "size": 10]]]] as [String: Any]])
    }

    // MARK: Rules

    func testTheRulesAreTheMacs() {
        XCTAssertEqual(Lockdown.Category.allCases.map(\.standard.rawValue), ["ask", "allow", "ask", "never", "ask", "ask", "ask", "allow", "never", "never", "never", "ask", "ask"])
        XCTAssertEqual(Lockdown.Category.allCases.filter { $0.supported.count == 2 }.map(\.rawValue), ["automaticMedia", "webEmbeds", "webPayments", "advancedWebFeatures", "rareImageFormats"])
        // An extended place is asked about only under a rule stricter than the default.
        XCTAssertEqual(Lockdown.rule(.links), .ask)
        XCTAssertEqual(Lockdown.rule(.links, .extended), .allow)
        Lockdown.set(.links, .never)
        XCTAssertEqual(Lockdown.rule(.links, .extended), .never)
        Lockdown.set(.webPayments, .ask)
        XCTAssertEqual(Lockdown.stored(.webPayments), .never, "not a rule of this category")
        // Off: nothing holds, and the rules are kept.
        Lockdown.setEnabled(false)
        for category in Lockdown.Category.allCases { XCTAssertEqual(Lockdown.rule(category), .allow) }
        XCTAssertEqual(Lockdown.stored(.links), .never)
    }

    func testWithoutAWindowNothingIsAllowed() {
        Lockdown.confirm = nil
        var opened = false
        Lockdown.openLink("https://example.org") { opened = true }
        XCTAssertFalse(opened)
    }

    // MARK: Chats

    func testOpeningChats() {
        func opens(_ chat: Int64, clicked: Bool = true) -> Bool { var opened = false; Lockdown.openChat(chat, clicked: clicked, account.store) { opened = true }; return opened }
        XCTAssertTrue(opens(friend) && opens(3001) && opens(bot))
        XCTAssertTrue(asked.isEmpty)
        XCTAssertTrue(opens(stranger))
        XCTAssertEqual(asked.count, 1)
        answer = false
        XCTAssertFalse(opens(stranger))
        XCTAssertTrue(opens(stranger, clicked: false), "another way there is free under the default rule")
        Lockdown.set(.nonContactChats, .never)
        Lockdown.set(.bots, .never)
        XCTAssertFalse(opens(stranger) || opens(stranger, clicked: false) || opens(bot))
        XCTAssertEqual(told.count, 3)
        XCTAssertTrue(opens(friend))
    }

    // MARK: Media

    func testPicturesOfStrangersWait() {
        let theirs = photo(from: stranger), known = photo(from: friend)
        XCTAssertEqual(history.cover(theirs), .stranger)
        XCTAssertNil(history.cover(known))
        XCTAssertNil(history.pictureImage(theirs))
        XCTAssertNil(history.replyImage(theirs))
        answer = false
        Lockdown.reveal(theirs) { XCTFail("no was no") }
        XCTAssertEqual(history.cover(theirs), .stranger)
        answer = true
        Lockdown.reveal(theirs) {}
        XCTAssertNil(history.cover(theirs))
        Lockdown.set(.media, .never)
        XCTAssertEqual(history.cover(theirs), .stranger, "never: what was shown before too")
        Lockdown.set(.media, .allow)
        XCTAssertNil(history.cover(theirs))
    }

    func testNothingLoadsOrPlaysByItself() {
        XCTAssertTrue(Lockdown.loadsAlone(photo(from: friend), photo: true, account.store))
        XCTAssertFalse(Lockdown.loadsAlone(photo(from: stranger), photo: true, account.store))
        XCTAssertFalse(Lockdown.loadsAlone(photo(from: friend), photo: false, account.store))
        XCTAssertFalse(AutoDownload.allows(.video, size: 1, in: nil))
        XCTAssertFalse(AutoDownload.allows(.file, size: 1, in: nil))
        let playback = MediaPlayback()
        for name in ["anim:gif:x", "anim:fill:x", "anim:round:x", "anim:sticker:x"] { XCTAssertFalse(playback.allowed(name)) }
        // A photo of a stranger asks for no file.
        history.loadsFromServer = true
        Lockdown.set(.media, .allow)
        demo.server.reset()
        _ = history.pictureImage(photo(from: stranger))
        XCTAssertTrue(demo.server.requests("downloadFile").isEmpty)
        _ = history.pictureImage(photo(from: friend))
        XCTAssertEqual(demo.server.requests("downloadFile").count, 1)
    }

    func testLinkPreviewsOfStrangers() {
        let content: [String: Any] = ["@type": "messageText", "text": ["@type": "formattedText", "text": "https://example.org"] as [String: Any],
                                      "link_preview": ["@type": "linkPreview", "url": "https://example.org", "site_name": "Example", "title": "A page", "type": ["@type": "linkPreviewTypeArticle"]] as [String: Any]]
        XCTAssertNil(history.linkPreview(message(from: stranger, content), incoming: true, maxWidth: 300))
        XCTAssertNotNil(history.linkPreview(message(from: friend, content), incoming: true, maxWidth: 300))
    }

    func testRareImageFormats() {
        XCTAssertTrue(ImageCodec.commonOnly)
        for bytes: [UInt8] in [[0xFF, 0xD8, 0xFF, 0xE0], [0x89, 0x50, 0x4E, 0x47], Array("GIF89a".utf8), Array("RIFF0000WEBP".utf8), Array("0000ftypheic".utf8)] { XCTAssertTrue(ImageCodec.isCommon(bytes)) }
        let bmp: [UInt8] = [0x42, 0x4D, 58, 0, 0, 0, 0, 0, 0, 0, 54, 0, 0, 0, 40, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 24, 0, 0, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 3, 0]
        for bytes in [bmp, Array("<svg xmlns=".utf8), Array("/* XPM */".utf8), []] { XCTAssertFalse(ImageCodec.isCommon(bytes)) }
        XCTAssertNil(ImageCodec.decode(bmp))
        Lockdown.set(.rareImageFormats, .allow)
        XCTAssertFalse(ImageCodec.commonOnly)
    }

    // MARK: Files

    func testRiskyFiles() {
        for name in ["run.sh", "page.HTML", "a.tar.gz", "x.AppImage", "b.desktop", "c.zip", "logo.svg", "readme.md"] { XCTAssertTrue(Lockdown.isRisky(name: name, type: nil), name) }
        for name in ["photo.jpg", "book.pdf", "song.mp3", "notes.txt"] { XCTAssertFalse(Lockdown.isRisky(name: name, type: nil), name) }
        XCTAssertTrue(Lockdown.isRisky(name: "holiday", type: "text/x-shellscript"))

        var started = 0
        Lockdown.download(document("book.pdf")) { started += 1 }
        XCTAssertTrue(asked.isEmpty)
        Lockdown.download(document("run.sh")) { started += 1 }
        XCTAssertEqual([asked.count, started], [1, 2])
        answer = false
        Lockdown.download(document("run.sh")) { started += 1 }
        XCTAssertEqual(started, 2)

        // Of the risky ones only web pages are opened, after a yes.
        var opened: [Bool] = []
        answer = true
        Lockdown.openFile(document("run.sh")) { opened.append($0) }
        Lockdown.openFile(document("page.html")) { opened.append($0) }
        Lockdown.openFile(document("book.pdf")) { opened.append($0) }
        XCTAssertEqual(opened, [false, true, true])
        Lockdown.set(.riskyFiles, .never)
        Lockdown.openFile(document("run.sh")) { _ in XCTFail("blocked") }
        Lockdown.export(document("run.sh")) { XCTFail("blocked") }
        Lockdown.download(document("run.sh")) { XCTFail("blocked") }
        XCTAssertEqual(told.count, 3)
    }

    /// The history's button asks TDLib for nothing before the yes.
    func testAFileOfTheHistoryIsNotFetchedWithoutAYes() {
        let files = HistoryFiles(account: account, history: history, strings: .shared)
        answer = false
        demo.server.reset()
        files.download(document("run.sh"))
        XCTAssertTrue(demo.server.requests("addFileToDownloads").isEmpty && demo.server.requests("downloadFile").isEmpty)
        answer = true
        files.download(document("run.sh"))
        XCTAssertEqual(demo.server.requests("addFileToDownloads").count, 1)
    }

    // MARK: The web

    func testLinks() async {
        let opener = LinkOpener(account: account, avatars: Avatars(account: account, palette: Palette.builtIn("day")!, scale: 1), strings: .shared, modals: modals,
                                pickers: PeerPicker(account: account, avatars: Avatars(account: account, palette: Palette.builtIn("day")!, scale: 1), pane: ChatPaneLibrary(account: account, avatars: Avatars(account: account, palette: Palette.builtIn("day")!, scale: 1), strings: .shared), strings: .shared, modals: modals))
        var outside: [String] = []
        opener.openOutside = { outside.append($0) }
        opener.open("https://example.org/a")
        XCTAssertEqual(asked.first?.text, "https://example.org/a")
        XCTAssertEqual(outside.count, 1)
        Lockdown.set(.links, .never)
        opener.open("https://example.org/b")
        XCTAssertEqual(outside.count, 1)
        XCTAssertEqual(told.count, 1)
    }

    func testMiniAppsAndGames() async {
        let first = await Lockdown.opensMiniApp("Loom Bot", game: false)
        XCTAssertTrue(first)
        Lockdown.set(.miniApps, .never)
        let second = await Lockdown.opensMiniApp("Loom Bot", game: true)
        XCTAssertFalse(second)
        XCTAssertEqual([asked.count, told.count], [1, 1])
    }

    // MARK: Deleting

    private func hold() { account.client.hold = { [unowned account] in Lockdown.holds($0, account!, go: $1) } }

    func testDeletingWaitsForAYes() async {
        hold()
        demo.server.reset()
        var errors = 0
        account.onError = { _ in errors += 1 }
        answer = false
        account.deleteMessages(2001, [5 << 20], revoke: true)
        XCTAssertEqual(asked.count, 1)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(demo.server.requests("deleteMessages").isEmpty)
        XCTAssertEqual(errors, 0, "a no is no error")
        answer = true
        account.deleteMessages(2001, [5 << 20], revoke: true)
        XCTAssertEqual(demo.server.requests("deleteMessages").count, 1)
        XCTAssertEqual(asked.count, 2, "asked once for each")
        // Clearing a history asks; leaving a chat only under the stricter rule.
        account.client.send(TDObject("deleteChatHistory", ["chat_id": 2001, "remove_from_chat_list": false]))
        XCTAssertEqual(asked.count, 3)
        account.client.send(TDObject("leaveChat", ["chat_id": 3001]))
        XCTAssertEqual(asked.count, 3)
        Lockdown.set(.destructiveActions, .never)
        demo.server.reset()
        for type in TDClient.deleting { account.client.send(TDObject(type, ["chat_id": 3001, "remove_from_chat_list": true])) }
        XCTAssertTrue(TDClient.deleting.allSatisfy { demo.server.requests($0).isEmpty })
        XCTAssertEqual(told.count, TDClient.deleting.count)
    }

    // MARK: The page and the slider

    func testThePageChangesTheRules() async throws {
        let settings = SettingsLibrary(account: account, avatars: Avatars(account: account, palette: Palette.builtIn("day")!, scale: 1), strings: .shared, settings: .shared)
        let libraries = Screens.declarations(SettingsPages.libraries)
        settings.install(into: libraries)
        XCTAssertNoThrow(try Screens.compile("settings.lockdown", libraries: libraries))
        for category in Lockdown.Category.allCases {
            for language in ["ru", "en"] {
                let strings = Strings(language: language)
                for key in ["Lockdown.Settings.Category.\(category.rawValue)", "Lockdown.Settings.Category.\(category.rawValue).Subtitle"] {
                    XCTAssertNotEqual(strings(key), key)
                    XCTAssertFalse(strings(key).contains("Mac") || strings(key).contains("restart"))
                    if language == "ru" { XCTAssertNotNil(strings(key).range(of: "[а-я]", options: .regularExpression), key) }
                }
            }
        }
    }

    func testTheSliderConfirmsOnlyAtItsEnd() async throws {
        var result: Bool?
        modals.confirmLockdown(title: "Open?", text: "https://example.org", action: "Open") { result = $0 }
        let modal = try XCTUnwrap(modals.top)
        XCTAssertEqual(modal.document, "alerts.lockdown_confirm")
        _ = modals.key(36)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(result, "Return at the start does nothing")
        for _ in 0..<10 { _ = modals.key(124) }
        _ = modals.key(36)
        await settle { result != nil }
        XCTAssertEqual(result, true)

        result = nil
        modals.confirmLockdown(title: "Open?", text: "", action: "Open") { result = $0 }
        _ = modals.key(53)
        await settle { result != nil }
        XCTAssertEqual(result, false)
    }
}

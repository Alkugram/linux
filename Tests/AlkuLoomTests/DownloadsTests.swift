@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

@MainActor
final class DownloadsTests: XCTestCase {
    private var demo: DemoServer!
    private var account: Account!
    private var downloads: Downloads!
    private var view: LoomView!

    override func setUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("downloads-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        demo = DemoServer()
        demo.log = { _ in }
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        demo.installDownloads()
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: Strings(language: "en"))
        downloads = Downloads(account: account, history: history, strings: Strings(language: "en"))
        account.onRawUpdate = { [downloads] in downloads?.apply($0) }
        let libraries = Screens.declarations(["downloads", "ui"])
        downloads.install(into: libraries)
        SettingsUILibrary().install(into: libraries)
        view = LoomView(document: try Screens.compile("chatlist.downloads", libraries: libraries), frame: CGRect(x: 0, y: 0, width: 300, height: 600), trust: .app)
        view.install(libraries: libraries)
        await account.start()
    }

    private func wait(_ what: String, _ done: () -> Bool) async {
        for _ in 0..<600 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done(), what)
    }

    private func rows(_ part: String) -> [LoomRecord] {
        guard case let .record(all) = downloads.record(), let list = all[part]?.asList else { return [] }
        return list.compactMap { if case let .record(row) = $0 { return row }; return nil }
    }

    func testAFileOfAChatGoesThroughTheList() async throws {
        let message = try XCTUnwrap(demo.demoMessages.first { $0.object("content")?.type == "messageDocument" })
        let id = try XCTUnwrap(message.object("content").flatMap(HistoryMessage.file)?.int("id"))
        var changes = 0
        downloads.onChange = { changes += 1 }
        account.files.download(id, message: (3001, message.int("id") ?? 0))
        await wait("the row") { self.rows("active").first?["status"]?.asString == "fetching" }
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(demo.server.requests("downloadFile").count, 0)
        XCTAssertNotNil(view.element(id: String(id)))
        downloads.act("control", id)
        await wait("paused") { self.rows("active").first?["status"]?.asString == "paused" }
        downloads.act("control", id)
        await wait("done") { self.rows("recent").first?["status"]?.asString == "local" }
        XCTAssertTrue(rows("active").isEmpty)

        // A file's name, from the beginning of a word.
        downloads.query = String(HistoryMessage(message).fileName.prefix(3))
        XCTAssertEqual(rows("recent").count, 1)
        downloads.query = "zzz"
        XCTAssertEqual(rows("recent").count, 0)

        var done: [String] = []
        downloads.onAction = { what, _ in done.append(what) }
        for what in ["control", "finder", "goto", "forward"] { downloads.act(what, id) }
        XCTAssertEqual(done, ["open", "finder", "goto", "forward"])
        downloads.clearRecent()
        await wait("empty") { self.downloads.isEmpty }
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(demo.server.requests("removeAllFilesFromDownloads").first?.bool("only_completed"), true)
        XCTAssertEqual(demo.server.requests("removeAllFilesFromDownloads").first?.bool("delete_from_cache"), false)
    }

    func testCancellingTakesItOutOfTheList() async throws {
        let message = try XCTUnwrap(demo.demoMessages.first { $0.object("content")?.type == "messageDocument" })
        let id = try XCTUnwrap(message.object("content").flatMap(HistoryMessage.file)?.int("id"))
        account.files.download(id, message: (3001, message.int("id") ?? 0))
        await wait("the row") { !self.downloads.isEmpty }
        account.files.cancel(id)
        await wait("gone") { self.downloads.isEmpty }
        // A message that can't be in the list is downloaded all the same.
        account.files.download(5, message: (3001, 999_999))
        await wait("downloadFile") { self.demo.server.requests("downloadFile").first?.int("file_id") == 5 }
    }
}

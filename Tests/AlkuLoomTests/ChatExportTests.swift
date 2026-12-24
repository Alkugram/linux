@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

@MainActor
final class ChatExportTests: XCTestCase {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString)")
    var demo: DemoServer!
    var account: Account!

    override func setUp() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        demo = DemoServer()
        demo.log = { _ in }
        account = Account(config: AccountConfig(directory: folder.appendingPathComponent("td"), testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func message(_ n: Int64, _ content: [String: Any], date: Int64? = nil, _ more: [String: Any] = [:]) -> [String: Any] {
        ["@type": "message", "id": n << 20, "chat_id": 3001, "date": date ?? (1_700_000_000 + n * 60), "can_be_saved": true, "is_outgoing": false,
         "sender_id": ["@type": "messageSenderUser", "user_id": 2001], "content": content].merging(more) { $1 }
    }
    private func text(_ words: String, _ entities: [[String: Any]] = []) -> [String: Any] {
        ["@type": "messageText", "text": ["@type": "formattedText", "text": words, "entities": entities]]
    }
    /// Answers as TDLib: newest first, at most `page` at a time.
    private func serve(_ messages: [[String: Any]], page: Int = 100) {
        let all = messages.map(TDObject.init).sorted { $0.int("id")! > $1.int("id")! }
        demo.server.on("getChatHistory") { request in
            let from = request.int("from_message_id") ?? 0, own = request.int("offset") == -1
            let list = all.filter { from == 0 || $0.int("id")! < from || own && $0.int("id")! == from }
            return TDObject("messages", ["total_count": all.count, "messages": list.prefix(page).map(\.fields)])
        }
        demo.server.on("getChatMessageByDate") { request in
            all.first { $0.int("date")! <= request.int("date")! } ?? TDObject("error", ["code": 404, "message": "Not Found"])
        }
    }
    private func run(_ settings: ChatExport.Settings? = nil) async -> ChatExport {
        let export = ChatExport(account: account, chatId: 3001, settings: settings ?? ChatExport.Settings(folder: folder.path), palette: Palette.builtIn("day"))
        await export.run()
        return export
    }
    private func read(_ export: ChatExport, _ name: String) throws -> String { try String(contentsOf: XCTUnwrap(export.folder).appendingPathComponent(name), encoding: .utf8) }
    private func messages(_ export: ChatExport) throws -> [[String: Any]] {
        let root = try JSONSerialization.jsonObject(with: Data(read(export, "result.json").utf8)) as? [String: Any]
        let list = (root?["chats"] as? [String: Any])?["list"] as? [[String: Any]]
        return try XCTUnwrap(list?.first?["messages"] as? [[String: Any]])
    }

    func testAllMessagesOldestFirstOverManyPages() async throws {
        serve((1...250).map { message($0, text("Message \($0)")) }, page: 37)
        let export = await run()
        guard case .completed(let page) = export.update else { return XCTFail("\(export.update)") }
        XCTAssertEqual(page.lastPathComponent, "messages.html")
        XCTAssertEqual(try messages(export).compactMap { $0["id"] as? Int }, Array(1...250))
        let html = try read(export, "messages.html")
        XCTAssertLessThan(try XCTUnwrap(html.range(of: "Message 9\n")).lowerBound, try XCTUnwrap(html.range(of: "Message 210\n")).lowerBound)
        XCTAssertTrue(FileManager.default.fileExists(atPath: export.folder!.appendingPathComponent("css/style.css").path))
        // A second export goes beside the first.
        let second = await run()
        XCTAssertEqual(second.folder?.lastPathComponent, export.folder!.lastPathComponent + "_2")
        // Nothing but reads.
        let asked = Set(demo.server.requests.map(\.type)).subtracting(["getChatHistory", "downloadFile"])
        XCTAssertTrue(asked.isDisjoint(with: ["viewMessages", "openChat", "readAllChatMentions"]), "\(asked)")
    }

    func testPeriod() async throws {
        serve((1...50).map { message($0, text("Message \($0)"), date: $0 * 100) }, page: 7)
        let export = await run(ChatExport.Settings(folder: folder.path, from: 1000, until: 2000))
        XCTAssertEqual(try messages(export).compactMap { $0["id"] as? Int }, Array(10...19))
    }

    /// What an AI tool asks for (McpWriteExports): the newest ones, without what is closed to it.
    func testNewestWithoutTheClosed() async throws {
        serve((1...50).map { message($0, text("Message \($0)")) }, page: 7)
        var settings = ChatExport.Settings(folder: folder.path)
        settings.last = 10
        settings.hides = { ($0.int("id") ?? 0) >> 20 == 49 }
        let export = await run(settings)
        XCTAssertEqual(try messages(export).compactMap { $0["id"] as? Int }, Array(40...48) + [50])
    }

    func testTextIsEscapedAndUnsafeLinksDropped() async throws {
        let words = "<script>alert(1)</script> here"
        serve([message(1, text(words, [["@type": "textEntity", "offset": 0, "length": 8, "type": ["@type": "textEntityTypeBold"]],
                                      ["@type": "textEntity", "offset": 26, "length": 4, "type": ["@type": "textEntityTypeTextUrl", "url": "javascript:alert(1)"]]]))])
        let export = await run(), html = try read(export, "messages.html")
        XCTAssertTrue(html.contains("<strong>&lt;script&gt;</strong>alert(1)&lt;/script&gt; "))
        XCTAssertFalse(html.contains("javascript:alert"))
        XCTAssertEqual(try messages(export)[0]["text"] as? String, words)
    }

    func testProtectedAndSelfDestructingMessagesStay() async throws {
        // As with AlkuGram's "Save in Protected Chats" off.
        let shared = LocalSettings.shared
        LocalSettings.shared = LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent("export-\(UUID().uuidString).json"))
        LocalSettings.shared.set(AlkuGramSwitch.ignoreCopyProtection.key, false)
        defer { LocalSettings.shared = shared }
        serve([message(1, text("open")), message(2, text("protected"), ["can_be_saved": false]),
               message(3, text("timed"), ["self_destruct_type": ["@type": "messageSelfDestructTypeImmediately"]])])
        let export = await run()
        XCTAssertEqual(try messages(export).map { $0["text"] as? String }, ["open"])
    }

    func testFilesKeepTheirNameInsideTheFolderAndTheSizeLimit() async throws {
        let source = folder.appendingPathComponent("source.txt")
        try Data("hello".utf8).write(to: source)
        func document(_ name: String, _ size: Int, _ id: Int) -> [String: Any] {
            ["@type": "messageDocument", "caption": ["@type": "formattedText", "text": "", "entities": [Any]()],
             "document": ["@type": "document", "file_name": name, "document": ["@type": "file", "id": id, "size": size, "local": ["@type": "localFile", "path": source.path, "is_downloading_completed": true]]]]
        }
        serve([message(1, document("../../evil.txt", 5, 9001)), message(2, document("big.bin", 50 << 20, 9002))])
        let export = await run(ChatExport.Settings(sizeLimit: 10 << 20, folder: folder.path)), list = try messages(export)
        XCTAssertEqual(list[0]["file"] as? String, "files/1__.._evil.txt")
        XCTAssertEqual(try read(export, "files/1__.._evil.txt"), "hello")
        XCTAssertNil(list[1]["file"])
    }

    func testCancelLeavesNothingBehind() async throws {
        serve((1...300).map { message($0, text("Message \($0)")) })
        let export = ChatExport(account: account, chatId: 3001, settings: ChatExport.Settings(folder: folder.path))
        var ended = false
        export.onEnd = { ended = true }
        let stop = export.observe { if case .progress(let n, _, _, _) = $0, n > 20 { export.cancel() } }
        await export.run()
        stop()
        XCTAssertTrue(ended)
        XCTAssertNil(export.folder)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("ChatExport_") }, [])
    }

    func testRichMessage() {
        let blocks = DemoServer.article(second: false).objects("blocks")
        let html = ChatExportHtmlWriter.render(blocks)
        for tag in ["<h1>", "<table>", "<details", "<li>", "<blockquote>", "<pre>"] { XCTAssertTrue(html.contains(tag), tag) }
        XCTAssertTrue(ChatExportHtmlWriter.plainText(blocks).contains("Running Loom documents on Linux"))
    }
}

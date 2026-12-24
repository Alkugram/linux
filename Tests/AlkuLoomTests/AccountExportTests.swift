@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

@MainActor
final class AccountExportTests: XCTestCase {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("account-\(UUID().uuidString)")
    var demo: DemoServer!
    var account: Account!
    var failing: Set<Int64> = []

    override func setUp() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        demo = DemoServer()
        demo.log = { _ in }
        account = Account(config: AccountConfig(directory: folder.appendingPathComponent("td"), testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        demo.server.on("loadChats") { _ in TDObject("error", ["code": 404, "message": "Not Found"]) }
        demo.server.on("getChatHistory") { [unowned self] request in
            let chat = request.int("chat_id") ?? 0
            if self.failing.contains(chat) { return TDObject("error", ["code": 400, "message": "CHANNEL_PRIVATE"]) }
            guard (request.int("from_message_id") ?? 0) == 0 else { return TDObject("messages", ["messages": [Any]()]) }
            return TDObject("messages", ["messages": [["@type": "message", "id": Int64(5) << 20, "chat_id": chat, "date": 1_700_000_000, "can_be_saved": true, "sender_id": ["@type": "messageSenderChat", "chat_id": chat],
                                                       "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "Hello \(chat)", "entities": [Any]()]]] as [String: Any]]])
        }
        let user = account.store.users.values.first { $0.id != account.store.myId }!
        demo.server.on("getContacts") { _ in TDObject("users", ["user_ids": [user.id]]) }
        demo.server.on("getActiveSessions") { _ in TDObject("sessions", ["sessions": [["@type": "session", "id": "1", "is_current": true, "application_name": "AlkuGram", "device_model": "<PC>", "last_active_date": 1_700_000_000] as [String: Any]]]) }
        for name in ["getConnectedWebsites", "getSavedAnimations", "getFavoriteStickers", "getChatArchivedStories", "getUserProfilePhotos", "getTopChats"] {
            demo.server.on(name) { _ in TDObject("error", ["code": 400, "message": "none"]) }
        }
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func run(_ sections: AccountExport.Sections, _ format: AccountExport.Format) async -> AccountExport {
        let export = AccountExport(account: account, settings: .init(sections: sections, chats: ChatExport.Settings(media: [], folder: folder.path), format: format), palette: Palette.builtIn("day"))
        export.patience = 0.2
        await export.run()
        return export
    }
    private func json(_ export: AccountExport) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: XCTUnwrap(export.folder).appendingPathComponent("result.json"))) as? [String: Any])
    }

    func testEverythingInBothFormats() async throws {
        let export = await run(AccountExport.Sections(rawValue: 2047), .both)
        guard case let .completed(page) = export.update else { return XCTFail("\(export.update)") }
        XCTAssertEqual(page.lastPathComponent, "export_results.html")
        let index = try String(contentsOf: page, encoding: .utf8), root = try json(export)
        for name in ["personal_information.html", "chats.html", "contacts.html", "sessions.html", "stories.html", "other_data.html"] {
            XCTAssertTrue(index.contains("href=\"\(name)\""), name)
            XCTAssertTrue(FileManager.default.fileExists(atPath: export.folder!.appendingPathComponent(name).path), name)
        }
        XCTAssertTrue(try String(contentsOf: export.folder!.appendingPathComponent("sessions.html"), encoding: .utf8).contains("&lt;PC&gt;"))
        for key in ["personal_information", "contacts", "sessions", "stories", "other_data", "web_sessions"] { XCTAssertNotNil(root[key], key) }
        let chats = try XCTUnwrap((root["chats"] as? [String: Any])?["list"] as? [[String: Any]])
        XCTAssertGreaterThan(chats.count, 3)
        XCTAssertTrue(chats.allSatisfy { ($0["messages"] as? [Any])?.count == 1 })
        // Only reads: nothing is sent, opened or marked.
        let asked = Set(demo.server.requests.map(\.type))
        XCTAssertTrue(asked.allSatisfy { $0.hasPrefix("get") || ["loadChats", "downloadFile"].contains($0) }, "\(asked)")
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: export.folder!.path)[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }

    func testAChatThatFailsIsNamedAndTheRestGoesOn() async throws {
        let first = try XCTUnwrap(account.store.list(.main).compactMap { account.store.chats[$0] }.first { $0.type != "chatTypeSecret" && !$0.raw.bool("has_protected_content") }?.id)
        failing = [first]
        let export = await run([.personalChats, .botChats, .privateGroups, .publicGroups, .privateChannels, .publicChannels], .json)
        guard case let .completed(page) = export.update else { return XCTFail("\(export.update)") }
        XCTAssertEqual(page.lastPathComponent, "result.json")
        XCTAssertEqual(export.failed, [.init(chatId: first, reason: "CHANNEL_PRIVATE")])
        XCTAssertNotNil(try json(export)["chats"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: export.folder!.appendingPathComponent("chats.html").path))
    }

    func testOnlyTheKindsChosen() async throws {
        let export = await run([.botChats], .json)
        let chats = try XCTUnwrap((json(export)["chats"] as? [String: Any])?["list"] as? [[String: Any]])
        XCTAssertTrue(chats.allSatisfy { $0["type"] as? String == "bot_chat" })
        XCTAssertNil(try json(export)["contacts"])
    }

    func testCancellingLeavesNothing() async throws {
        let export = AccountExport(account: account, settings: .init(chats: ChatExport.Settings(media: [], folder: folder.path)))
        _ = export.observe { if case .progress = export.update { export.cancel() } }
        await export.run()
        XCTAssertNil(export.folder)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix("Telegram_Export") })
    }

    // MARK: Encrypted

    private var staging: URL { account.config.directory.appendingPathComponent("alkugram/export-staging") }
    private func zips() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0 != "td" }.sorted() }
    private func encrypted(_ password: ExportPassword) -> AccountExport {
        var settings = AccountExport.Settings(sections: AccountExport.Sections(rawValue: 2047), chats: ChatExport.Settings(media: [], folder: folder.path), format: .both)
        settings.password = password
        let export = AccountExport(account: account, settings: settings, palette: Palette.builtIn("day"))
        export.patience = 0.2
        return export
    }

    func testAnEncryptedExportIsOneFileAndNothingElse() async throws {
        let password = ExportPassword("correct horse battery"), export = encrypted(password)
        var sawPlain = false, encrypting = false
        let stop = export.observe { [unowned self] in
            if case .encrypting = export.update { encrypting = true }
            if zips().contains(where: { !$0.hasPrefix(".") && !$0.hasSuffix(".zip") }) { sawPlain = true }
        }
        await export.run()
        stop()
        guard case let .completed(url) = export.update else { return XCTFail("\(export.update)") }
        XCTAssertEqual(url.pathExtension, "zip")
        XCTAssertEqual(zips(), [url.lastPathComponent])
        XCTAssertTrue(encrypting)
        XCTAssertFalse(sawPlain)
        XCTAssertTrue(password.isEmpty, "wiped")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path), [])
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let data = try Data(contentsOf: url)
        for word in ["Hello", "result.json", "chats/", "html"] { XCTAssertNil(data.range(of: Data(word.utf8)), word) }
    }

    func testAFailureOrCancelLeavesNoCopy() async throws {
        // The folder is gone when the zip is to be written into it: a file is in its place.
        let export = encrypted(ExportPassword("correct horse battery")), blocked = folder.appendingPathComponent("blocked")
        try Data().write(to: blocked)
        var settings = export.settings
        settings.chats.folder = blocked.path
        settings.password = ExportPassword("correct horse battery")
        let failing = AccountExport(account: account, settings: settings)
        failing.patience = 0.2
        await failing.run()
        guard case .failed = failing.update else { return XCTFail("\(failing.update)") }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path), [])
        XCTAssertTrue(settings.password!.isEmpty)
        // Cancelled while it encrypts.
        let stop = export.observe { if case .encrypting = export.update { export.cancel() } }
        await export.run()
        stop()
        if case .completed = export.update { XCTFail("cancelled") }
        XCTAssertEqual(zips(), ["blocked"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: staging.path), [])
        // What a killed run left.
        try Data("x".utf8).write(to: staging.appendingPathComponent("left"))
        ExportPasswordPage.sweep(account)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
    }

    func testThePasswordIsTypedTwice() throws {
        XCTAssertEqual(ExportPasswordPage.problem("short", "short", .shared)?.field, "password")
        XCTAssertEqual(ExportPasswordPage.problem("long enough", "long enouhg", .shared)?.field, "again")
        XCTAssertNil(ExportPasswordPage.problem("long enough", "long enough", .shared))
        XCTAssertFalse("\(ExportPassword("long enough"))".contains("long"))
        for name in ["export.account", "chat.export", "alkugram.export.password"] { _ = try Screens.compile(name, libraries: Screens.declarations(["chatExport", "fullExport", "ui"])) }
    }
}

@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// Downloading, cancelling, opening and saving files of the history on a fake TDLib.
@MainActor
final class HistoryFilesTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var history: ChatHistoryLibrary!
    var files: HistoryFiles!
    var opened: [String] = [], revealed: [String] = []
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("files-\(UUID().uuidString)")

    override func setUp() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: .shared)
        history.loadsFromServer = false
        files = HistoryFiles(account: account, history: history, strings: .shared)
        files.onOpen = { [weak self] in self?.opened.append($0) }
        files.onReveal = { [weak self] in self?.revealed.append($0) }
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    func file(_ id: Int64, done: Int64 = 0, active: Bool = false, path: String = "") -> [String: Any] {
        ["@type": "file", "id": id, "size": 1000, "expected_size": 1000,
         "local": ["@type": "localFile", "path": path, "is_downloading_active": active, "is_downloading_completed": !path.isEmpty, "downloaded_size": done] as [String: Any],
         "remote": ["@type": "remoteFile", "is_uploading_active": false, "uploaded_size": 1000] as [String: Any]]
    }

    func document(_ id: Int64, name: String) -> TDObject {
        TDObject("message", ["id": id, "chat_id": 3001, "date": 1_700_000_000, "is_outgoing": false,
                             "sender_id": ["@type": "messageSenderUser", "user_id": 1001] as [String: Any],
                             "content": ["@type": "messageDocument", "caption": ["@type": "formattedText", "text": ""] as [String: Any],
                                         "document": ["@type": "document", "file_name": name, "mime_type": "", "document": file(id * 10)] as [String: Any]] as [String: Any]])
    }

    func settle(_ done: () -> Bool) async {
        for _ in 0..<200 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    func live(_ id: Int64) -> LoomRecord? {
        for key in history.rows(forMessage: id) {
            if case let .record(row)? = history.presentations[key], case let .record(audio)? = row["audio"], case let .record(live)? = audio["l"] { return live }
        }
        return nil
    }

    func testDownloadShowsProgressAndOpens() async throws {
        account.history.insert([document(7, name: "plan.pdf")])
        history.show(3001)
        XCTAssertEqual(live(7)?["st"]?.asString, "remote")
        XCTAssertEqual(live(7)?["a"]?.asString, "download")
        files.tap("file:3001:7:button")
        await settle { !server.requests("downloadFile").isEmpty }
        XCTAssertEqual(server.requests("downloadFile").first?.int("file_id"), 70)
        account.files.apply(TDObject("updateFile", ["file": file(70, done: 400, active: true)]))
        history.publish()
        XCTAssertEqual(live(7)?["st"]?.asString, "fetching")
        XCTAssertEqual(live(7)?["p"]?.asDouble ?? 0, 0.4, accuracy: 0.001)
        // A second click stops it.
        files.tap("file:3001:7:button")
        await settle { !server.requests("cancelDownloadFile").isEmpty }
        XCTAssertEqual(server.requests("cancelDownloadFile").count, 1)
        history.publish()
        XCTAssertEqual(live(7)?["st"]?.asString, "remote")

        let path = folder.appendingPathComponent("plan.pdf").path
        try "%PDF-1.4".write(toFile: path, atomically: true, encoding: .utf8)
        account.files.apply(TDObject("updateFile", ["file": file(70, done: 1000, path: path)]))
        history.publish()
        XCTAssertEqual(live(7)?["a"]?.asString, "finder")
        XCTAssertEqual(opened, [])
        files.tap("file:3001:7:button")
        XCTAssertEqual(opened, [path])
        files.tap("file:3001:7:folder")
        XCTAssertEqual(revealed, [path])
    }

    func testProgramsAreOnlyShown() throws {
        func make(_ name: String, _ text: String, mode: Int = 0o644) throws -> String {
            let path = folder.appendingPathComponent(name).path
            try text.write(toFile: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: path)
            return path
        }
        XCTAssertTrue(FileOpening.mayOpen(path: try make("a.txt", "hello")))
        XCTAssertFalse(FileOpening.mayOpen(path: try make("a.desktop", "hello")))
        XCTAssertFalse(FileOpening.mayOpen(path: try make("photo.jpg.DESKTOP", "hello")))
        XCTAssertFalse(FileOpening.mayOpen(path: try make("b.txt", "\n# comment\n[Desktop Entry]\nExec=x")))
        XCTAssertFalse(FileOpening.mayOpen(path: try make("c.txt", "#!/bin/sh\n")))
        XCTAssertFalse(FileOpening.mayOpen(path: try make("d.txt", "\u{7F}ELF")))
        XCTAssertFalse(FileOpening.mayOpen(path: try make("e.txt", "hello", mode: 0o755)))
        XCTAssertFalse(FileOpening.mayOpen(path: try make("f.txt", "hello"), name: "f.AppImage"))
        XCTAssertFalse(FileOpening.mayOpen(path: folder.appendingPathComponent("missing.txt").path))
    }

    func testSaveDownloadsFirstAndKeepsTheNameInsideTheFolder() async throws {
        account.history.insert([document(8, name: "../../evil.txt")])
        history.show(3001)
        let message = try XCTUnwrap(account.history.messages(3001).first { $0.id == 8 })
        let source = folder.appendingPathComponent("source.txt").path, target = folder.appendingPathComponent("target.txt").path
        try "text".write(toFile: source, atomically: true, encoding: .utf8)
        var suggested = ""
        files.onSaveDialog = { name, done in suggested = name; done(target) }
        files.save(message)
        XCTAssertEqual(suggested, "evil.txt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: target))
        await settle { !server.requests("downloadFile").isEmpty }
        account.files.apply(TDObject("updateFile", ["file": file(80, done: 1000, path: source)]))
        await settle { FileManager.default.fileExists(atPath: target) }
        XCTAssertEqual(try String(contentsOfFile: target, encoding: .utf8), "text")
    }
}

@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
@testable import TDClient
import XCTest

/// Autosave: what goes into the user's folder, under which names, and that nothing there is ever replaced.
@MainActor
final class AutosaveTests: SecurityTestCase {
    private var autosave: MediaAutosave!
    private var folder: URL!, cache: URL!
    private var saved: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        server.installAutosave()
        server.on("getMessageProperties", TDObject("messageProperties", ["can_be_saved": true]))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("autosave-\(UUID().uuidString)")
        folder = root.appendingPathComponent("out")
        cache = root.appendingPathComponent("cache")
        for place in [folder!, cache!] { try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true) }
        autosave = MediaAutosave(account: account, settings: settings.settings)
        autosave.onSaved = { [unowned self] in saved.append($0) }
        saved = []
    }

    private func turnOn(_ scope: String, videos: Int64 = 100 << 20) {
        _ = server.answer(TDObject("setAutosaveSettings", ["scope": ["@type": scope], "settings": ["@type": "scopeAutosaveSettings", "autosave_photos": true, "autosave_videos": true, "max_video_file_size": videos] as [String: Any]]))
    }
    private func chooseFolder() { settings.settings.set(MediaAutosave.folderKey, folder.path) }

    /// A new message with a file already here.
    private func arrive(_ id: Int64, chat: Int64 = 2001, video: String? = nil, size: Int = 5, outgoing: Bool = false, timer: Bool = false) throws {
        let path = cache.appendingPathComponent("\(id)").path
        try Data("file \(id)".utf8).write(to: URL(fileURLWithPath: path))
        let file: [String: Any] = ["@type": "file", "id": id, "size": size, "local": ["@type": "localFile", "path": path, "is_downloading_completed": true] as [String: Any],
                                   "remote": ["@type": "remoteFile", "unique_id": "u\(id)"] as [String: Any]]
        let content: [String: Any] = video.map { ["@type": "messageVideo", "video": ["@type": "video", "file_name": $0, "video": file] as [String: Any]] }
            ?? ["@type": "messagePhoto", "photo": ["@type": "photo", "sizes": [["@type": "photoSize", "type": "x", "width": 100, "height": 100, "photo": file] as [String: Any]]] as [String: Any]]
        var message: [String: Any] = ["@type": "message", "id": id, "chat_id": chat, "date": 1_766_000_000, "is_outgoing": outgoing, "sender_id": ["@type": "messageSenderUser", "user_id": 2001] as [String: Any], "content": content]
        if timer { message["self_destruct_type"] = ["@type": "messageSelfDestructTypeTimer", "self_destruct_time": 10] as [String: Any] }
        autosave.handle(TDObject("updateNewMessage", ["message": message]))
    }
    private var files: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    func testNothingWithoutAFolderOrARule() async throws {
        turnOn("autosaveSettingsScopePrivateChats")
        try arrive(1)
        await settle()
        XCTAssertTrue(server.requests("getAutosaveSettings").isEmpty)
        chooseFolder()
        try arrive(2, chat: 3001) // groups are off
        await settle("the rules") { !server.requests("getAutosaveSettings").isEmpty }
        await settle()
        XCTAssertEqual(files, [])
    }

    func testWhatIsSaved() async throws {
        turnOn("autosaveSettingsScopePrivateChats", videos: 10 << 20)
        chooseFolder()
        try arrive(1)
        await settle("a photo") { saved.count == 1 }
        XCTAssertEqual(try String(contentsOfFile: saved[0], encoding: .utf8), "file 1")
        try arrive(2, video: "../../trip.mp4")
        await settle("a video") { saved.count == 2 }
        XCTAssertEqual(saved[1], folder.appendingPathComponent("trip.mp4").path)
        try arrive(3, video: "big.mp4", size: 11 << 20)
        try arrive(4, outgoing: true)
        try arrive(5, timer: true)
        try arrive(1) // the same file again
        await settle()
        server.on("getMessageProperties", TDObject("messageProperties", ["can_be_saved": false]))
        try arrive(6)
        await settle()
        XCTAssertEqual(files.count, 2, "\(files)")
    }

    func testNothingOfAHiddenChat() async throws {
        turnOn("autosaveSettingsScopePrivateChats")
        chooseFolder()
        try arrive(1)
        await settle("a photo before") { saved.count == 1 }
        XCTAssertTrue(account.hidden.hide([2001]))
        account.hidden.enter([2001]) // its messages reach the window while the space is open
        try arrive(2)
        await settle()
        XCTAssertEqual(files.count, 1, "\(files)")
    }

    func testAChatsOwnRuleWins() throws {
        let off: [String: Any] = ["@type": "scopeAutosaveSettings", "autosave_photos": false, "autosave_videos": false, "max_video_file_size": 0]
        let on: [String: Any] = ["@type": "scopeAutosaveSettings", "autosave_photos": true, "autosave_videos": true, "max_video_file_size": 100]
        let rules = TDObject("autosaveSettings", ["private_chat_settings": off, "group_settings": off, "channel_settings": on,
                                                  "exceptions": [["@type": "autosaveSettingsException", "chat_id": 2001, "settings": on] as [String: Any], ["@type": "autosaveSettingsException", "chat_id": 4001, "settings": off] as [String: Any]]])
        func saves(_ chat: Int64) throws -> Bool {
            let message = try XCTUnwrap(HistoryMessage(TDObject(["@type": "message", "id": 1, "chat_id": chat, "content": ["@type": "messagePhoto", "photo": ["@type": "photo", "sizes": [Any]()] as [String: Any]] as [String: Any]])))
            return MediaAutosave.saves(message, size: 1, in: account.store.chats[chat], rules)
        }
        XCTAssertTrue(try saves(2001))
        XCTAssertFalse(try saves(2002))
        XCTAssertFalse(try saves(4001))
    }

    func testSafeNames() {
        for (name, photo, safe) in [("../../.bashrc", false, "_.._.bashrc.mp4"), (".hidden.mp4", false, "hidden.mp4"), ("run.desktop", false, "run.desktop.mp4"), ("a/b\\c:d.mov", false, "a_b_c_d.mov"),
                                    ("holiday\u{202E}4pm.exe", false, "holiday_4pm.exe.mp4"), ("line\nbreak.PNG", true, "line_break.png"), ("", true, "photo.jpeg"), ("...", false, "video.mp4")] {
            XCTAssertEqual(MediaAutosave.safeName(name, photo: photo), safe)
        }
        XCTAssertLessThan(MediaAutosave.safeName(String(repeating: "ж", count: 400) + ".mp4", photo: false).utf8.count, 220)
    }

    func testCopyNeverReplaces() throws {
        let source = cache.appendingPathComponent("new").path
        try Data("new".utf8).write(to: URL(fileURLWithPath: source))
        try Data("mine".utf8).write(to: folder.appendingPathComponent("a.mp4"))
        // A link that points nowhere counts as a file too.
        try FileManager.default.createSymbolicLink(atPath: folder.appendingPathComponent("a (2).mp4").path, withDestinationPath: cache.appendingPathComponent("elsewhere").path)
        XCTAssertEqual(try MediaAutosave.copy(source, as: "a.mp4", into: folder.path), folder.appendingPathComponent("a (3).mp4").path)
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("a.mp4"), encoding: .utf8), "mine")
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.appendingPathComponent("elsewhere").path))
        XCTAssertEqual(files, ["a (2).mp4", "a (3).mp4", "a.mp4"], "no part left behind")
        XCTAssertThrowsError(try MediaAutosave.copy(source, as: "a.mp4", into: folder.path + "/none"))
    }

    func testThePage() async throws {
        let view = try page("alkugram.autosave")
        await settle("the settings") { settings.server[MediaAutosave.cacheKey] != nil }
        settings.pickFolder = { [unowned self] in $0(folder.path) }
        settings.perform("alkuAutosave.selectFolder")
        XCTAssertEqual(settings.settings.string(MediaAutosave.folderKey), folder.path)
        settings.perform("alkuAutosave.toggle", [.string("groups"), .string("photos")])
        await settle("one change") { server.requests("setAutosaveSettings").count == 1 }
        let sent = try XCTUnwrap(server.requests("setAutosaveSettings").last)
        XCTAssertEqual(sent.object("scope")?.type, "autosaveSettingsScopeGroupChats")
        XCTAssertEqual(sent.object("settings")?.bool("autosave_photos"), true)
        XCTAssertEqual(sent.object("settings")?.bool("autosave_videos"), false)
        settings.perform("alkuAutosave.forgetFolder")
        XCTAssertNil(settings.settings.string(MediaAutosave.folderKey))
        _ = view
    }
}

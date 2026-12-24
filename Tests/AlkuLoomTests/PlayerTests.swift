@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// The player: what plays after what, and its requests, on a fake TDLib.
@MainActor
final class PlayerTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var history: ChatHistoryLibrary!
    var voice: VoicePlayback!
    var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("player-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: directory, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let strings = Strings(language: "en")
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: strings)
        voice = VoicePlayback(account: account, history: history, strings: strings, settings: LocalSettings(url: directory.appendingPathComponent("settings.json")))
    }

    override func tearDown() async throws {
        voice.stop()
        try? FileManager.default.removeItem(at: directory)
    }

    func settle(_ done: () -> Bool) async { for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) } }

    func message(_ id: Int64, _ type: String = "messageAudio", seconds: Int = 60, path: String = "", once: Bool = false) -> TDObject {
        let file: [String: Any] = ["@type": "file", "id": id + 100, "size": 1000, "expected_size": 1000, "local": ["@type": "localFile", "is_downloading_completed": !path.isEmpty, "path": path, "downloaded_size": 0] as [String: Any]]
        let content: [String: Any] = type == "messageAudio"
            ? ["@type": type, "audio": ["@type": "audio", "title": "Song \(id)", "performer": "", "file_name": "s\(id).mp3", "duration": seconds, "audio": file] as [String: Any]]
            : ["@type": type, "voice_note": ["@type": "voiceNote", "duration": seconds, "voice": file] as [String: Any]]
        var fields: [String: Any] = ["@type": "message", "id": id, "chat_id": 3001, "date": 1000 + Int(id), "is_outgoing": false,
                                     "sender_id": ["@type": "messageSenderUser", "user_id": 2002] as [String: Any], "content": content]
        if once { fields["self_destruct_type"] = ["@type": "messageSelfDestructTypeImmediately"] }
        return TDObject(fields)
    }

    func track(_ id: Int64, _ type: String = "messageAudio") -> PlayerTrack {
        PlayerTrack(chatId: 3001, messageId: id, content: message(id, type).object("content")!, name: "", strings: Strings(language: "en"))!
    }

    func queue(_ type: String = "messageAudio", at: Int64 = 2) -> PlayerQueue {
        let queue = PlayerQueue()
        queue.start([1, 2, 3].map { track($0, type) }, at: "3001:\(at)")
        return queue
    }

    /// A second of a tone the player can decode.
    func sound(_ id: Int64, seconds: Double) throws -> String {
        var t = track(id)
        t.duration = seconds
        return try XCTUnwrap(DemoSound.file(for: t))
    }

    // MARK: The queue

    func testSongsGoToTheNewerOneAndRound() {
        let q = queue()
        q.next()
        XCTAssertEqual(q.current?.messageId, 3, "next is newer")
        q.next()
        XCTAssertEqual(q.current?.messageId, 1, "and round")
        q.previous()
        XCTAssertEqual(q.current?.messageId, 3)
        q.order = .reversed
        q.next()
        XCTAssertEqual(q.current?.messageId, 2)
    }

    func testVoicesStopAtTheEnds() {
        let q = queue("messageVoiceNote", at: 3)
        XCTAssertFalse(q.nextEnabled)
        XCTAssertFalse(q.next())
        XCTAssertTrue(q.previousEnabled)
        XCTAssertEqual(q.finished(), .stop)
        q.previous()
        XCTAssertEqual(q.finished(), .play)
        XCTAssertEqual(q.current?.messageId, 3)
    }

    func testTheEndFollowsOrderAndRepeat() {
        let q = queue(at: 3)
        XCTAssertEqual(q.finished(), .stop, "the newest is the last one")
        q.repeats = .circle
        XCTAssertEqual(q.finished(), .play)
        XCTAssertEqual(q.current?.messageId, 1)
        q.repeats = .one
        XCTAssertEqual(q.finished(), .play)
        XCTAssertEqual(q.current?.messageId, 1)
    }

    func testRandomPlaysEachOnceAndGoesBack() {
        let q = queue(at: 1)
        q.order = .random
        var heard: [Int64] = [1]
        while q.finished() == .play { heard.append(q.current!.messageId); XCTAssertLessThan(heard.count, 9) }
        XCTAssertEqual(heard.sorted(), [1, 2, 3])
        q.previous()
        XCTAssertEqual(q.current?.messageId, heard[1])
    }

    func testMergingKeepsWhatPlays() {
        let q = queue()
        q.merge([track(0), track(5), track(4, "messageVoiceNote")])
        XCTAssertEqual(q.tracks.map(\.messageId), [5, 3, 2, 1, 0], "voices are another list")
        XCTAssertEqual(q.current?.messageId, 2)
        XCTAssertFalse(q.remove([3]))
        XCTAssertEqual(q.current?.messageId, 2)
        XCTAssertTrue(q.remove([2]))
    }

    // MARK: Playing

    func testAFileIsDownloadedOnlyWhenPlayedAndTheRestOfTheChatIsFound() async throws {
        let path = try sound(2, seconds: 30)
        account.history.insert([message(2)])
        server.on("downloadFile", TDObject(["@type": "file", "id": 102, "local": ["@type": "localFile", "is_downloading_completed": true, "path": path] as [String: Any]]))
        server.on("searchChatMessages", TDObject(["@type": "foundChatMessages", "total_count": 3, "messages": [message(3).fields, message(2).fields, message(1).fields], "next_from_message_id": 0]))
        XCTAssertTrue(server.requests.isEmpty)
        var started: [Int64] = []
        voice.onStart = { _, id in started.append(id) }
        voice.toggle(chatId: 3001, messageId: 2)
        XCTAssertEqual(voice.status, .loading)
        await settle { voice.status == .playing && voice.queue.tracks.count == 3 }
        XCTAssertEqual(voice.status, .playing)
        XCTAssertEqual(started, [2])
        XCTAssertEqual(voice.queue.tracks.map(\.messageId), [3, 2, 1])
        let schema = try XCTUnwrap(TDSchema.shared)
        for request in server.requests { XCTAssertEqual(schema.problems(request), [], request.type) }
        XCTAssertEqual(server.requests("searchChatMessages").first?.object("filter")?.type, "searchMessagesFilterAudio")
        voice.handle(TDObject("updateDeleteMessages", ["chat_id": 3001, "message_ids": [2], "is_permanent": true, "from_cache": false]))
        XCTAssertEqual(voice.status, .stopped, "the playing message was deleted")
    }

    func testClickingWhileItLoadsCancelsTheDownload() async {
        account.history.insert([message(2)])
        voice.toggle(chatId: 3001, messageId: 2)
        voice.toggle(chatId: 3001, messageId: 2)
        XCTAssertEqual(voice.status, .stopped)
        XCTAssertEqual(server.requests("cancelDownloadFile").first?.int("file_id"), 102)
        await settle { false }
        XCTAssertEqual(voice.status, .stopped, "its answer changes nothing")
    }

    func testAOneTimeVoicePlaysAlone() throws {
        let path = try sound(2, seconds: 30)
        account.history.insert([message(1, "messageVoiceNote", path: path), message(2, "messageVoiceNote", path: path, once: true), message(3, "messageVoiceNote", path: path)])
        voice.toggle(chatId: 3001, messageId: 2)
        XCTAssertEqual(voice.queue.tracks.map(\.messageId), [2])
        XCTAssertTrue(server.requests("searchChatMessages").isEmpty)
        voice.toggle(chatId: 3001, messageId: 1)
        XCTAssertEqual(voice.queue.tracks.map(\.messageId), [3, 1], "and is not in the others' list")
    }

    func testSpeedAndVolumeAreKeptApart() throws {
        let path = try sound(2, seconds: 30)
        account.history.insert([message(1, "messageVoiceNote", path: path), message(2, path: path)])
        voice.toggle(chatId: 3001, messageId: 1)
        voice.rate = 1.7
        voice.toggle(chatId: 3001, messageId: 2)
        XCTAssertEqual(voice.rate, 1, "songs have their own speed")
        voice.volume = 0.3
        voice.toggleMute()
        XCTAssertEqual(voice.volume, 0)
        voice.toggleMute()
        XCTAssertEqual(voice.volume, 1)
        voice.toggle(chatId: 3001, messageId: 1)
        XCTAssertEqual(voice.rate, 1.7)
    }

    func testTheNextSongFollowsAtTheEnd() async throws {
        let short = try sound(71, seconds: 1), long = try sound(72, seconds: 30)
        account.history.insert([message(1, seconds: 1, path: short), message(2, path: long)])
        voice.toggle(chatId: 3001, messageId: 1)
        await settle { voice.playing?.messageId == 2 }
        XCTAssertEqual(voice.playing?.messageId, 2)
        XCTAssertEqual(voice.status, .playing)
    }

    // MARK: A profile's songs

    private func playerBar() throws -> PlayerBar {
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        return PlayerBar(playback: voice, strings: Strings(language: "en"), palette: { palette }, icons: IconStore(palette: palette, scale: 1), scale: 1)
    }

    private func song(_ id: Int64) -> TDObject { message(id).object("content")!.object("audio")! }

    func testAProfilesSongsPlayInItsOrder() async throws {
        for id in 1...3 { try Data(contentsOf: URL(fileURLWithPath: sound(Int64(id), seconds: 5))).write(to: directory.appendingPathComponent("p\(id).wav")) }
        voice.demoFile = { [directory] in directory!.appendingPathComponent("p\(-$0.messageId - 100).wav").path }
        server.on("getUserProfileAudios", TDObject("audios", ["total_count": 3, "audios": [1, 2, 3].map { song($0).fields }]))
        voice.toggleProfile(2002, first: song(1))
        XCTAssertEqual(voice.track?.title, "Song 1")
        await settle { voice.queue.tracks.count == 3 }
        XCTAssertEqual(server.requests("getUserProfileAudios").first?.int("user_id"), 2002)
        XCTAssertTrue(server.requests("searchChatMessages").isEmpty, "they are in no chat")
        XCTAssertEqual(voice.track?.title, "Song 1", "what plays goes on")
        voice.next()
        XCTAssertEqual(voice.track?.title, "Song 2")
        voice.previous()
        XCTAssertEqual(voice.track?.title, "Song 1")
        // The playlist names the owner and has the profile's order; nothing there can be moved.
        let bar = try playerBar()
        guard case let .record(list) = bar.record("tracks") else { return XCTFail("no list") }
        XCTAssertEqual(list["mode"]?.asString, "profile")
        XCTAssertEqual(list["items"]?.asList?.compactMap { if case let .record(row) = $0 { return row["title"]?.asString }; return nil }, ["Song 1", "Song 2", "Song 3"])
        XCTAssertEqual(list["movable"]?.isTruthy, false)
        // A new song in the chat with them is not one of the profile's.
        voice.handle(TDObject("updateNewMessage", ["message": { var m = message(9).fields; m["chat_id"] = 2002; return m }()]))
        XCTAssertEqual(voice.queue.tracks.count, 3)
        // The row again: pause.
        voice.toggleProfile(2002, first: song(1))
        XCTAssertEqual(voice.status, .paused)
    }

    func testMyOwnSongsCanBeMovedAndTakenOut() async throws {
        let me = try XCTUnwrap(account.store.myId)
        voice.loadsFromServer = false
        let path = try sound(1, seconds: 5)
        voice.demoFile = { _ in path }
        voice.toggleProfile(me, first: song(1))
        let bar = try playerBar()
        guard case let .record(list) = bar.record("tracks") else { return XCTFail("no list") }
        XCTAssertEqual(list["mode"]?.asString, "own")
        XCTAssertEqual(list["movable"]?.isTruthy, true)
        XCTAssertEqual(bar.record("savedIds").asList?.map(\.text), ["101"])
    }
}

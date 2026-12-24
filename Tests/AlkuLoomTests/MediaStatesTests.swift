@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUICore
import TDClient
import XCTest

/// Pictures, videos and video messages that wait, load, are being sent or play with their sound.
@MainActor
final class MediaStatesTests: XCTestCase {
    var folder: URL!
    var server: FakeTDServer!
    var account: Account!
    var history: ChatHistoryLibrary!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("media-states-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: Strings(language: "en"))
        history.loadsFromServer = false
        history.showsWaitingFiles = true
        history.width = 900
        Demo.mediaStates(account)
        history.show(3001)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    func row(_ id: Int64) throws -> LoomRecord {
        guard case let .record(fields)? = history.presentations[try XCTUnwrap(history.rows(forMessage: id).first)] else { throw XCTSkip("no record") }
        return fields
    }
    func cell(_ id: Int64, _ index: Int = 0) throws -> LoomRecord { try cells(id)[index] }
    func cells(_ id: Int64) throws -> [LoomRecord] { (try row(id)["cells"]?.asList ?? []).compactMap { if case let .record(c) = $0 { return c }; return nil } }
    func label(_ id: Int64, _ part: String) throws -> [String] {
        (try row(id)["parts"]?.asList ?? []).compactMap { if case let .record(p) = $0, p["k"]?.asString?.hasPrefix(part) == true { return Self.text(p["s"]) }; return nil }
    }
    static func text(_ spans: Value?) -> String {
        (spans?.asList ?? []).map { value in
            if case .list = value { return text(value) }
            guard case let .record(span) = value else { return "" }
            return span["t"]?.asString ?? span["text"]?.asString ?? span["s"]?.asString ?? text(span["spans"])
        }.joined()
    }

    func testAVideoThatCanBeWatchedWhileItLoadsKeepsItsPlayButton() throws {
        let waiting = try cell(50_901), loading = try cell(50_902)
        XCTAssertEqual(waiting["ps"]?.asString, "play")
        XCTAssertEqual(loading["ps"]?.asString, "play")
        guard case let .record(a)? = waiting["acc"], case let .record(b)? = loading["acc"] else { return XCTFail("no labels") }
        XCTAssertEqual(a["di"]?.asString, "icon.videoDownload")
        XCTAssertEqual(a["h"]?.asDouble, 36)
        XCTAssertEqual(b["ring"]?.asBool, true)
        XCTAssertEqual(try XCTUnwrap(b["rp"]?.asDouble), 7.0 / 24, accuracy: 0.001)
        // Its label's button loads it, the rest opens it.
        let k = try XCTUnwrap(history.rows(forMessage: 50_901).first), x = waiting["x"]?.asDouble ?? 0, y = waiting["y"]?.asDouble ?? 0
        XCTAssertEqual(history.target(row: k, at: CGPoint(x: x + 20, y: y + 20)), "file:3001:50901:button")
        XCTAssertEqual(history.target(row: k, at: CGPoint(x: x + 200, y: y + 120)), "media:3001:50901")
    }

    func testAVideoThatMustBeWholeShowsItsLoading() throws {
        XCTAssertEqual(try cell(50_903)["ps"]?.asString, "remote")
        let loading = try cell(50_904)
        XCTAssertEqual(loading["ps"]?.asString, "fetching")
        XCTAssertEqual(try XCTUnwrap(loading["pp"]?.asDouble), 15.0 / 24, accuracy: 0.001)
        let messages = account.history.messages(3001)
        XCTAssertTrue(history.waitsForFile(try XCTUnwrap(messages.first { $0.id == 50_903 })))
        XCTAssertFalse(history.waitsForFile(try XCTUnwrap(messages.first { $0.id == 50_901 })))
    }

    func testWhatIsBeingSentShowsHowFarItIs() throws {
        XCTAssertEqual(try cell(50_905)["ps"]?.asString, "fetching")
        XCTAssertEqual(try XCTUnwrap(cell(50_905)["pp"]?.asDouble), 9.0 / 24, accuracy: 0.001)
        // A photo's last part is the server's work.
        XCTAssertEqual(try XCTUnwrap(cell(50_906)["pp"]?.asDouble), 0.5 * 0.85, accuracy: 0.001)
        XCTAssertTrue(history.hasMediaTransfers, "the rows are drawn again as it goes on")
    }

    func testAnAlbumsCirclesAreSmaller() throws {
        XCTAssertEqual(try cells(50_907).compactMap { $0["pd"]?.asDouble }, [30, 30, 30])
        XCTAssertEqual(try cell(50_903)["pd"]?.asDouble, 40)
    }

    func testAVideoMessageWaitsAndLoads() throws {
        guard case let .record(a)? = try row(50_910)["audio"], case let .record(waiting)? = a["l"],
              case let .record(b)? = try row(50_911)["audio"], case let .record(loading)? = b["l"] else { return XCTFail("no round video") }
        XCTAssertEqual(waiting["st"]?.asString, "remote")
        XCTAssertEqual(waiting["d"]?.asString, "00:14")
        XCTAssertEqual(waiting["unread"]?.asBool, true)
        XCTAssertEqual(loading["st"]?.asString, "fetching")
        // Its words are in the service text's colour, which can be read on a light background.
        XCTAssertEqual(a["pt"]?.asString, history.serviceText.hex)
    }

    func testAPlayingVideoMessageShowsItsTimeOnARing() async throws {
        let track = PlayerTrack(chatId: 3001, messageId: 7, content: TDObject(["@type": "messageVideoNote", "video_note": ["@type": "videoNote", "duration": 20, "length": 240,
            "video": ["@type": "file", "id": 9] as [String: Any]] as [String: Any]]), name: "", strings: Strings(language: "en"))
        let sound = try XCTUnwrap(DemoSound.file(for: XCTUnwrap(track)))
        account.history.insert([TDObject(["@type": "message", "id": 50_950, "chat_id": 3001, "date": Int(Date().timeIntervalSince1970), "is_outgoing": false,
            "sender_id": ["@type": "messageSenderUser", "user_id": 2002] as [String: Any],
            "content": ["@type": "messageVideoNote", "is_viewed": true, "video_note": ["@type": "videoNote", "duration": 20, "length": 240,
                "video": ["@type": "file", "id": 50_951, "size": 10, "local": ["@type": "localFile", "is_downloading_completed": true, "path": sound] as [String: Any]] as [String: Any]] as [String: Any]] as [String: Any]])])
        history.show(3001)
        let voice = VoicePlayback(account: account, history: history, strings: Strings(language: "en"), settings: LocalSettings(url: folder.appendingPathComponent("settings.json")))
        defer { voice.stop() }
        var live: LoomRecord?
        let key = "\(try XCTUnwrap(history.rows(forMessage: 50_950).first))"
        voice.onLive = { if case let .record(rows) = $0, case let .record(row)? = rows[key] { live = row } else { live = nil } }
        voice.toggle(chatId: 3001, messageId: 50_950)
        for _ in 0..<300 where (live?["ring"]?.asDouble ?? 0) < 0.05 { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertGreaterThan(live?["ring"]?.asDouble ?? 0, 0.049)
        XCTAssertEqual(live?["mute"]?.asBool, false)
        XCTAssertEqual(live?["d"]?.asString, "00:01")
        XCTAssertGreaterThan(voice.sound(of: "3001:50950") ?? 0, 0.9, "the picture keeps to it")
        voice.togglePause()
        XCTAssertEqual(live?["mute"]?.asBool, true)
        XCTAssertEqual(live?["ringForce"]?.asBool, true, "the ring stays")
        voice.stop()
        XCTAssertNil(voice.sound(of: "3001:50950"))
    }

    func testOneTimeMessagesHaveTheirMark() throws {
        for id: Int64 in [50_912, 50_913] {
            guard case let .record(audio)? = try row(id)["audio"], case let .record(live)? = audio["l"] else { return XCTFail("\(id)") }
            XCTAssertEqual(live["badge"]?.asBool, true, "\(id)")
            XCTAssertNotNil(history.image(live["bi"]?.asString ?? ""), "\(id)")
        }
        guard case let .record(round)? = try row(50_913)["audio"] else { return }
        XCTAssertNotEqual(round["spoiler"]?.asString, "", "and a video is covered")
    }

    func testASongAndAVoiceMessageBeingSentShowTheirProgress() throws {
        let files = HistoryFiles(account: account, history: history, strings: Strings(language: "en"))
        var live: [String: Value] = [:]
        files.onLive = { live = $0 }
        files.publish()
        for (id, part) in [(Int64(50_914), 0.25), (50_915, 1.0 / 3)] {
            guard case let .record(record)? = live["\(try XCTUnwrap(history.rows(forMessage: id).first))"] else { XCTFail("\(id)"); continue }
            XCTAssertEqual(record["st"]?.asString, "fetching")
            XCTAssertEqual(try XCTUnwrap(record["p"]?.asDouble), part, accuracy: 0.01)
        }
    }

    /// chatReadMarkServiceOverlayBubble1: white marks could not be seen on a light background.
    func testAStickersMarksHaveTheTimesColour() throws {
        account.history.insert([TDObject(["@type": "message", "id": 50_960, "chat_id": 3001, "date": Int(Date().timeIntervalSince1970), "is_outgoing": true,
            "sender_id": ["@type": "messageSenderUser", "user_id": 1000] as [String: Any],
            "content": ["@type": "messageDice", "emoji": "🎲", "value": 3] as [String: Any]])])
        history.show(3001)
        let names = Self.names(.record(try row(50_960))).filter { $0.hasPrefix("icon.overlay") }
        XCTAssertFalse(names.isEmpty)
        XCTAssertTrue(names.allSatisfy { $0.hasSuffix("@" + history.serviceText.hex) }, "\(names)")
    }
    static func names(_ value: Value) -> [String] {
        switch value {
        case let .string(s): return [s]
        case let .list(items): return items.flatMap(names)
        case let .record(r): return r.values.flatMap(names)
        default: return []
        }
    }

    /// Without a picture behind the chat a bot's buttons had no fill at all (ReplyMarkupNode: grayForeground, text).
    func testButtonsAndReactionsOverAPlainBackground() throws {
        history.serviceColors = { (RGBA(hex: 0xEFEFF3), .black) }
        let markup: [String: Any] = ["@type": "replyMarkupInlineKeyboard", "rows": [[["@type": "inlineKeyboardButton", "text": "One",
            "type": ["@type": "inlineKeyboardButtonTypeCallback", "data": ""] as [String: Any]] as [String: Any]]]]
        account.history.insert([TDObject(["@type": "message", "id": 50_970, "chat_id": 3001, "date": Int(Date().timeIntervalSince1970), "is_outgoing": false,
            "sender_id": ["@type": "messageSenderUser", "user_id": 2002] as [String: Any], "reply_markup": markup,
            "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "Pick"] as [String: Any]] as [String: Any]])])
        func fill() throws -> String? {
            history.show(3001)
            for case let .record(row) in history.presentations.values {
                if case let .record(button)? = row["x5"]?.asList?.first { return button["c"]?.asString }
            }
            return nil
        }
        history.isPlainWallpaper = { true }
        XCTAssertFalse(history.overWallpaper)
        XCTAssertEqual(try fill(), history.palette["grayForeground"].hex)
        history.isPlainWallpaper = { false }
        XCTAssertEqual(try fill(), RGBA(hex: 0xEFEFF3).hex)
    }

    /// ChatLoomDrawnVisualVideo.accessoryText: a video that plays in its message counts down.
    func testAPlayingVideoTellsTheTimeLeft() {
        let label = VideoTimeLeftLayer()
        label.show(VideoTimeLeftLayer.name("/a.mp4", seconds: 65), scale: 2)
        XCTAssertEqual(label.shown, "01:05")
        XCTAssertFalse(label.follow("/b.mp4", at: 3, of: 9), "another video")
        XCTAssertTrue(label.follow("/a.mp4", at: 3.2, of: 65))
        XCTAssertEqual(label.shown, "01:01")
        XCTAssertFalse(label.follow("/a.mp4", at: 3.3, of: 65), "the same second")
        XCTAssertGreaterThan(label.pill.frame.width, 30)
        XCTAssertEqual(label.pill.frame.height, 18)
    }

    func testTheCornersOfTheWindow() {
        let size = CGSize(width: 1000, height: 800)
        XCTAssertEqual(RoundPipPlace().point(in: size), CGPoint(x: 780, y: 130))
        XCTAssertEqual(RoundPipPlace(right: false, top: false).point(in: size), CGPoint(x: 20, y: 500))
        XCTAssertEqual(RoundPipPlace().outside(of: size).x, 1000)
        XCTAssertEqual(RoundPipPlace.nearest(to: CGPoint(x: 100, y: 500), in: size), RoundPipPlace(right: false, top: false))
        XCTAssertEqual(RoundPipPlace.opacity(x: 900, in: 1000), 0.5)
        XCTAssertEqual(RoundPipPlace.opacity(x: -150, in: 1000), 0.25)
        XCTAssertEqual(RoundPipPlace.opacity(x: 400, in: 1000), 1)
    }
}

private extension Value {
    var asBool: Bool? { if case let .bool(value) = self { value } else { nil } }
}

@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// The composer against a fake TDLib: what each way of sending asks for, and that every request fits td_api.tl.
final class ComposerTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var pane: ChatPaneLibrary!
    /// The field's text.
    var draft: String {
        get { pane.field.text }
        set { pane.field.set(newValue) }
    }
    let chat: Int64 = 2001

    override func setUpWithError() throws {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        client.deliver = { $0() }
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("composer-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        for update in Demo.updates() { account.store.apply(update) }
        for message in Demo.messages() { account.history.insert([message]) }
        pane = ChatPaneLibrary(account: account, avatars: Avatars(account: account, palette: try XCTUnwrap(Palette.builtIn("day")), scale: 1), strings: Strings.shared)
        pane.show(chat)
        server.reset()
    }

    func sent(_ type: String = "sendMessage") -> [TDObject] { server.requests.filter { $0.type == type } }

    func assertFits(file: StaticString = #filePath, line: UInt = #line) throws {
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl", file: file, line: line)
        for request in server.requests { XCTAssertEqual(schema.problems(request), [], file: file, line: line) }
    }

    func testSendingKeepsReplyTopicAndEntities() throws {
        pane.setPlace(.topic(.thread(9)))
        pane.setReply(77)
        let bold = TDObject("textEntity", ["offset": 1, "length": 2, "type": ["@type": "textEntityTypeBold"]])
        pane.field.set(FormattedText(" hi there", entities: [bold]))
        XCTAssertTrue(pane.submit { $0.silent = true })
        let request = try XCTUnwrap(sent().first)
        XCTAssertEqual(request.object("reply_to")?.int("message_id"), 77)
        XCTAssertEqual(request.object("topic_id")?.int("message_thread_id"), 9)
        XCTAssertEqual(request.object("options")?.bool("disable_notification"), true)
        let text = request.object("input_message_content")?.object("text")
        XCTAssertEqual(text?.string("text"), "hi there")
        XCTAssertEqual(text?.objects("entities").first?.int("offset"), 0)
        XCTAssertEqual(draft, "")
        XCTAssertNil(pane.replyTo)
        try assertFits()
    }

    func custom(_ content: FormattedText) -> [[Int64]] {
        content.entities.map { [$0.int("offset") ?? -1, $0.int("length") ?? -1, $0.object("type")?.int("custom_emoji_id") ?? 0] }
    }

    func testCustomEmojiGoInAtTheCaret() throws {
        pane.setReply(77)
        pane.field.insert("ab")
        pane.field.selection = 1..<1
        pane.field.insert(customEmoji: 11, alt: "⭐")
        pane.field.insert(customEmoji: 12, alt: "⭐")
        pane.field.selection = 2..<2
        pane.field.insert(customEmoji: 13, alt: "⭐")
        XCTAssertEqual(draft, "a⭐⭐⭐b")
        XCTAssertEqual(custom(pane.field.content), [[1, 1, 11], [2, 1, 13], [3, 1, 12]], "between two of the same look")
        pane.field.selection = 0..<0
        pane.field.insert("x")
        XCTAssertEqual(custom(pane.field.content), [[2, 1, 11], [3, 1, 13], [4, 1, 12]])
        // A draft keeps them, and tells one from another of the same look.
        let kept = ChatDraft(pane.field.content), read = ChatDraft(TDObject(try XCTUnwrap(kept.td())))
        XCTAssertEqual(kept, read)
        XCTAssertEqual(custom(read.content), custom(pane.field.content))
        XCTAssertNotEqual(ChatDraft(FormattedText("⭐", entities: [TDObject("textEntity", ["offset": 0, "length": 1, "type": ["@type": "textEntityTypeCustomEmoji", "custom_emoji_id": "1"]])])),
                          ChatDraft(FormattedText("⭐", entities: [TDObject("textEntity", ["offset": 0, "length": 1, "type": ["@type": "textEntityTypeCustomEmoji", "custom_emoji_id": "2"]])])))
        XCTAssertTrue(pane.submit())
        let request = try XCTUnwrap(sent().first)
        XCTAssertEqual(request.object("reply_to")?.int("message_id"), 77)
        XCTAssertEqual(custom(FormattedText(request.object("input_message_content")?.object("text"))), [[2, 1, 11], [3, 1, 13], [4, 1, 12]])
        XCTAssertTrue(pane.field.content.entities.isEmpty)
        try assertFits()
    }

    func testCustomEmojiSurviveAnEditAndGoWithTheirText() throws {
        let heart = TDObject("textEntity", ["offset": 3, "length": 2, "type": ["@type": "textEntityTypeCustomEmoji", "custom_emoji_id": "12"]])
        account.history.insert([TDObject(["@type": "message", "id": 990_001, "chat_id": chat, "date": 1, "is_outgoing": true, "sender_id": ["@type": "messageSenderUser", "user_id": account.store.myId ?? 1],
                                          "content": ["@type": "messageText", "text": FormattedText("hi ❤️", entities: [heart]).td] as [String: Any]] as [String: Any])])
        pane.onEditDraft = { [unowned self] in if let text = $0 { pane.field.set(text) } }
        pane.setEdit(990_001)
        XCTAssertEqual(custom(pane.field.content), [[3, 2, 12]])
        pane.field.selection = 0..<0
        pane.field.insert("oh ")
        XCTAssertTrue(pane.submit())
        let edit = try XCTUnwrap(sent("editMessageText").first)
        XCTAssertEqual(custom(FormattedText(edit.object("input_message_content")?.object("text"))), [[6, 2, 12]])
        try assertFits()
        // Half an emoji is no custom emoji.
        XCTAssertTrue(FormattedText("hi ❤️", entities: [heart]).edited(to: "hi ❤").entities.isEmpty)
    }

    func testLongTextIsSeveralMessagesOneReply() throws {
        account.store.apply(TDObject("updateOption", ["name": "message_text_length_max", "value": ["@type": "optionValueInteger", "value": "100"]]))
        pane.setPlace(.topic(.forum(3)))
        pane.setReply(77)
        pane.field.set(Array(repeating: "word", count: 50).joined(separator: " "))
        pane.submit()
        XCTAssertEqual(sent().count, 3)
        XCTAssertEqual(sent().map { $0.object("reply_to") != nil }, [true, false, false])
        XCTAssertTrue(sent().allSatisfy { $0.object("topic_id")?.int("forum_topic_id") == 3 })
        try assertFits()
    }

    func testRefusedSendKeepsTextAndReply() {
        pane.setReply(77)
        pane.field.set("wait")
        pane.mayWrite = { _, _ in false }
        XCTAssertFalse(pane.submit())
        XCTAssertEqual(draft, "wait")
        XCTAssertEqual(pane.replyTo, 77)
        XCTAssertEqual(sent().count, 0)
    }

    // MARK: Media

    func file(_ name: String, _ data: Data = Data("hello".utf8)) throws -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("composer-files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.appendingPathComponent(name).path
        try data.write(to: URL(fileURLWithPath: path))
        return path
    }

    /// A photo of w × h pixels, as our own JPEG writer makes it.
    func photo(_ name: String, _ w: Int, _ h: Int) throws -> OutgoingFile {
        let picture = OutgoingFile.Picture(pixels: [UInt8](repeating: 200, count: w * h * 4), width: w, height: h, turned: false)
        let written = try XCTUnwrap(OutgoingFile.write(picture, quality: 90))
        return try XCTUnwrap(OutgoingFile(path: try file(name, Data(contentsOf: URL(fileURLWithPath: written)))))
    }

    /// A WAV of silence.
    func song(_ name: String, seconds: Int) throws -> OutgoingFile {
        func bytes(_ v: Int, _ n: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) }) }
        let size = 8000 * seconds
        var data = Data("RIFF".utf8) + bytes(36 + size, 4) + Data("WAVEfmt ".utf8) + bytes(16, 4) + bytes(1, 2) + bytes(1, 2)
        data += bytes(8000, 4) + bytes(8000, 4) + bytes(1, 2) + bytes(8, 2) + Data("data".utf8) + bytes(size, 4) + Data(repeating: 128, count: size)
        return try XCTUnwrap(OutgoingFile(path: try file(name, data)))
    }

    func types(_ batches: [[[String: Any]]]) -> [[String]] { batches.map { $0.map { ($0["@type"] as! String).replacingOccurrences(of: "inputMessage", with: "") } } }
    func captions(_ batches: [[[String: Any]]]) -> [[String?]] { batches.map { $0.map { ($0["caption"] as? [String: Any])?["text"] as? String } } }

    func testAlbumsOfTenWithTheCaptionOnTheFirstPhoto() throws {
        var media = OutgoingMedia(try (0..<12).map { try photo("p\($0).jpg", 40, 30) })
        media.files[1].spoiler = true
        media.caption = FormattedText("look")
        media.captionAbove = true
        let batches = media.batches()
        XCTAssertEqual(batches.map(\.count), [10, 2])
        XCTAssertEqual(captions(batches)[0][0], "look")
        XCTAssertEqual(captions(batches).flatMap { $0 }.compactMap { $0 }.count, 1)
        XCTAssertEqual(batches[0].map { $0["has_spoiler"] as? Bool ?? false }.filter { $0 }.count, 1)
        pane.setPlace(.topic(.forum(4)))
        pane.setReply(77)
        XCTAssertTrue(pane.send(batches) { $0.schedule = .whenOnline })
        let albums = sent("sendMessageAlbum")
        XCTAssertEqual(albums.count, 2)
        XCTAssertEqual(albums.map { $0.object("reply_to") != nil }, [true, false])
        XCTAssertTrue(albums.allSatisfy { $0.object("topic_id")?.int("forum_topic_id") == 4 && $0.object("options")?.object("scheduling_state") != nil })
        try assertFits()
    }

    func testBigPhotosAreMadeSmaller() throws {
        let big = try photo("big.jpg", 3000, 1500)
        XCTAssertEqual([big.width, big.height], [3000, 1500])
        for (large, width) in [(false, 1280), (true, 2560)] {
            let input = try XCTUnwrap(big.content(asMedia: true, large: large)["photo"] as? [String: Any])
            XCTAssertEqual(input["width"] as? Int, width)
            let path = try XCTUnwrap((input["photo"] as? [String: Any])?["path"] as? String)
            XCTAssertEqual(OutgoingFile(path: path)?.width, width)
        }
        let small = try photo("small.jpg", 300, 200)
        let input = try XCTUnwrap(small.content(asMedia: true, large: false)["photo"] as? [String: Any])
        XCTAssertEqual((input["photo"] as? [String: Any])?["path"] as? String, small.path, "sent as it is")
        XCTAssertEqual(try photo("thin.jpg", 600, 10).kind, .file, "too narrow for a photo")
    }

    func testFilesSongsAndText() throws {
        let files = [try photo("a.jpg", 40, 30), try song("b.wav", seconds: 3), try XCTUnwrap(OutgoingFile(path: try file("c.txt")))]
        XCTAssertEqual(files.map(\.kind), [.photo, .audio, .file])
        XCTAssertEqual(files[1].duration, 3)
        XCTAssertFalse(OutgoingMedia.canGroup(files, asMedia: false))
        var media = OutgoingMedia(files)
        media.asMedia = false
        media.grouped = false
        media.caption = FormattedText("text")
        XCTAssertEqual(types(media.batches()), [["Text"], ["Document"], ["Audio"], ["Document"]])
        // Grouped: only what Telegram takes together shares an album.
        media.grouped = true
        media.asMedia = true
        XCTAssertEqual(types(media.batches()), [["Photo"], ["Audio"], ["Document"]])
        XCTAssertEqual(captions(media.batches()), [["text"], [nil], [nil]])
        media.files = [files[2], files[2]]
        XCTAssertEqual(captions(media.batches()), [[nil, "text"]], "files show it under the last one")
        XCTAssertTrue(pane.send(media.batches()))
        try assertFits()
        XCTAssertNil(OutgoingFile(path: NSTemporaryDirectory()), "a folder")
        XCTAssertNil(OutgoingFile(path: try file("empty", Data())))
    }

    func testPaidMediaIsOneMessageOrNothing() throws {
        let photos = [try photo("a.jpg", 40, 30), try photo("b.jpg", 30, 40)]
        var media = OutgoingMedia(photos)
        media.price = 150
        media.caption = FormattedText("text")
        media.captionAbove = true
        let batches = media.batches()
        XCTAssertEqual(types(batches), [["PaidMedia"]])
        let message = TDObject(batches[0][0])
        XCTAssertEqual(message.int("star_count"), 150)
        XCTAssertEqual(message.object("caption")?.string("text"), "text")
        XCTAssertTrue(message.bool("show_caption_above_media"))
        XCTAssertEqual(message.objects("paid_media").map { $0.object("type")?.type }, ["inputPaidMediaTypePhoto", "inputPaidMediaTypePhoto"])
        XCTAssertEqual(message.objects("paid_media").map { $0.int("width") }, [40, 30])
        XCTAssertEqual(message.objects("paid_media").first?.object("media")?.string("path"), photos[0].path)
        XCTAssertTrue(pane.send(batches))
        try assertFits()
        // One by one: each has its price, the text goes first.
        media.grouped = false
        XCTAssertEqual(types(media.batches()), [["Text"], ["PaidMedia"], ["PaidMedia"]])
        // Something that cannot be sold: nothing goes out, least of all for free.
        media.grouped = true
        media.files.append(try XCTUnwrap(OutgoingFile(path: try file("c.txt"))))
        XCTAssertEqual(media.batches().count, 0)
        media.files = photos
        media.asMedia = false
        XCTAssertEqual(media.batches().count, 0)
    }

    func testThePreviewsPrice() throws {
        let files = [try photo("a.jpg", 40, 30)]
        XCTAssertEqual(record(preview(files))["canMakePaid"]?.isTruthy, false)
        var chat = PreviewSender.Chat()
        chat.takesPaidMedia = true
        let sender = PreviewSender(files: files, asMedia: true, chat: chat, strings: Strings.shared, scale: 1, windowHeight: 800)
        XCTAssertEqual(record(sender)["canMakePaid"]?.isTruthy, true)
        sender.setPrice(100)
        XCTAssertEqual(record(sender)["payAmount"]?.asInt, 100)
        XCTAssertEqual(record(sender)["canSpoiler"]?.isTruthy, false)
        XCTAssertEqual(types(sender.work()()), [["PaidMedia"]])
        sender.setPrice(nil)
        XCTAssertEqual(types(sender.work()()), [["Photo"]])
    }
    private func record(_ sender: PreviewSender) -> LoomRecord { if case let .record(state) = sender.record() { return state }; return [:] }

    func testZipIsReadable() throws {
        let one = try file("a.txt", Data("one".utf8)), two = try file("a.txt", Data(repeating: 7, count: 100_000))
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).zip").path
        XCTAssertTrue(ZipArchive.write([one, two], to: target))
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-c", "import sys,zipfile; z=zipfile.ZipFile(sys.argv[1]); print(z.testzip(), [(i.filename, i.file_size) for i in z.infolist()])", target]
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), "None [('a.txt', 3), ('a (2).txt', 100000)]\n")
    }

    func preview(_ files: [OutgoingFile], asMedia: Bool = true) -> PreviewSender {
        PreviewSender(files: files, asMedia: asMedia, chat: .init(), strings: Strings.shared, scale: 1, windowHeight: 800)
    }

    func testPreviewState() throws {
        let files = try (0..<3).map { try photo("p\($0).jpg", 40, 30) }
        let sender = preview(files)
        guard case let .record(state) = sender.record() else { return XCTFail() }
        XCTAssertEqual(state["mode"]?.asString, "media")
        XCTAssertEqual(state["isCollage"]?.isTruthy, true)
        XCTAssertEqual(state["canHaveCaption"]?.isTruthy, true)
        XCTAssertEqual(sender.rows().map(\.key), ["group_0"])
        XCTAssertEqual(preview(files, asMedia: false).rows().count, 3)
        XCTAssertEqual(preview([try song("s.wav", seconds: 1)]).mode, .file)
        // Every key the Mac's document declares.
        let document = try Screens.compile("media.preview_sender", libraries: Screens.declarations(["previewSender", "ui"]))
        guard case let .record(declared)? = LoomRuntime(document: document).value(of: "session") else { return XCTFail("no session state") }
        for (key, _) in declared { XCTAssertNotNil(state[key], "missing \(key)") }
    }
}

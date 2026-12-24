@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUICore
import TDClient
import XCTest

/// How messages are laid out, against the Mac's geometry: replies over pictures, folded quotes, stamps, share buttons.
@MainActor
final class ChatLookTests: XCTestCase {
    var account: Account!
    var history: ChatHistoryLibrary!
    var rows: [Value] = []

    override func setUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("look-\(UUID().uuidString)")
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: FakeTDServer()))
        for update in Demo.updates() { account.store.apply(update) }
        for message in Demo.lookMessages(now: 1_700_000_000) { account.history.insert([message]) }
        try use("monochromeDark")
    }

    func use(_ theme: String) throws {
        let palette = try XCTUnwrap(Palette.builtIn(theme))
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: .shared)
        history.loadsFromServer = false
        history.onRows = { [weak self] in if case let .list(rows) = $0 { self?.rows = rows } }
        history.width = 720
    }

    func record(_ key: Int) -> LoomRecord { if case let .record(r)? = history.presentations[key] { return r }; return LoomRecord([:]) }
    func height(_ key: Int) -> Double {
        for case let .record(row) in rows where row["k"]?.asDouble == Double(key) { return row["h"]?.asDouble ?? 0 }
        return 0
    }
    func number(_ r: LoomRecord, _ name: String) -> Double { r[name]?.asDouble ?? -1 }
    func child(_ r: LoomRecord, _ name: String) -> LoomRecord? { if case let .record(c)? = r[name] { return c }; return nil }
    func list(_ r: LoomRecord?, _ name: String) -> [LoomRecord] {
        guard case let .list(items)? = r?[name] else { return [] }
        return items.compactMap { if case let .record(c) = $0 { return c }; return nil }
    }

    // MARK: Replies

    func testReplyStandsOverTheAlbum() throws {
        history.show(Demo.lookChat)
        let keys = history.rows(forMessage: 60_002)
        XCTAssertEqual(keys.count, 1, "one bubble for the reply, the pictures and the caption")
        let top = record(keys[0])
        let reply = try XCTUnwrap(child(top, "reply"))
        // ChatCompactReply.place: 3 under the bubble's 10; 38 tall; the picture 58 under the row's top.
        XCTAssertEqual(number(reply, "y"), 13)
        XCTAssertEqual(number(reply, "h"), 38)
        XCTAssertEqual(number(try XCTUnwrap(list(top, "cells").first), "y"), 58)
        XCTAssertEqual(number(reply, "x"), number(top, "x") + 18)
        XCTAssertEqual(number(reply, "w"), number(top, "w") - 30)
        // Its picture, 30 square, moves the words by 36.
        let image = try XCTUnwrap(list(reply, "images").first { $0["id"]?.asString == "thumb" })
        XCTAssertEqual([number(image, "x"), number(image, "y"), number(image, "w"), number(image, "h")], [8, 4, 30, 30])
        XCTAssertEqual(list(reply, "text").map { number($0, "x") }, [44, 44])
        XCTAssertNotNil(history.image(try XCTUnwrap(image["name"]?.asString)))
        // A click on the strip goes to the message.
        XCTAssertEqual(history.target(row: keys[0], at: CGPoint(x: number(reply, "x") + 60, y: 30)), "reply:60001")
    }

    func testReplyInATextMessage() throws {
        history.show(Demo.lookChat)
        let key = try XCTUnwrap(history.rows(forMessage: 60_005).first), row = record(key)
        XCTAssertEqual(number(try XCTUnwrap(child(row, "reply")), "y"), 13)
        XCTAssertEqual(number(row, "ty"), 56)
        XCTAssertEqual(ChatHistoryLibrary.Reply.top(headerHeight: 0), 13)
        XCTAssertEqual(ChatHistoryLibrary.Reply.top(headerHeight: 16), 31)
    }

    /// Files, voice messages, polls and other cards carry their reply too.
    func testReplyOverAFile() throws {
        history.show(Demo.lookChat)
        let message: [String: Any] = ["@type": "message", "id": 60_050, "chat_id": Demo.lookChat, "date": 1_700_000_000, "is_channel_post": true,
            "sender_id": ["@type": "messageSenderChat", "chat_id": Demo.lookChat] as [String: Any], "reply_to": ["@type": "messageReplyToMessage", "chat_id": Demo.lookChat, "message_id": 60_005] as [String: Any],
            "content": ["@type": "messageDocument", "caption": ["@type": "formattedText", "text": "", "entities": [Any]()] as [String: Any],
                        "document": ["@type": "document", "file_name": "notes.txt", "mime_type": "text/plain", "document": ["@type": "file", "id": 77, "size": 2_000] as [String: Any]] as [String: Any]] as [String: Any]]
        account.history.insert([TDObject(message)])
        history.show(Demo.lookChat)
        let key = try XCTUnwrap(history.rows(forMessage: 60_050).first), row = record(key)
        let reply = try XCTUnwrap(child(row, "reply"))
        XCTAssertEqual(number(reply, "y"), 13)
        XCTAssertEqual(number(reply, "h"), 38)
        XCTAssertEqual(number(try XCTUnwrap(child(row, "audio")), "cy"), 10 + Double(ChatHistoryLibrary.Reply.contentInset) + 7)
        XCTAssertEqual(number(try XCTUnwrap(child(row, "bubble")), "w"), number(reply, "w") + 28)
    }

    /// ChatCompactMediaItem.measure: 2 between an album's pictures in a bubble; without anything but pictures no bubble and 4.
    func testAlbumsWithAndWithoutABubble() throws {
        func gap(_ key: Int) throws -> Double {
            guard case let .list(cells)? = record(key)["cells"], case let .record(a)? = cells.first, case let .record(b)? = cells.last, cells.count == 2 else { throw XCTSkip("no cells") }
            return number(b, "x") - number(a, "x") - number(a, "w")
        }
        history.show(Demo.lookChat)
        let album = history.rows(forMessage: 60_002)[0]
        XCTAssertEqual(try gap(album), 2, accuracy: 0.6)
        XCTAssertNotNil(child(record(album), "bd"))
        XCTAssertLessThanOrEqual(number(record(album), "w"), 368)
        func picture(_ id: Int64) -> TDObject {
            TDObject(["@type": "message", "id": id, "chat_id": Demo.lookChat, "date": 1_700_000_000, "is_channel_post": true, "media_album_id": 92,
                "sender_id": ["@type": "messageSenderChat", "chat_id": Demo.lookChat] as [String: Any],
                "content": ["@type": "messagePhoto", "caption": ["@type": "formattedText", "text": ""] as [String: Any], "photo": ["@type": "photo", "sizes": [["@type": "photoSize", "width": 900, "height": 1280,
                    "photo": ["@type": "file", "id": id, "local": ["@type": "localFile", "is_downloading_completed": true, "path": "demo"] as [String: Any]] as [String: Any]] as [String: Any]]] as [String: Any]] as [String: Any]])
        }
        account.history.insert([picture(60_060), picture(60_061)])
        history.show(Demo.lookChat)
        let bare = try XCTUnwrap(history.rows(forMessage: 60_060).first)
        XCTAssertEqual(try gap(bare), 4, accuracy: 0.6)
        XCTAssertNil(child(record(bare), "bd"))
    }

    func testSecretPicturesAreNotShownInReplies() {
        func message(_ more: [String: Any]) -> HistoryMessage {
            HistoryMessage(TDObject(["@type": "message", "id": 5, "chat_id": Demo.lookChat, "date": 1, "content": ["@type": "messagePhoto", "caption": ["@type": "formattedText", "text": ""] as [String: Any],
                "photo": ["@type": "photo", "sizes": [["@type": "photoSize", "width": 320, "height": 240, "photo": ["@type": "file", "id": 5, "local": ["@type": "localFile", "is_downloading_completed": true, "path": "demo"] as [String: Any]] as [String: Any]] as [String: Any]]] as [String: Any]].merging(more) { $1 }]))
        }
        XCTAssertEqual(history.replyImage(message([:])), "media:look:thumb:r:photo:5:demo")
        XCTAssertEqual(history.replyImage(message(["has_spoiler": true])), "media:look:thumb:r:media:cards:blur:photo:5:demo")
        XCTAssertNil(history.replyImage(message(["is_secret": true])))
    }

    func testBarDashes() {
        let red = RGBA(1, 0, 0), blue = RGBA(0, 0, 1), green = RGBA(0, 1, 0)
        XCTAssertTrue(BarTones(main: red).dashes.runs.isEmpty)
        let two = BarTones(main: red, secondary: blue).dashes
        XCTAssertEqual(two.base, red); XCTAssertEqual(two.height, 9); XCTAssertEqual(two.runs.map(\.offset), [5]); XCTAssertEqual(two.runs[0].color, blue)
        let three = BarTones(main: red, secondary: blue, tertiary: green).dashes
        XCTAssertEqual(three.height, 6); XCTAssertEqual(three.runs.map(\.offset), [0, 6])
        let mono = BarTones(main: red, secondary: red.withAlpha(0.2)).dashes
        XCTAssertEqual(mono.base, red.withAlpha(0.2)); XCTAssertEqual(mono.runs.map(\.offset), [-4]); XCTAssertEqual(mono.runs[0].color, red)
    }
}

// MARK: - Long quotes

extension ChatLookTests {
    func quoteHit(_ message: Int64) -> (key: Int, hit: HistoryHit)? {
        for key in history.rows(forMessage: message) { if let hit = history.hits(row: key).first(where: { $0.target.hasPrefix("quote:") }) { return (key, hit) } }
        return nil
    }

    func testALongQuoteFoldsAndOpens() throws {
        history.show(Demo.lookChat)
        let folded = try XCTUnwrap(quoteHit(60_002)), before = height(folded.key)
        // Three lines of 16 points and the box around them.
        XCTAssertEqual(folded.hit.rect.height, 54)
        XCTAssertEqual(folded.hit.target, "quote:4101:60002:2")
        history.toggleQuote(String(folded.hit.target.dropFirst(6)))
        history.publish()
        let open = try XCTUnwrap(quoteHit(60_002))
        XCTAssertGreaterThan(open.hit.rect.height, 54 + 32)
        XCTAssertEqual(open.hit.rect.width, folded.hit.rect.width)
        XCTAssertEqual(height(open.key) - before, Double(open.hit.rect.height - folded.hit.rect.height))
        history.toggleQuote(String(folded.hit.target.dropFirst(6)))
        history.publish()
        XCTAssertEqual(quoteHit(60_002)?.hit.rect.height, 54)
        // A short one stays whole and takes no clicks.
        XCTAssertNil(quoteHit(60_005))
    }

    func testFoldedLinesTakeTheirLinksAway() {
        let font = LoomShapedFont.systemFont(ofSize: 13), color = RGBA(1, 1, 1)
        var block = TextBlock(id: 7, color: color)
        block.folds = true
        func shape(_ lines: Int) -> HostTexts.Shaped {
            history.texts.shape("fold", (1...lines).map { TextPiece($0 == lines ? "link" : "line\n", font, color, block: block, link: $0 == lines ? "url:x" : nil) }, maxWidth: 300)
        }
        XCTAssertEqual(shape(3).links.map(\.target), ["url:x"])
        XCTAssertEqual(shape(4).links.map(\.target), ["quote:7"])
        XCTAssertEqual(shape(4).lines, 3)
        block.open = true
        XCTAssertEqual(shape(4).links.map(\.target), ["url:x", "quote:7"])
    }

    func testQuoteColors() throws {
        let post = try XCTUnwrap(account.history.messages(Demo.lookChat).first)
        account.store.apply(TDObject("updateAccentColors", ["colors": [["@type": "accentColor", "id": 9, "built_in_accent_color_id": 1, "light_theme_colors": [0x112233, 0x445566], "dark_theme_colors": [0x112233, 0x445566]] as [String: Any]], "available_accent_color_ids": [9]]))
        account.store.apply(TDObject("updateChatAccentColors", ["chat_id": Demo.lookChat, "accent_color_id": 9]))
        // One colour, with dashes at a fifth of it, since the author has two.
        let mono = history.quoteTones(post, incoming: true)
        XCTAssertEqual(mono.main, history.palette["chatReplyTitleBubble_incoming"])
        XCTAssertEqual(mono.secondary?.a ?? 0, 0.2, accuracy: 0.001)
        XCTAssertNil(history.replyTones(author: Demo.lookChat, incoming: true).secondary)
        try use("day")
        XCTAssertEqual(history.quoteTones(post, incoming: true).secondary, RGBA(hex: 0x445566))
        XCTAssertEqual(history.replyTones(author: Demo.lookChat, incoming: true).main, RGBA(hex: 0x112233))
        XCTAssertNotEqual(history.replyTones(author: Demo.lookChat, incoming: false).main, RGBA(hex: 0x112233))
    }
}

// MARK: - Links

extension ChatLookTests {
    func testLinksAreUnderlined() throws {
        let post = try XCTUnwrap(account.history.messages(Demo.lookChat).first { $0.id == 60_002 })
        func stroked(_ style: MessageText) -> [String] {
            style.pieces(post.text, entities: MessageText.entities(post, shown: post.text)).filter(\.underline).map(\.text)
        }
        let font = LoomShapedFont.systemFont(ofSize: 13)
        // A caption: every link. A text by itself: only links whose words are not their address, and other sites.
        XCTAssertEqual(stroked(history.messageText(post, incoming: true, font: font)).count, 5)
        XCTAssertTrue(stroked(history.messageText(post, incoming: true, font: font)).contains("#news"))
        var own = history.messageText(post, incoming: true, font: font)
        own.strokesAllLinks = false
        XCTAssertEqual(stroked(own), ["All features", "Plugins"])
        XCTAssertEqual(stroked(MessageText(palette: history.palette, incoming: true, font: font, copyLabel: "")), [])
        func link(_ url: String, _ text: String) -> Bool { MessageText.isStroked(TDObject("textEntityTypeTextUrl", ["url": url]), text) }
        XCTAssertTrue(link("https://example.com", "@name"))
        XCTAssertTrue(link("https://example.com", "https://example.com"))
        XCTAssertFalse(link("https://t.me/demo", "https://t.me/demo"))
        XCTAssertTrue(MessageText.isStroked(TDObject("textEntityTypeMentionName", ["user_id": 1]), "Anna"))
        XCTAssertFalse(MessageText.isStroked(TDObject("textEntityTypePhoneNumber", [:]), "+7 900"))
    }
}

// MARK: - Channels

extension ChatLookTests {
    /// The channel's authors' profiles on or off (`show_message_sender`), its posts by Marina then.
    func showProfiles() {
        var fields = account.store.supergroups[4101]?.fields ?? [:]
        fields["show_message_sender"] = true
        account.store.apply(TDObject("updateSupergroup", ["supergroup": fields]))
        account.history.insert(Demo.lookMessages(now: 1_700_000_000).map { post in
            TDObject(post.fields.merging(["sender_id": ["@type": "messageSenderUser", "user_id": 2001] as [String: Any]]) { $1 })
        })
    }

    func testChannelPostsHaveNoAvatars() throws {
        history.show(Demo.lookChat)
        for id in Int64(60_001)...60_005 {
            for key in history.rows(forMessage: id) {
                XCTAssertEqual(number(record(key), "x"), 13)
                XCTAssertFalse(history.hits(row: key).contains { $0.target.hasPrefix("peer:") })
            }
        }
        showProfiles()
        history.show(Demo.lookChat)
        let key = try XCTUnwrap(history.rows(forMessage: 60_005).first)
        XCTAssertEqual(number(record(key), "x"), 49)
        XCTAssertTrue(history.hits(row: key).contains { $0.target == "peer:2001" })
    }
}

// MARK: - The share button

extension ChatLookTests {
    func shareHits(_ id: Int64) -> [(row: Int, hit: HistoryHit)] {
        history.rows(forMessage: id).flatMap { row in history.hits(row: row).filter { $0.target.hasPrefix("share:") }.map { (row, $0) } }
    }

    func testPostsHaveAShareButton() throws {
        history.show(Demo.lookChat)
        for id in [Int64(60_001), 60_002, 60_004, 60_005] {
            let shares = shareHits(id)
            XCTAssertEqual(shares.count, 1, "one for \(id), at its last row")
            let (row, hit) = try XCTUnwrap(shares.first), bubble = try XCTUnwrap(history.bubbleFrame(row: row))
            XCTAssertEqual(hit.rect.minX, bubble.maxX + 10, accuracy: 0.01)
            XCTAssertEqual(hit.rect.minY, bubble.maxY - 31.65, accuracy: 0.01)
            XCTAssertEqual(hit.rect.width, 31.5)
            XCTAssertEqual(number(try XCTUnwrap(child(try XCTUnwrap(child(record(row), "chrome")), "share")), "x"), Double(hit.rect.minX), accuracy: 0.01)
            XCTAssertEqual(row, history.rows(forMessage: id).last)
        }
        XCTAssertEqual(history.shareIds(60_002), [60_002, 60_003], "an album is shared whole")

        account.store.apply(TDObject("updateChatHasProtectedContent", ["chat_id": Demo.lookChat, "has_protected_content": true]))
        history.show(Demo.lookChat)
        XCTAssertTrue(shareHits(60_002).isEmpty, "nothing leaves a protected channel")
        account.store.apply(TDObject("updateChatHasProtectedContent", ["chat_id": Demo.lookChat, "has_protected_content": false]))
        showProfiles()
        history.show(Demo.lookChat)
        XCTAssertTrue(shareHits(60_002).isEmpty, "nor from a channel of authors")
    }
}

// MARK: - The time's words

extension ChatLookTests {
    func testStampWords() throws {
        let posts = account.history.messages(Demo.lookChat)
        var post = try XCTUnwrap(posts.first { $0.id == 60_005 })
        let time = ChatHistoryLibrary.time(post.date), word = history.strings("Chat.Message.edited")
        let settings = LocalSettings.shared
        LocalSettings.shared = LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent("look-\(UUID().uuidString).json"))
        defer { LocalSettings.shared = settings }
        XCTAssertEqual(history.stampText(post), "✏️ \(word) \(time)")
        LocalSettings.shared.set("alkugram.showEditedMark", false)
        XCTAssertEqual(history.stampText(post), "\(word) \(time)")
        post.deletedAt = 1
        XCTAssertEqual(history.stampText(post), "\(word) 🗑 \(time)")
        LocalSettings.shared.set("alkugram.showMessageIds", true)
        post.editDate = 0
        post.id = 56 << 20
        XCTAssertEqual(history.stampText(post), "🗑 #56 · \(time)")
        XCTAssertEqual(ChatHistoryLibrary.editDate(posts), posts.map(\.editDate).filter { $0 > 0 }.min())
    }
}

// MARK: - The pinned message's bar

extension ChatLookTests {
    func testPinnedDashes() {
        func rows(_ count: Int, _ index: Int) -> [[Double]] { ChatPaneLibrary.dashes(count, index).map { [Double($0.index), $0.y, $0.height] } }
        XCTAssertEqual(rows(1, 0), [[0, 0, 30]])
        XCTAssertEqual(rows(2, 0), [[0, 16, 14], [1, 0, 14]], "the newest at the bottom")
        XCTAssertEqual(rows(3, 1), [[0, 22, 8], [1, 12, 8], [2, 2, 8]])
        // More than three are 12 high and slide: the shown one in the middle, but at the ends.
        XCTAssertEqual(rows(5, 0), [[0, 18, 12], [1, 4, 12], [2, -10, 12]])
        XCTAssertEqual(rows(5, 2), [[1, 23, 12], [2, 9, 12], [3, -5, 12]])
        XCTAssertEqual(rows(5, 4), [[2, 28, 12], [3, 14, 12], [4, 0, 12]])
    }

    func testPinnedPictures() throws {
        let posts = account.history.messages(Demo.lookChat)
        XCTAssertNotNil(history.replyImage(try XCTUnwrap(posts.first { $0.id == 60_001 })))
        XCTAssertNil(history.replyImage(try XCTUnwrap(posts.first { $0.id == 60_005 })))
    }
}

// MARK: - Opening a chat

extension ChatLookTests {
    /// The last message alone, known from the chat list, is not shown while the rest loads.
    @MainActor func testAChatOpensWhole() async throws {
        let long = DemoLongChat(read: 400), chat = DemoLongChat.chat
        account.store.apply(long.chatUpdate)
        account.client.recorder = { long.answer($0) ?? TDObject("ok") }
        let last = try XCTUnwrap(long.answer(TDObject("getChatHistory", ["chat_id": chat, "from_message_id": 0, "offset": 0, "limit": 1]))?.objects("messages").first)
        account.history.insert([last])
        history.loadsFromServer = true
        history.show(chat)
        XCTAssertTrue(history.waits)
        XCTAssertTrue(history.rowMessages.isEmpty, "nothing yet")
        for _ in 0..<200 where history.waits || history.rowMessages.count < 20 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(history.waits)
        XCTAssertGreaterThan(history.rowMessages.count, 20)
        history.loadsFromServer = false
        history.show(Demo.lookChat)
        XCTAssertFalse(history.rowMessages.isEmpty, "what is all known shows at once")
    }
}

extension ChatLookTests {
    @MainActor func testAChatNotLoadedYetIsAskedFor() async throws {
        let server = FakeTDServer(), id: Int64 = -1_001_234_567_890
        server.fail("getChat", "Chat not found")
        server.on("createSupergroupChat") { request in
            TDObject("chat", ["id": id, "title": "Far away", "type": ["@type": "chatTypeSupergroup", "supergroup_id": request.int("supergroup_id") ?? 0, "is_channel": true] as [String: Any],
                              "positions": [Any]()])
        }
        let other = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("open-\(UUID().uuidString)"), testDC: true,
                                                  credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        let chat = await other.loadChat(id)
        XCTAssertEqual(chat?.title, "Far away")
        XCTAssertEqual(server.requests("createSupergroupChat").first?.int("supergroup_id"), 1_234_567_890)
        XCTAssertEqual(server.requests.flatMap { TDSchema.shared?.problems($0) ?? [] }, [])
        _ = await other.loadChat(id)
        XCTAssertEqual(server.requests("getChat").count, 1, "known now")
        server.fail("createPrivateChat", "User not found")
        let nobody = await other.loadChat(5)
        XCTAssertNil(nobody)
    }
}

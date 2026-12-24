@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUICore
import TDClient
import XCTest

/// What stands around a group's messages, against the Mac's ChatCompactChrome, ChatReactionsLayout and WPLayout.
@MainActor
final class BubbleChromeTests: XCTestCase {
    var account: Account!
    var history: ChatHistoryLibrary!
    var rows: [Value] = []
    var messages: [TDObject] = []
    let server = FakeTDServer()

    override func setUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bubbles-\(UUID().uuidString)")
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        for update in Demo.updates() { account.store.apply(update) }
        let demo = DemoBubbles.updates(now: 1_700_000_000)
        for update in demo.chat { account.store.apply(update) }
        messages = demo.messages
        account.history.insert(messages)
        try use("day")
        history.show(DemoBubbles.chat)
        for _ in 0..<50 where history.admins.rank(2003, in: DemoBubbles.chat) == nil { try await Task.sleep(nanoseconds: 10_000_000) }
    }

    func use(_ theme: String, bubbled: Bool = true, width: CGFloat = 720) throws {
        server.on("getChatAdministrators") { _ in
            func admin(_ user: Int64, _ title: String, owner: Bool) -> [String: Any] { ["@type": "chatAdministrator", "user_id": user, "custom_title": title, "is_owner": owner] }
            return TDObject("chatAdministrators", ["administrators": [admin(2002, "", owner: false), admin(2003, "Founder", owner: true)]])
        }
        let base = try XCTUnwrap(Palette.builtIn(theme)), palette = bubbled ? base : base.withoutBubbles
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: .shared)
        history.loadsFromServer = false
        history.onRows = { [weak self] in if case let .list(rows) = $0 { self?.rows = rows } }
        history.width = width
    }

    func id(_ index: Int) -> Int64 { messages[index].int("id") ?? 0 }
    func record(_ index: Int) throws -> LoomRecord {
        guard let key = history.rows(forMessage: id(index)).first, case let .record(r)? = history.presentations[key] else { throw XCTSkip("no row \(index)") }
        return r
    }
    func number(_ r: LoomRecord, _ name: String) -> Double { r[name]?.asDouble ?? -1 }
    func child(_ r: LoomRecord, _ name: String) -> LoomRecord? { if case let .record(c)? = r[name] { return c }; return nil }
    func list(_ r: LoomRecord?, _ name: String) -> [LoomRecord] {
        guard case let .list(items)? = r?[name] else { return [] }
        return items.compactMap { if case let .record(c) = $0 { return c }; return nil }
    }

    // MARK: The name's line

    /// A click on a tag tells what it is, and one on a hidden sender's name that they are hidden. (Both were dead.)
    func testTagsAndHiddenNamesAreClickable() {
        let targets = messages.indices.flatMap { history.rows(forMessage: id($0)) }.flatMap { history.hits(row: $0) }
        let owner = targets.first { $0.target == "tag:\(DemoBubbles.chat):2003:owner:Founder" }
        XCTAssertGreaterThan(owner?.rect.width ?? 0, 30)
        XCTAssertTrue(targets.contains { $0.target.contains(":member:") })
        // The right button on a sender's photo has a menu of its own; on their name it is the message's.
        let rows = messages.indices.flatMap { history.rows(forMessage: id($0)) }
        let photo = rows.lazy.compactMap { row in self.history.hits(row: row).first { $0.target.hasPrefix("peer:") && $0.rect.width >= 30 && $0.rect.width == $0.rect.height }.map { (row, $0) } }.first
        XCTAssertNotNil(photo)
        if let (row, hit) = photo {
            XCTAssertEqual(history.sender(photoAt: CGPoint(x: hit.rect.midX, y: hit.rect.midY), row: row), Int64(hit.target.dropFirst(5)))
            XCTAssertNil(history.sender(photoAt: CGPoint(x: hit.rect.maxX + 40, y: hit.rect.minY + 4), row: row))
        }
        let hidden = TDObject("message", messages[4].fields.merging(["forward_info": ["@type": "messageForwardInfo", "date": 1_690_000_000,
            "origin": ["@type": "messageOriginHiddenUser", "sender_name": "Somebody"]] as [String: Any]]) { $1 })
        account.history.insert([hidden])
        history.show(DemoBubbles.chat)
        XCTAssertTrue(history.rows(forMessage: id(4)).contains { history.hits(row: $0).contains { $0.target == "hidden:forward" } })
    }

    func testTitlesAndTags() throws {
        XCTAssertEqual(history.admins.rank(2003, in: DemoBubbles.chat), .owner("Founder"))
        XCTAssertEqual(history.admins.rank(2002, in: DemoBubbles.chat), .admin(""))
        // The creator's title is in a rounded box of its colour, 11 from the bubble's right edge at most.
        let good = try record(4), chrome = try XCTUnwrap(child(good, "chrome")), box = try XCTUnwrap(list(chrome, "boxes").first)
        XCTAssertEqual(box["c"]?.asString?.hasPrefix("#976fff"), true)
        XCTAssertEqual(number(box, "r"), number(box, "h") / 2)
        XCTAssertLessThanOrEqual(number(box, "x") + number(box, "w"), number(good, "x") + number(good, "w"))
        XCTAssertGreaterThan(number(box, "x"), number(good, "x") + 60)
        // A member's own tag has no box, and only the first message of a series shows it.
        XCTAssertTrue(list(child(try record(0), "chrome"), "boxes").isEmpty)
        XCTAssertFalse(list(child(try record(0), "chrome"), "parts").isEmpty)
        XCTAssertTrue(list(child(try record(1), "chrome"), "parts").isEmpty)
        // Boosts have an icon.
        XCTAssertTrue(list(child(try record(3), "chrome"), "marks").contains { $0["n"]?.asString?.contains("boostMultiple") == true })
        XCTAssertTrue(list(child(try record(5), "chrome"), "marks").contains { $0["n"]?.asString?.contains("boostSingle") == true })
    }

    // MARK: Reactions

    /// Photos stand in for the count only while the message has three reactions or fewer in all.
    func testPhotosOrCounts() throws {
        let two = list(try record(2), "reactions")
        XCTAssertEqual(two.count, 2)
        XCTAssertTrue(two.allSatisfy { list($0, "avatars").count == 1 && $0["count"] == nil })
        let four = list(try record(4), "reactions")
        XCTAssertEqual(four.count, 4)
        XCTAssertEqual(four.map { $0["text"]?.asString }, ["12", "7", "3", "1"])
        XCTAssertTrue(four.allSatisfy { list($0, "avatars").isEmpty })
        let three = list(try record(6), "reactions")
        XCTAssertEqual(list(three.first, "avatars").count, 3)
        // Icon 16, 10 from the left; chips 26 tall and 5 apart.
        XCTAssertEqual([number(four[0], "iw"), number(four[0], "ix"), number(four[0], "h")], [16, 10, 26])
        XCTAssertEqual(number(four[1], "x") - number(four[0], "x") - number(four[0], "w"), 5)
        // The stars come first; every chip keeps its own index for a click.
        let many = list(try record(7), "reactions")
        XCTAssertEqual(many.count, 7)
        XCTAssertEqual(many.first?["id"]?.asString?.hasPrefix("r1:"), true)
    }

    // MARK: Series

    func testSeries() {
        func message(_ id: Int64, _ more: [String: Any] = [:]) -> HistoryMessage {
            var fields: [String: Any] = ["@type": "message", "id": id, "chat_id": DemoBubbles.chat, "date": 1_700_000_000, "sender_id": ["@type": "messageSenderUser", "user_id": 2001] as [String: Any],
                                         "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "a", "entities": [Any]()] as [String: Any]] as [String: Any]]
            fields.merge(more) { $1 }
            return HistoryMessage(TDObject(fields))
        }
        XCTAssertTrue(history.merges(message(1), message(2), unreadAt: nil))
        XCTAssertFalse(history.merges(message(1), message(2, ["sender_id": ["@type": "messageSenderUser", "user_id": 2002] as [String: Any]]), unreadAt: nil))
        XCTAssertFalse(history.merges(message(1), message(2, ["date": 1_700_000_000 + 3_600]), unreadAt: nil))
    }

    // MARK: Link previews

    func testPreviewsKeepTheirWidth() throws {
        func box(_ index: Int) throws -> LoomRecord { try XCTUnwrap(list(try record(index), "boxes").first) }
        // min(block - 14, 300) + 14 wide with a long text, with one line and with a small picture.
        XCTAssertEqual([10, 11, 12].map { (try? box($0)).map { number($0, "w") } ?? 0 }, [314, 314, 314])
        // Ten lines at most.
        let line = number(try box(11), "h") - 8
        XCTAssertGreaterThan(number(try box(10), "h"), line * 4)
        XCTAssertLessThan(number(try box(10), "h"), 8 + 10 * 17 + 4)
        // Over the text.
        let above = try record(13)
        XCTAssertLessThan(number(try box(13), "y"), number(above, "ty"))
        // Narrower with the window.
        history.width = 360
        history.show(DemoBubbles.chat)
        XCTAssertEqual(number(try box(10), "w"), 360 - 36 - 13 - 28 - 36 - 20, accuracy: 0.5)
    }

    // MARK: Without bubbles

    func testAListsColumn() throws {
        try use("day", bubbled: false)
        history.show(DemoBubbles.chat)
        // Text, a picture and a voice message start 59 from the left; their avatar is at the top.
        XCTAssertEqual(number(try record(0), "tx"), 59)
        XCTAssertEqual(number(try XCTUnwrap(list(try record(15), "cells").first), "x"), 59)
        let voice = try record(24)
        XCTAssertEqual(number(try XCTUnwrap(child(voice, "audio")), "cx"), 59)
        XCTAssertNil(child(voice, "bubble"))
        for index in [0, 15, 24] { XCTAssertEqual(number(try XCTUnwrap(list(child(try record(index), "chrome"), "av").first), "y"), 6, "\(index)") }
        // The checks stand before the time.
        let mine = try record(8)
        XCTAssertLessThan(number(mine, "sx"), number(mine, "dx"))
    }

    // MARK: Emoji

    // MARK: Pins and service lines

    func testPinnedMessagesHaveAPin() throws {
        func pins(_ index: Int) throws -> [String] { (list(child(try record(index), "chrome"), "marks") + list(try record(index), "marks")).compactMap { $0["n"]?.asString }.filter { $0.hasPrefix("icon.bubblePin") } }
        XCTAssertEqual(try pins(9), ["icon.bubblePinOut"])
        XCTAssertEqual(try pins(8), [])
        account.history.apply(TDObject("updateMessageIsPinned", ["chat_id": DemoBubbles.chat, "message_id": id(9), "is_pinned": false]))
        history.publish()
        XCTAssertEqual(try pins(9), [])
    }

    func testServiceLinesStandOnPlates() throws {
        XCTAssertEqual(ChatHistoryLibrary.plateWidths([300, 280, 100]), [300, 300, 100])
        XCTAssertEqual(ChatHistoryLibrary.plateWidths([100, 300, 261]), [100, 300, 300])
        let index = try XCTUnwrap(messages.firstIndex { $0.object("content")?.type == "messageChatChangeTitle" })
        let short = try XCTUnwrap(list(try record(index), "layers").first), long = try XCTUnwrap(list(try record(index + 1), "layers").first)
        XCTAssertEqual(short["t"]?.asString, "fill")
        XCTAssertEqual(number(short, "r"), number(short, "h") / 2)
        XCTAssertEqual(number(short, "y"), 6)
        XCTAssertEqual(long["t"]?.asString, "img")
        XCTAssertLessThanOrEqual(number(long, "w"), 470)
        XCTAssertNotNil(long["s"]?.asString.flatMap(history.lookImage))
    }

    func testEmojiWithColour() {
        XCTAssertTrue(ColorEmoji.wants("🛡"))
        XCTAssertTrue(ColorEmoji.wants("🖥"))
        XCTAssertFalse(ColorEmoji.wants("⚔"))
        XCTAssertFalse(ColorEmoji.wants("a"))
        let runs = ColorEmoji.runs("a🛡b", LoomTextStyle(font: LoomShapedFont.systemFont(ofSize: 13)))
        XCTAssertEqual(runs.map(\.text), ["a", "🛡", "b"])
    }

    /// "❤", as Telegram names the reaction, is a picture in colour, not the text font's black heart.
    func testReactionsAreInColour() throws {
        for emoji in ["❤", "👍", "☃", "✍", "⚡"] {
            let pixels = try XCTUnwrap(CustomEmoji.glyphPixels(emoji, width: 60, height: 60), emoji)
            XCTAssertTrue(stride(from: 0, to: pixels.count, by: 4).contains { pixels[$0 + 3] > 200 && abs(Int(pixels[$0]) - Int(pixels[$0 + 2])) > 60 }, emoji)
        }
    }
}

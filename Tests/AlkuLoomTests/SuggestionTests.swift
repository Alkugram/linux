@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// What the composer suggests: finding the query at the caret, asking TDLib, and what a choice leaves in the field.
final class SuggestionTests: XCTestCase {
    func find(_ text: String, _ caret: Int? = nil, editing: Bool = false) -> String? {
        guard let query = ComposerQuery.find(text, caret: caret ?? text.utf16.count, editing: editing) else { return nil }
        let kind: String
        switch query.kind {
        case let .mention(atStart): kind = atStart ? "@^" : "@"
        case .hashtag: kind = "#"
        case let .emoji(predicted): kind = predicted ? "abc" : ":"
        case let .swap(alone): kind = alone ? "sticker" : "swap"
        }
        let units = Array(text.utf16)
        XCTAssertEqual(String(decoding: units[query.range], as: UTF16.self), query.text)
        return kind + " " + query.text
    }

    func testFindsTheQueryAtTheCaret() {
        XCTAssertEqual(find("@"), "@^ ")
        XCTAssertEqual(find("@Pav"), "@^ Pav")
        XCTAssertEqual(find("hi @pavel_or"), "@ pavel_or")
        XCTAssertEqual(find("hi @pav, how", 7), "@ pav")
        XCTAssertNil(find("mail@host"))
        XCTAssertNil(find("hi @pav "))
        XCTAssertEqual(find("🎉 #ноч"), "# ноч")
        XCTAssertNil(find("a#b"))
        XCTAssertEqual(find("ok :sta"), ": sta")
        XCTAssertNil(find("10:30"))
        XCTAssertNil(find("a : b", 3))
        XCTAssertEqual(find("привет"), "abc привет")
        XCTAssertNil(find("two words"))
        XCTAssertNil(find("abc1"))
        XCTAssertEqual(find("⭐️"), "sticker ⭐️")
        XCTAssertEqual(find("👨‍👩‍👧"), "sticker 👨‍👩‍👧")
        XCTAssertEqual(find("hi ⭐️"), "swap ⭐️")
        XCTAssertNil(find("7"))
        XCTAssertNil(find(""))
        XCTAssertNil(find("@", 9))
        // Editing keeps mentions and emoji by name only.
        XCTAssertEqual(find("@pa", editing: true), "@^ pa")
        XCTAssertNil(find("hello", editing: true))
        XCTAssertNil(find("⭐️", editing: true))
    }

    func testReplacesTheSignToo() {
        XCTAssertEqual(ComposerQuery.find("🎉 @pa", caret: 6)?.replaced(in: "🎉 @pa"), 3..<6)
        XCTAssertEqual(ComposerQuery.find("star", caret: 4)?.replaced(in: "star"), 0..<4)
    }

    var server: FakeTDServer!
    var account: Account!
    var model: ComposerSuggestions!
    var settings: LocalSettings!
    let group: Int64 = 3001

    override func setUpWithError() throws {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        client.deliver = { $0() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("suggest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        account = Account(config: AccountConfig(directory: directory, testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        for update in Demo.updates() { account.store.apply(update) }
        for message in Demo.messages() { account.history.insert([message]) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let panel = Entertainment(account: account, strings: Strings.shared, palette: palette, directory: directory, customEmoji: CustomEmoji(account: account, palette: palette))
        settings = LocalSettings(url: directory.appendingPathComponent("settings.json"))
        model = ComposerSuggestions(account: account, entertainment: panel, settings: settings, language: "ru")
        model.delay = 0
    }

    override func tearDown() {
        for request in server.requests { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [], request.type) }
    }

    func type(_ text: String, chat: Int64? = nil, editing: Bool = false) {
        model.update(FormattedText(text), caret: text.utf16.count, chat: chat ?? group, editing: editing)
    }
    var names: [String] { if case let .members(users)? = model.found { return users.map(\.firstName) } else { return [] } }

    func testMembersWhoWroteLastComeFirst() throws {
        server.on("searchChatMembers", TDObject("chatMembers", ["total_count": 4, "members": [2001, 2002, 2003, 1000].map {
            ["@type": "chatMember", "member_id": ["@type": "messageSenderUser", "user_id": $0] as [String: Any]] as [String: Any]
        }]))
        server.on("getRecentInlineBots", TDObject("users", ["total_count": 1, "user_ids": [2004]]))
        type("hi @")
        XCTAssertTrue(server.requests("getRecentInlineBots").isEmpty)
        let last = account.history.messages(group).reversed().compactMap(\.senderUserId).filter { [2001, 2002, 2003].contains($0) }
        XCTAssertEqual(names.first, account.store.users[try XCTUnwrap(last.first)]?.firstName)
        XCTAssertFalse(names.contains(try XCTUnwrap(account.store.users[1000]?.firstName)), "not oneself")
        // At the start, inline bots before them.
        type("@")
        XCTAssertEqual(names.first, "Weather Bot")
        type("@pav")
        XCTAssertEqual(names, ["Pavel"])
        XCTAssertEqual(server.requests("searchChatMembers").last?.string("query"), "pav")
        type("@pav ")
        XCTAssertNil(model.found)
    }

    func testAMentionWithoutUsernameIsAnEntity() throws {
        let pavel = try XCTUnwrap(account.store.users[2002])
        let text = ComposerSuggestions.mention(pavel)
        XCTAssertEqual(text.text, "Pavel ")
        XCTAssertEqual(text.entities.first?.object("type")?.int("user_id"), 2002)
        XCTAssertEqual(text.entities.first?.int("length"), 5)
        XCTAssertEqual(ComposerSuggestions.mention(try XCTUnwrap(account.store.users[2004])).text, "@weather_bot ")
    }

    func testAnOldAnswerIsDropped() {
        var waiting: [String] = []
        server.on("searchHashtags") { request in
            waiting.append(request.string("prefix") ?? "")
            return TDObject("hashtags", ["hashtags": ["linux", "loom"]])
        }
        type("#l")
        type("#lo")
        XCTAssertEqual(waiting, ["l", "lo"])
        guard case let .hashtags(tags)? = model.found else { return XCTFail() }
        XCTAssertEqual(tags, ["loom"])
    }

    func testEmojiByNameAndPrediction() async throws {
        server.on("searchEmojis", TDObject("emojiKeywords", ["emoji_keywords": [("star", "⭐️"), ("start", "🏁")].map { ["@type": "emojiKeyword", "keyword": $0.0, "emoji": $0.1] }]))
        func clues() async -> [String] {
            for _ in 0..<50 where model.found == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
            guard case let .emoji(list)? = model.found else { return [] }
            return list.map { if case let .text(text) = $0 { return text } else { return "custom" } }
        }
        type(":star")
        var found = await clues()
        XCTAssertEqual(found, ["⭐️", "🏁"])
        XCTAssertEqual(server.requests("searchEmojis").last?["input_language_codes"] as? [String], ["en", "ru"])
        type(":")
        found = await clues()
        XCTAssertFalse(found.isEmpty, "the recent ones")
        model.stop()
        type("star")
        found = await clues()
        XCTAssertEqual(found.count, 2)
        settings.set(ComposerSuggestions.predictionKey, false)
        type("sta")
        XCTAssertNil(model.query)
    }

    func testStickersForALoneEmoji() {
        func sticker(_ id: Int) -> [String: Any] { ["@type": "sticker", "id": id, "sticker": ["@type": "file", "id": id] as [String: Any]] }
        server.on("getStickers", TDObject("stickers", ["stickers": [sticker(1), sticker(2)]]))
        server.on("searchStickers", TDObject("stickers", ["stickers": [sticker(2), sticker(3)]]))
        func ids() -> [Int64] { if case let .stickers(list)? = model.found { return list.compactMap { $0.int("id") } } else { return [] } }
        type("⭐️")
        XCTAssertEqual(ids(), [1, 2, 3])
        settings.set("stickers.suggest", "installed")
        type("❤️")
        XCTAssertEqual(ids(), [1, 2])
        settings.set("stickers.suggest", "none")
        type("🎉")
        XCTAssertEqual(ids(), [])
        // A custom emoji is meant as itself.
        settings.set("stickers.suggest", "all")
        model.update(ComposerSuggestions.text(.custom(7, alt: "⭐️")), caret: 2, chat: group, editing: false)
        XCTAssertEqual(ids(), [])
    }

    func testStickersFillThePanel() {
        let rows = ComposerSuggestions.StickerRows(width: 600)
        XCTAssertEqual(rows.perRow, 7)
        XCTAssertEqual(rows.x(6) + rows.side - 4 + rows.spacing, 600, accuracy: 0.001)
    }

    func testAChoiceTakesTheQuerysPlace() throws {
        let field = ComposerField()
        field.insert("hi @pa there")
        field.selection = 6..<6
        let query = try XCTUnwrap(ComposerQuery.find(field.text, caret: field.caret, editing: false))
        field.replace(query.replaced(in: field.text), with: ComposerSuggestions.mention(try XCTUnwrap(account.store.users[2002])))
        XCTAssertEqual(field.text, "hi Pavel  there")
        XCTAssertEqual(field.content.runs, [TextRun(.mention(2002), 3..<8)])
        XCTAssertEqual(field.caret, 9)
    }
}

/// The panel of custom emoji over a typed one.
final class EmojiSwapTests: XCTestCase {
    private func query(_ text: String, _ caret: Int? = nil) -> ComposerQuery? {
        let caret = caret ?? text.utf16.count
        return EmojiSwap.query(FormattedText(text), selection: caret..<caret)
    }

    func testAPlainEmojiAnywhereIsAsked() {
        XCTAssertEqual(query("❤️")?.text, "❤️")
        XCTAssertEqual(query("hi ❤️ there", 5)?.range, 3..<5)
        XCTAssertNil(query("hi"))
        XCTAssertNil(EmojiSwap.query(FormattedText("❤️"), selection: 0..<2))
        XCTAssertNil(EmojiSwap.query(FormattedText("❤️", runs: [TextRun(.customEmoji(5), 0..<2)]), selection: 2..<2))
    }

    /// The same emoji right before it change too; other text, other emoji and custom ones stay.
    func testReplacesTheWholeRun() throws {
        let content = FormattedText("a❤️🔥🔥🔥 b", runs: [TextRun(.bold, 0..<1), TextRun(.customEmoji(5), 3..<5)])
        let query = try XCTUnwrap(EmojiSwap.query(content, selection: 9..<9))
        let new = EmojiSwap.replaced(content, query, with: 77)
        XCTAssertEqual(new.content.text, content.text)
        XCTAssertEqual(new.caret, 9)
        XCTAssertEqual(new.content.runs.map(\.range), [0..<1, 3..<5, 5..<7, 7..<9])
        XCTAssertEqual(new.content.runs.map(\.style), [.bold, .customEmoji(5), .customEmoji(77), .customEmoji(77)])
    }

    func testThePanelStaysInTheWindow() {
        XCTAssertEqual(EmojiSwap.place(3, over: 500, width: 1000).x, 440)
        XCTAssertEqual(EmojiSwap.place(3, over: 500, width: 1000).notch, 60)
        XCTAssertEqual(EmojiSwap.place(9, over: 20, width: 1000).x, 15)
        XCTAssertEqual(EmojiSwap.place(9, over: 990, width: 1000).x, 1000 - 220 - 15)
        XCTAssertTrue(EmojiSwap.bubble(width: 40, notch: 5).contains("L10.000 37.500"))
    }
}

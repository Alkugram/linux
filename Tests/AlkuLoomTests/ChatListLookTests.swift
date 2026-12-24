@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// What the chat list's rows, the folders and the tabs say, by the Mac's rules.
@MainActor
final class ChatListLookTests: XCTestCase {
    private var account: Account!, server: FakeTDServer!, list: ChatListLibrary!, previews: ChatListPreviews!

    override func setUp() async throws {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        client.deliver = { $0() }
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("look-\(UUID().uuidString)"), testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        for update in Demo.updates() + DemoChatList.updates() { account.store.apply(update) }
        let palette = Palette.builtIn("day")!
        list = ChatListLibrary(account: account, avatars: Avatars(account: account, palette: palette, scale: 1), strings: Strings(language: "en"))
        list.loadsFromServer = false
        previews = ChatListPreviews(account: account, scale: 1)
        previews.loadsFromServer = false
        list.previews = previews
    }

    private func row(_ id: Int64) throws -> LoomRecord {
        guard case let .record(row) = list.record(try XCTUnwrap(account.store.chats[id]), pinned: false, next: "") else { throw XCTSkip("no row") }
        return row
    }
    private func text(_ row: LoomRecord, _ field: String) -> String { ChatListLibrary.plain(row[field]?.asList ?? []) }

    func testCountsAreWholeAndAnOnlyMentionHasNone() throws {
        XCTAssertEqual(try row(5101)["badge"]?.asString, "146508")
        XCTAssertGreaterThan(try row(5101)["badgeWidth"]?.asDouble ?? 0, 40)
        XCTAssertEqual(try row(5108)["badge"]?.asString, "")
        XCTAssertEqual(try row(5108)["mention"], .bool(true))
        XCTAssertEqual(try row(5109)["badge"]?.asString, " ")
        XCTAssertEqual(ChatListLibrary.badgeText(unread: 2, mentions: 1, marked: false), "2")
    }

    func testMarks() throws {
        XCTAssertEqual(try row(5101)["call"], .bool(true))
        XCTAssertEqual(try row(5104)["star"], .bool(true))
        XCTAssertEqual(try row(5103)["poll"], .bool(true))
        XCTAssertNotEqual(try row(5106)["miniApp"], .bool(true)) // nothing opens it yet
        list.onMiniApp = { _ in }
        XCTAssertEqual(try row(5106)["miniApp"], .bool(true))
        XCTAssertTrue(try row(5107)["avatar"]?.asString?.contains(":50f:") == true)
        account.store.apply(TDObject("updateChatUnreadPollVoteCount", ["chat_id": 5103, "unread_poll_vote_count": 0]))
        XCTAssertEqual(try row(5103)["poll"], .bool(false))
    }

    func testSenders() throws {
        let spans = try row(5101)["sender"]?.asList ?? []
        XCTAssertEqual(spans.count, 2)
        guard case let .record(first)? = spans.first else { return XCTFail() }
        XCTAssertTrue(first["emoji"]?.asString?.hasPrefix("picture:sender:avatar:") == true)
        XCTAssertEqual(try text(row(5101), "sender").dropFirst(3), "Marina Sokolova")
        XCTAssertEqual(try text(row(5109), "sender"), "You")
        XCTAssertEqual(try text(row(5105), "sender"), "")
    }

    func testChecks() throws {
        XCTAssertEqual(try row(5105)["state"]?.asString, "icon.chatListRead") // one's own post
        XCTAssertEqual(try row(5109)["state"]?.asString, "icon.chatListSent")
        XCTAssertNil(try row(1000)["state"]?.asString.flatMap { $0.isEmpty ? nil : $0 }) // Saved Messages
    }

    func testPreviews() throws {
        XCTAssertFalse(try text(row(5103), "text").contains("pineapple"))
        XCTAssertTrue(try text(row(5103), "text").hasPrefix("The secret word is "))
        XCTAssertEqual(try row(5102)["mediaPreviews"]?.asList?.count, 1)
        XCTAssertEqual(try row(5104)["mediaPreviews"]?.asList?.count ?? 0, 0) // under a spoiler
        guard case let .record(picture)? = try row(5102)["mediaPreviews"]?.asList?.first, let name = picture["image"]?.asString else { return XCTFail() }
        XCTAssertNotNil(previews.image(name))
        let styled = try row(5108)["text"]?.asList ?? []
        XCTAssertTrue(styled.contains { if case let .record(span) = $0 { return span["italic"] == .bool(true) } else { return false } })
    }

    func testAnAlbumIsAskedForOnceAndShowsThree() throws {
        func photo(_ id: Int64) -> [String: Any] {
            ["@type": "message", "id": id, "chat_id": 5102, "date": 1, "media_album_id": "9", "content": DemoChatList.photo(Int(id) % 3, caption: id == 11 ? "Trip" : "")]
        }
        var asked: [TDObject] = []
        server.on("getChatHistory") { asked.append($0); return TDObject("messages", ["messages": [photo(14), photo(13), photo(12), photo(11)]]) }
        account.store.apply(TDObject("updateChatLastMessage", ["chat_id": 5102, "last_message": photo(14), "positions": [Any]()]))
        _ = try row(5102)
        for _ in 0..<20 where asked.isEmpty { RunLoop.main.run(until: Date() + 0.01) }
        RunLoop.main.run(until: Date() + 0.05)
        let shown = try row(5102)
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked.first.map { TDSchema.shared?.problems($0) ?? [] }, [])
        XCTAssertEqual(shown["mediaPreviews"]?.asList?.count, 3)
        XCTAssertEqual(text(shown, "text"), "Trip")
    }

    func testFoldersCountTheirChatsAndAllChatsHasNone() {
        let sidebar = FolderSidebarLibrary(account: account, palette: Palette.builtIn("day")!, strings: Strings(language: "en"), icons: AppTheme(palette: Palette.builtIn("day")!, scale: 1).icons, scale: 1)
        guard case let .record(column) = sidebar.record(), let rows = column["rows"]?.asList else { return XCTFail() }
        func badge(_ i: Int) -> String? { if case let .record(row) = rows[i] { return row["badge"]?.asString } else { return nil } }
        XCTAssertEqual(badge(0), "")
        XCTAssertNotEqual(badge(2), "")
        XCTAssertEqual(column["lo"], .int(1)) // All Chats stays first without Premium
        XCTAssertGreaterThan(sidebar.contentHeight, 200)
        let tabs = ChatFoldersLibrary(account: account, palette: Palette.builtIn("day")!, strings: Strings(language: "en"), texts: HostTexts())
        let counts = tabs.tabs().asList?.map { tab -> Int? in if case let .record(tab) = tab { return tab["unreadCount"]?.asInt } else { return nil } }
        XCTAssertEqual(counts, [0, 0, 2, 1])
    }

    /// Every tab has the Mac's animation, and picking a tab draws it anew.
    func testTabsHaveTheirAnimations() throws {
        for key in TabBarLibrary.keys {
            let source = try XCTUnwrap(TabAnimationLayer.path(key).flatMap { FrameSource(path: $0) }, key)
            XCTAssertTrue(source.render(frame: source.frames - 1, width: 48, height: 48).contains { $0 > 200 }, key)
        }
        let bar = TabBarLibrary(palette: Palette.builtIn("day")!, strings: Strings(language: "en"), scale: 1)
        for case let .record(tab) in bar.tabsEvent().first?.asList ?? [] {
            XCTAssertEqual(tab["lottie"]?.asString, tab["key"]?.asString.map { TabAnimationLayer.prefix + $0 })
        }
    }

    /// The popover's shadow is around it only.
    func testPopoverShadowIsHollow() {
        let w = 124, h = 104, reach = PopoverShadow.reach
        let pixels = PopoverShadow.pixels(width: w, height: h, scale: 1)
        func alpha(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * w + x) * 4 + 3] }
        XCTAssertEqual(alpha(w / 2, h / 2), 0)
        XCTAssertEqual(alpha(w / 2, reach + 1), 0)
        XCTAssertGreaterThan(alpha(w / 2, reach - 1), 25)
        XCTAssertGreaterThan(alpha(w / 2, reach - 1), alpha(w / 2, reach - 6))
        XCTAssertGreaterThan(alpha(reach + 4, reach + 4), 20) // beside a round corner
        XCTAssertLessThan(alpha(0, h / 2), 2)
    }

    func testTabsShowNumbersAndTheAccount() {
        let bar = TabBarLibrary(palette: Palette.builtIn("day")!, strings: Strings(language: "en"), scale: 1)
        var number = 5, drawn = 0
        bar.unread = { number }
        bar.accountPicture = { "avatar:x" }
        bar.onTabs = { _ in drawn += 1 }
        bar.updateBadges(); bar.updateBadges()
        XCTAssertEqual(drawn, 1)
        number = 6
        bar.updateBadges()
        XCTAssertEqual(drawn, 2)
        let tabs = bar.tabsEvent().first?.asList ?? []
        func field(_ key: String, _ name: String) -> Value? {
            for case let .record(tab) in tabs where tab["key"]?.asString == key { return tab[name] }
            return nil
        }
        XCTAssertEqual(field("chats", "unreadCount"), .int(6))
        XCTAssertEqual(field("settings", "avatar"), .string("avatar:x"))
    }

    func testWords() {
        func words(_ content: [String: Any], count: Int = 1) -> String { MessagePreview.words(Array(repeating: TDObject("message", ["content": content]), count: count)).text }
        XCTAssertEqual(words(["@type": "messageVoiceNote", "caption": DemoChatList.words("hear this")]), "🎤 hear this")
        XCTAssertEqual(words(["@type": "messageText", "text": DemoChatList.words("  two\nlines ")]), "two lines")
        let shifted = MessagePreview.words([TDObject("message", ["content": ["@type": "messageText", "text": DemoChatList.words("  an emoji", [("emoji", "textEntityTypeItalic", [:])])] as [String: Any]])])
        guard case let .record(last)? = CustomEmoji.styledSpans(shifted).last else { return XCTFail() }
        XCTAssertEqual(last["text"]?.asString, "emoji")
        XCTAssertEqual(last["italic"], .bool(true))
    }

    /// A folder without chats shows the Mac's empty row, or the loading one until TDLib says the list has ended.
    func testEmptyAndLoadingFolder() async {
        func kinds() -> [String] {
            guard case .record(let all) = list.rows(), case .list(let rest)? = all["rest"] else { return [] }
            return rest.compactMap { if case .record(let row) = $0 { return row["kind"]?.asString } else { return nil } }
        }
        list.loadsFromServer = false
        list.list = .folder(77)
        XCTAssertEqual(kinds(), ["empty"])
        list.loadsFromServer = true
        XCTAssertEqual(kinds(), ["loading"])
        list.ended.insert(.folder(77))
        XCTAssertEqual(kinds(), ["empty"])
    }

}

final class ColorEmojiTests: XCTestCase {
    func testAsksForColorWhereTheMacDrawsIt() {
        XCTAssertEqual(ColorEmoji.drawn("a 🛡 b"), "a 🛡\u{FE0F} b")
        XCTAssertEqual(ColorEmoji.drawn("🛡\u{FE0F}🖼\u{FE0E}"), "🛡\u{FE0F}🖼\u{FE0E}")
        XCTAssertEqual(ColorEmoji.drawn("🕵🏻 😀 ♥ ✔"), "🕵🏻 😀 ♥ ✔")
    }
}

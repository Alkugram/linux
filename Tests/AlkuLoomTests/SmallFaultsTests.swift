@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUICore
import TDClient
import XCTest

/// Small differences from the Mac that were found after the features were in.
@MainActor
final class SmallFaultsTests: XCTestCase {
    var folder: URL!
    var account: Account!
    var palette: Palette!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("small-\(UUID().uuidString)")
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: FakeTDServer()))
        for update in Demo.updates() { account.store.apply(update) }
        palette = try XCTUnwrap(Palette.builtIn("day"))
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    func fields(_ value: Value?) -> LoomRecord? { if case let .record(r)? = value { return r }; return nil }

    func testACollectiblesColoursAndSymbolsBehindAReply() throws {
        for message in Demo.lookMessages(now: 1_700_000_000) { account.history.insert([message]) }
        let history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: .shared)
        history.loadsFromServer = false
        XCTAssertNil(history.replyMarks(author: Demo.lookChat).pattern)
        account.store.apply(TDObject("updateChatAccentColors", ["chat_id": Demo.lookChat, "accent_color_id": 0, "background_custom_emoji_id": "77"]))
        XCTAssertEqual(history.replyMarks(author: Demo.lookChat).pattern, 77)
        account.store.apply(TDObject("updateChatAccentColors", ["chat_id": Demo.lookChat, "accent_color_id": 0, "background_custom_emoji_id": "0", "upgraded_gift_colors": [
            "@type": "upgradedGiftColors", "id": "1", "model_custom_emoji_id": "5", "symbol_custom_emoji_id": "6", "light_theme_colors": [0x112233, 0x445566], "dark_theme_colors": [1, 2]] as [String: Any]]))
        XCTAssertEqual(history.replyMarks(author: Demo.lookChat).pattern, 6)
        XCTAssertEqual(history.replyMarks(author: Demo.lookChat).gift, 5)
        XCTAssertEqual(history.replyTones(author: Demo.lookChat, incoming: true), BarTones(main: RGBA(hex: 0x112233), secondary: RGBA(hex: 0x445566)))
        // The symbols of ChatLoomDrawnReply: the first 176/3 from the right, 38/3 wide; one less beside a collectible.
        let pattern = ChatHistoryLibrary.replyPattern("x", width: 300, hasGift: true)
        XCTAssertEqual(pattern.count, 7)
        XCTAssertEqual(ChatHistoryLibrary.replyPattern("x", width: 300, hasGift: false).count, 8)
        XCTAssertEqual(fields(pattern[0])?["x"]?.asDouble ?? 0, 300 - 176.0 / 3 - 19.0 / 3, accuracy: 0.01)
        XCTAssertEqual(fields(pattern[0])?["opacity"]?.asDouble ?? 0, 0.3 * (1 - 0.44), accuracy: 0.001)
        // The row carries the collectible at once; its symbol comes when its file is here.
        history.width = 700
        history.show(Demo.lookChat)
        let reply = try XCTUnwrap(fields(fields(history.rows(forMessage: 60_002).first.flatMap { history.presentations[$0] })?["reply"]))
        XCTAssertEqual(reply["gift"]?.asString, CustomEmoji.name(5))
    }

    func testTheOpenChatsRowShowsItsLastMessageInPlaceOfTheDraft() throws {
        let list = ChatListLibrary(account: account, avatars: Avatars(account: account, palette: palette, scale: 1), strings: .shared)
        let row = try XCTUnwrap(fields(list.record(try XCTUnwrap(account.store.chats[3002]), pinned: false, next: "")))
        XCTAssertEqual(fields(row["text"]?.asList?.first)?["color"]?.asString, "red")
        let opened = try XCTUnwrap(fields(row["withoutDraft"]))
        XCTAssertNil(fields(opened["text"]?.asList?.first)?["color"]?.asString)
        XCTAssertEqual(opened["dateContext"], .null)
        XCTAssertNil(fields(list.record(try XCTUnwrap(account.store.chats[2001]), pinned: false, next: ""))?["withoutDraft"])
    }

    func testAPackWithOneFormForEveryNumberIsNotEnglish() {
        let ru = Strings(language: "ru")
        XCTAssertEqual(ru.plural("Business.GreetingMessage.NoActivity.Days", 14), "14 д.")
        XCTAssertEqual(AppEnvironment(strings: ru).formatted("Business.GreetingMessage.NoActivity.Days_other", [.int(14)]), "14 д.")
        XCTAssertEqual(Strings(language: "en").plural("Business.GreetingMessage.NoActivity.Days", 14), "14 Days")
    }

    func testAPremiumNoticeEndsInItsLink() {
        XCTAssertEqual(ModalHost.toastWords("Subscribe to **Premium**. [Read More]()").text, "Subscribe to Premium.")
        XCTAssertEqual(ModalHost.toastWords("Subscribe to **Premium**. [Read More]()").link, "Read More")
        XCTAssertEqual(ModalHost.toastWords("Only [here]", link: "Learn More...").text, "Only [here]")
        XCTAssertEqual(ModalHost.toastWords("Only [here]", link: "Learn More...").link, "Learn More...")
    }

    func testTheStatusNeedsPremium() {
        let settings = SettingsLibrary(account: account, avatars: Avatars(account: account, palette: palette, scale: 1), strings: .shared, settings: LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent("small-faults-\(UUID()).json")))
        var asked = 0
        settings.onPremium = { asked += 1 }
        if settings.isPremium { return XCTFail("the demo's account has Premium") }
        settings.openEmojiStatus()
        XCTAssertEqual(asked, 1)
    }

    /// A name without a file leaves an empty place on its page (the boosts' header had none).
    func testEveryAnimationOfTheDocumentsIsHere() throws {
        let folder = URL(fileURLWithPath: try XCTUnwrap(AuthAnimationLayer.path("discussion"))).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Loom")
        let name = try NSRegularExpression(pattern: "lottie:([A-Za-z0-9_]+)")
        var missing = Set<String>()
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "loom" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in name.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let found = String(text[Range(match.range(at: 1), in: text)!])
                if AuthAnimationLayer.path(found) == nil { missing.insert(found) }
            }
        }
        XCTAssertEqual(missing, [])
    }

    func testAHashtagsMessagesAsAChat() async throws {
        func post(_ chat: Int64, _ id: Int64, _ text: String) -> TDObject {
            TDObject("message", ["id": id, "chat_id": chat, "date": 1_760_000_000 - Int(id), "is_channel_post": true, "sender_id": ["@type": "messageSenderChat", "chat_id": chat] as [String: Any],
                                 "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": text, "entities": [Any]()] as [String: Any]] as [String: Any]])
        }
        let sent = account.client.recorder
        var asked: [TDObject] = []
        account.client.recorder = { request in
            asked.append(request)
            return request.type == "searchPublicMessagesByTag" ? TDObject("foundMessages", ["messages": [post(4102, 7, "third #a").fields, post(4101, 7, "again").fields], "next_offset": ""]) : sent?(request)
        }
        // Two channels may have a message of the same number.
        let room = account.replies.room(tag: "#a", onlyMy: false, found: [post(4101, 7, "first #a"), post(4102, 9, "second #a")], next: "more")
        account.replies.enter(room)
        XCTAssertEqual(account.history.messages(room).map(\.text), ["second #a", "first #a"])
        let newest = try XCTUnwrap(account.history.messages(room).last)
        XCTAssertEqual(account.replies.origin(room, newest.id)?.chat, 4101)
        XCTAssertEqual(account.replies.origin(room, newest.id)?.message, 7)
        let older = await account.loadOlderHistory(room, before: try XCTUnwrap(account.history.messages(room).first?.id))
        XCTAssertEqual(older, 1, "a message found twice comes once")
        XCTAssertEqual(account.history.messages(room).first?.text, "third #a")
        XCTAssertEqual(asked.last?.string("offset"), "more")
        // Nothing can be written or told there.
        let count = asked.count
        account.client.send(TDObject("sendMessage", ["chat_id": room, "input_message_content": ["@type": "inputMessageText"] as [String: Any]]))
        account.client.send(TDObject("deleteMessages", ["chat_id": room, "message_ids": [newest.id]]))
        XCTAssertEqual(asked.count, count)
        account.replies.leave(room)
        XCTAssertTrue(account.history.messages(room).isEmpty)
    }

    func testAnotherAccountsMarksBeforeItIsOpened() {
        var info = AccountInfo(userId: 2001, firstName: "A", lastName: "", phone: "1", testDC: false, isPremium: true)
        XCTAssertEqual(PeerMarks.other(info, nil).mark, "icon.peerPremium")
        info.isPremium = nil
        XCTAssertEqual(PeerMarks.other(info, nil).mark, "")
        info.marks = .init(mark: "old", width: 16, isScam: false, isFake: false, isVerified: false)
        XCTAssertEqual(PeerMarks.other(info, nil).mark, "old")
        // The open account knows the person: their status now.
        XCTAssertEqual(PeerMarks.other(info, account.store).mark, PeerMarks.remembered(account.store.users[2001]!.raw).mark)
        XCTAssertNotEqual(PeerMarks.other(info, account.store).mark, "old")
    }
}

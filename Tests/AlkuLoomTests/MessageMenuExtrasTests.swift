@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// The message menu's readers, stickers and forwarding on a fake TDLib.
@MainActor
final class MessageMenuExtrasTests: XCTestCase {
    var demo: DemoServer!
    var account: Account!
    var history: ChatHistoryLibrary!
    var extras: MessageMenuExtras!
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("menu-\(UUID().uuidString)")

    override func setUp() async throws {
        demo = DemoServer()
        demo.log = { _ in }
        demo.installMenu()
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let avatars = Avatars(account: account, palette: palette, scale: 1)
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: .shared)
        history.loadsFromServer = false
        account.history.insert(Demo.messages(now: Date(timeIntervalSince1970: 1_700_000_000)))
        extras = MessageMenuExtras(account: account, history: history, avatars: avatars, strings: .shared)
        extras.patience = 5
    }

    func add(_ content: [String: Any], id: Int64 = 90_001, chat: Int64 = 3001, reactions: [[String: Any]] = []) throws -> HistoryMessage {
        account.history.insert([TDObject("message", ["id": id, "chat_id": chat, "date": 1_700_000_100, "is_outgoing": true, "content": content,
                                                     "sender_id": ["@type": "messageSenderUser", "user_id": 1000] as [String: Any],
                                                     "interaction_info": ["@type": "messageInteractionInfo", "reactions": ["@type": "messageReactions", "reactions": reactions] as [String: Any]] as [String: Any]])])
        return try XCTUnwrap(account.history.messages(chat).first { $0.id == id })
    }
    let text: [String: Any] = ["@type": "messageText", "text": ["@type": "formattedText", "text": "Hi"] as [String: Any]]
    func checked(_ type: String) throws -> TDObject {
        let request = try XCTUnwrap(demo.server.requests(type).last)
        XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [])
        return request
    }

    func testReadersOfAnOwnMessageInAGroup() async throws {
        let found = await extras.load(try add(text), properties: nil, full: nil, protected: false)
        XCTAssertEqual(found.readers?.viewers.count, 4)
        XCTAssertEqual(extras.readersMenu()?.items.count, 4)
        _ = try checked("getMessageViewers")
        var opened: Int64?
        extras.onOpenPeer = { opened = $0 }
        let menu = try XCTUnwrap(extras.readersMenu())
        menu.pick(menu.items[1].id)
        XCTAssertEqual(opened, 2003)
    }

    func testReactionsNameWhoReactedWithTheirEmoji() async throws {
        let message = try add(text, reactions: [["@type": "messageReaction", "type": ["@type": "reactionTypeEmoji", "emoji": "🔥"], "total_count": 2, "is_chosen": false]])
        let found = await extras.load(message, properties: nil, full: nil, protected: false)
        XCTAssertEqual(found.readers?.reacted.count, 2)
        XCTAssertEqual(extras.readersMenu()?.items.first?.detail, "🔥")
        XCTAssertEqual(extras.readersMenu()?.items.count, 4)
        _ = try checked("getMessageAddedReactions")
    }

    func testAPrivateChatShowsWhenItWasRead() async throws {
        let found = await extras.load(try add(text, chat: 2001), properties: nil, full: nil, protected: false)
        XCTAssertEqual(found.readers?.readDate, 1_700_000_400)
        XCTAssertNil(extras.readersMenu())
        _ = try checked("getMessageReadDate")
    }

    func testAStickerBecomesAFavourite() async throws {
        let sticker: [String: Any] = ["@type": "messageSticker", "sticker": ["@type": "sticker", "set_id": "77", "sticker": ["@type": "file", "id": 501] as [String: Any]] as [String: Any]]
        demo.server.on("getFavoriteStickers") { _ in TDObject("stickers", ["stickers": [[String: Any]]()]) }
        let message = try add(sticker)
        let found = await extras.load(message, properties: nil, full: nil, protected: false)
        XCTAssertEqual(found.stickerSet, 77)
        XCTAssertEqual(found.stickerFavorite, false)
        XCTAssertTrue(extras.pick("sticker.favorite", message, at: .zero, in: .zero, menu: MenuOverlay()))
        for _ in 0..<100 where demo.server.requests("addFavoriteSticker").isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(try checked("addFavoriteSticker").object("sticker")?.int("id"), 501)
        // Protected content offers nothing that takes it out.
        let closed = await extras.load(message, properties: nil, full: nil, protected: true)
        XCTAssertNil(closed.stickerSet)
    }

    func testForwardingWithoutNamesAndCaptions() async throws {
        account.forwardMessages([10_013], from: 3001, to: [2001], asCopy: true, removeCaption: true)
        for _ in 0..<100 where !account.history.messages(2001).contains(where: { $0.text.hasPrefix("Morning") }) { try await Task.sleep(nanoseconds: 5_000_000) }
        let request = try checked("forwardMessages")
        XCTAssertTrue(request.bool("send_copy"))
        XCTAssertTrue(request.bool("remove_caption"))
        XCTAssertTrue(account.history.messages(2001).contains { $0.text.hasPrefix("Morning") })
    }

    func testTheForwardSubmenuNamesEachChatOnce() throws {
        var sent: Int64?, more = false
        let menu = try XCTUnwrap(extras.forwardMenu({ sent = $0 }, more: { more = true }))
        let chats = menu.items.map(\.id).filter { $0.hasPrefix("chat:") }
        XCTAssertEqual(chats.count, Set(chats).count)
        XCTAssertEqual(chats.first, "chat:1000")
        menu.pick("chat:2001"); menu.pick("more")
        XCTAssertEqual(sent, 2001)
        XCTAssertTrue(more)
        XCTAssertFalse(try XCTUnwrap(menu.submenu?(MenuItem("folders", "", ""))).items.isEmpty)
    }

    func testANameThatIsTakenGetsANumber() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertEqual(MessageMenuExtras.free("a.jpg", in: folder.path), folder.path + "/a.jpg")
        try Data().write(to: folder.appendingPathComponent("a.jpg"))
        XCTAssertEqual(MessageMenuExtras.free("a.jpg", in: folder.path), folder.path + "/a (1).jpg")
    }
}

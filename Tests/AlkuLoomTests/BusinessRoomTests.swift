@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// Quick replies, and that nothing written in one's own chat can reach a person.
@MainActor
final class BusinessRoomTests: BusinessTestCase {
    static let person: Int64 = 2050
    var pane: ChatPaneLibrary!
    var history: ChatHistoryLibrary!
    var opened: [Int64] = []
    var replies: QuickReplies { account.replies }

    override func setUp() async throws {
        try await super.setUp()
        // As for a real user: whatever tells others is let through to the server, where the tests see it.
        account.setRunMode(shot: false, demo: false)
        let palette = try XCTUnwrap(Palette.builtIn("day")), avatars = Avatars(account: account, palette: palette, scale: 1), strings = Strings(language: "en")
        pane = ChatPaneLibrary(account: account, avatars: avatars, strings: strings)
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: strings)
        history.loadsFromServer = false
        opened = []
        business.openRoom = { [weak self] in self?.opened.append($0) }
        replies.load()
        await wait("list") { self.replies.isLoaded && self.replies.shortcuts.count == 4 }
        server.reset()
    }

    /// Opens a shortcut's room as RoomHost does.
    @discardableResult
    func enter(_ name: String) async -> Int64 {
        let room = replies.room(named: name)
        replies.enter(room)
        history.show(room)
        pane.show(room)
        if let shortcut = replies.shortcut(named: name) { await wait("messages of \(name)") { self.account.history.messages(room).count == shortcut.count } }
        return room
    }

    private static func keys(_ value: Any) -> Set<String> {
        if let fields = value as? [String: Any] { return fields.reduce(into: Set(fields.keys)) { $0.formUnion(keys($1.value)) } }
        return (value as? [Any])?.reduce(into: []) { $0.formUnion(keys($1)) } ?? []
    }

    /// Whatever came to the server names no chat at all, and sends nothing but to a shortcut.
    func assertNothingLeft(_ what: String = "", file: StaticString = #filePath, line: UInt = #line) {
        for request in server.requests {
            let keys = Self.keys(request.fields)
            XCTAssertTrue(keys.isDisjoint(with: ["chat_id", "from_chat_id", "chat_ids", "user_id"]), "\(what): \(request)", file: file, line: line)
            XCTAssertFalse(TDRooms.names(request), "\(what): \(request)", file: file, line: line)
            XCTAssertTrue(request.type.contains("QuickReply") || request.type.hasPrefix("get"), "\(what): \(request.type)", file: file, line: line)
        }
    }

    private func text(_ text: String) -> [String: Any] { ["@type": "inputMessageText", "text": ["@type": "formattedText", "text": text, "entities": [Any]()] as [String: Any]] }
    private func file(_ path: String) -> [String: Any] { ["@type": "inputFileLocal", "path": path] }
    private var photo: [String: Any] { ["@type": "inputMessagePhoto", "photo": ["@type": "inputPhoto", "photo": file("/tmp/a.jpg"), "width": 10, "height": 10] as [String: Any]] }
    private var document: [String: Any] { ["@type": "inputMessageDocument", "document": ["@type": "inputDocument", "document": file("/tmp/a.pdf")] as [String: Any]] }
    private var voice: [String: Any] { ["@type": "inputMessageVoiceNote", "voice_note": ["@type": "inputVoiceNote", "voice_note": file("/tmp/a.ogg"), "duration": 3, "waveform": ""] as [String: Any]] }
    private var round: [String: Any] { ["@type": "inputMessageVideoNote", "video_note": ["@type": "inputVideoNote", "video_note": file("/tmp/a.mp4"), "duration": 3, "length": 240] as [String: Any]] }
    private var sticker: [String: Any] { ["@type": "inputMessageSticker", "sticker": ["@type": "inputSticker", "sticker": ["@type": "inputFileId", "id": 5] as [String: Any], "width": 512, "height": 512] as [String: Any]] }

    // MARK: Nothing leaves a room

    func testTypedTextGoesToTheShortcut() async {
        await enter("prices")
        pane.field.set("And a cup of tea")
        XCTAssertTrue(pane.submit())
        XCTAssertTrue(pane.field.content.isEmpty)
        await wait("added") { self.replies.shortcut(named: "prices")?.count == 2 }
        let sent = server.requests("addQuickReplyShortcutMessage")
        XCTAssertEqual(sent.map { $0.string("shortcut_name") }, ["prices"])
        XCTAssertEqual(sent.first?.object("input_message_content")?.object("text")?.string("text"), "And a cup of tea")
        XCTAssertEqual(account.history.messages(pane.chatId ?? 0).last?.text, "And a cup of tea")
        assertNothingLeft()
    }

    func testEveryKindOfMessageGoesToTheShortcut() async {
        let room = await enter("prices")
        for (name, content) in [("photo", photo), ("file", document), ("voice", voice), ("round", round), ("sticker", sticker)] {
            server.reset()
            XCTAssertTrue(pane.send([[content]]), name)
            await wait(name) { !self.server.requests("addQuickReplyShortcutMessage").isEmpty }
            assertNothingLeft(name)
        }
        server.reset()
        XCTAssertTrue(pane.send([[photo, photo]]))
        await wait("album") { !self.server.requests("addQuickReplyShortcutMessageAlbum").isEmpty }
        // A recording takes its options from the pane and sends by itself.
        account.send(content: voice, to: room, options: pane.optionsForSending())
        await wait("recording") { !self.server.requests("addQuickReplyShortcutMessage").isEmpty }
        assertNothingLeft("album and recording")
    }

    func testAnswersStayInTheRoom() async {
        let room = await enter("address")
        pane.setReply(302)
        XCTAssertTrue(pane.send([[text("answer")]]))
        await wait("sent") { !self.server.requests("addQuickReplyShortcutMessage").isEmpty }
        XCTAssertEqual(server.requests("addQuickReplyShortcutMessage").first?.int("reply_to_message_id"), 302)
        // An answer to a message of a real chat, begun there: the chat stays out of it.
        account.send(content: text("elsewhere"), to: room, options: { var o = SendOptions(); o.reply = .message(1 << 20, chat: Self.person, quote: nil); return o }())
        await wait("sent too") { self.server.requests("addQuickReplyShortcutMessage").count == 2 }
        XCTAssertEqual(server.requests("addQuickReplyShortcutMessage").last?.int("reply_to_message_id"), 0)
        assertNothingLeft()
    }

    func testForwardsAreRefusedBothWays() async {
        let room = await enter("address")
        var failures = 0
        account.forwardMessages([301], from: room, to: [Self.person], comment: "look") { if case .failure = $0 { failures += 1 } }
        account.forwardMessages([1 << 20], from: Self.person, to: [room]) { if case .failure = $0 { failures += 1 } }
        account.send(content: ["@type": "inputMessageForwarded", "from_chat_id": Self.person, "message_id": 1 << 20], to: room) { if case .failure = $0 { failures += 1 } }
        await wait("refused") { failures == 3 }
        XCTAssertEqual(server.requests.map(\.type).filter { $0 != "loadQuickReplyShortcutMessages" }, [])
    }

    func testWhatAQuickReplyCannotHoldIsRefused() async {
        await enter("prices")
        var told: [String] = []
        pane.onNotice = { told.append($0) }
        for type in ["inputMessagePoll", "inputMessageChecklist", "inputMessageInvoice", "inputMessagePaidMedia"] { XCTAssertFalse(pane.send([[["@type": type]]]), type) }
        XCTAssertEqual(told.count, 4)
        XCTAssertEqual(server.requests.map(\.type).filter { $0 != "loadQuickReplyShortcutMessages" }, [])
    }

    /// Everything a chat's window does by itself, and requests nobody thought of.
    func testRequestsAboutTheRoomNeverReachTheServer() async {
        let room = await enter("prices")
        for type in ["openChat", "viewMessages", "sendChatAction", "setChatDraftMessage", "closeChat", "deleteChatHistory", "deleteChat", "pinChatMessage", "addMessageReaction", "reportChat", "createCall",
                     "getChat", "searchChatMessages", "setChatMessageSender", "sendQuickReplyShortcutMessages"] {
            let field = type == "createCall" ? "user_id" : "chat_id"
            _ = try? await account.client.request(TDObject(type, [field: room]))
        }
        _ = try? await account.client.request(TDObject("getUserFullInfo", ["user_id": room]))
        _ = try? await account.client.request(TDObject("createPrivateChat", ["user_id": room]))
        _ = try? await account.client.request(TDObject("addChatMembers", ["chat_id": Self.person, "user_ids": [room]]))
        replies.send(4, to: room)
        XCTAssertEqual(server.requests.map(\.type).filter { $0 != "loadQuickReplyShortcutMessages" }, [])
        XCTAssertFalse(TDRooms.contains(Self.person))
        XCTAssertFalse(TDRooms.contains(-4_999_999_999_999), "a secret chat or a monoforum is no room")
    }

    func testALateUploadStillGoesToTheShortcut() async {
        let room = await enter("prices")
        let options = pane.optionsForSending()
        pane.show(Self.person)
        history.show(Self.person)
        replies.leave(room)
        XCTAssertNil(account.store.chats[room])
        server.reset()
        account.send(content: voice, to: room, options: options)
        await wait("sent") { !self.server.requests("addQuickReplyShortcutMessage").isEmpty }
        XCTAssertEqual(server.requests("addQuickReplyShortcutMessage").first?.string("shortcut_name"), "prices")
        XCTAssertEqual(server.requests.filter { $0.type.hasPrefix("send") }.map(\.type), [])
        XCTAssertNil(account.store.chats[room], "the room stays closed")
    }

    /// What was begun in the room (a file chosen, a caption typed) must not be sent once another chat is shown, and the other way round.
    func testThePlaceTellsARoomFromAChat() async {
        pane.show(Self.person)
        let there = pane.destination
        await enter("prices")
        let here = pane.destination
        XCTAssertNotEqual(there, here)
        pane.field.set("half a reply")
        pane.show(Self.person)
        XCTAssertNotEqual(pane.destination, here)
        XCTAssertNil(pane.room)
        XCTAssertEqual(pane.destination, there)
    }

    func testEditingAndDeleting() async {
        let room = await enter("address")
        pane.setEdit(301)
        pane.field.set("We moved")
        XCTAssertTrue(pane.submit())
        await wait("edited") { self.account.history.messages(room).first?.text == "We moved" }
        XCTAssertEqual(server.requests("editQuickReplyMessage").first?.int("shortcut_id"), 3)
        account.deleteMessages(room, [302, 303], revoke: true)
        await wait("deleted") { self.replies.shortcut(named: "address")?.count == 1 }
        XCTAssertEqual(server.requests("deleteQuickReplyShortcutMessages").first?.ints("message_ids"), [302, 303])
        assertNothingLeft()
        // The last message goes with the shortcut; the next one makes it again under another id.
        account.deleteMessages(room, [301], revoke: true)
        await wait("gone") { self.replies.shortcut(named: "address") == nil }
        XCTAssertEqual(account.history.messages(room).count, 0)
        XCTAssertNotNil(pane.roomQuestion)
        XCTAssertTrue(pane.send([[text("again")]]))
        await wait("made again") { self.replies.shortcut(named: "address")?.count == 1 }
        await wait("shown") { self.account.history.messages(room).map(\.text) == ["again"] }
        XCTAssertNil(pane.roomQuestion)
        assertNothingLeft()
    }

    func testARenamedReplyKeepsItsRoom() async {
        let room = await enter("prices")
        account.client.send(TDObject("setQuickReplyShortcutName", ["shortcut_id": 4, "name": "cost"]))
        await wait("renamed") { self.replies.target(room) == .shortcut(name: "cost") }
        XCTAssertTrue(pane.send([[text("more")]]))
        await wait("sent") { !self.server.requests("addQuickReplyShortcutMessage").isEmpty }
        XCTAssertEqual(server.requests("addQuickReplyShortcutMessage").first?.string("shortcut_name"), "cost")
        XCTAssertEqual(replies.shortcuts.count, 4)
    }

    func testTheLimitClosesTheComposer() async {
        account.store.apply(TDObject("updateOption", ["name": "quick_reply_shortcut_message_count_max", "value": ["@type": "optionValueInteger", "value": "3"]]))
        await enter("address")
        XCTAssertEqual(pane.composerMode(), .restricted)
        XCTAssertFalse(pane.send([[text("one too many")]]))
        await enter("prices")
        XCTAssertEqual(pane.composerMode(), .send)
        XCTAssertFalse(pane.send([[photo, photo, photo]]))
        assertNothingLeft()
    }

    // MARK: The list

    func testTheListAndItsActions() async throws {
        let page = try open("business.quickreplies")
        await ready(page, "replies")
        guard case let .list(items) = value(page, "replies.items") else { return XCTFail("no items") }
        XCTAssertEqual(items.compactMap { if case let .record(r) = $0 { return r["id"]?.text } else { return nil } }, ["hello", "address", "prices", "thanks"])
        XCTAssertEqual(value(page, "replies.limit"), .int(19), "the greeting has a place of its own")
        page.handle("open", [.string("address")])
        await wait("open") { self.opened == [self.replies.room(named: "address")] }
        page.handle("reordered", [.int(0), .int(2)])
        await wait("order") { self.replies.shortcuts.map(\.name) == ["address", "prices", "hello", "thanks"] }
        page.handle("remove", [.string("thanks")])
        XCTAssertTrue(server.requests("deleteQuickReplyShortcut").isEmpty, "asks first")
        page.handle("removeConfirmed")
        await wait("removed") { self.replies.shortcuts.count == 3 }
        XCTAssertEqual(server.requests("deleteQuickReplyShortcut").first?.int("shortcut_id"), 5)
    }

    func testNames() async {
        XCTAssertEqual(BusinessLibrary.cleanName(" /sale! "), "sale")
        business.askName("prices")
        modals.top?.finish(.string("cost"))
        await wait("renamed") { self.replies.shortcut(named: "cost")?.id == 4 }
        business.askName(nil)
        modals.top?.finish(.string("sale"))
        await wait("room") { self.opened == [self.replies.room(named: "sale")] }
        XCTAssertNil(replies.shortcut(named: "sale"), "made by its first message only")
    }

    func testSuggestions() async {
        var chosen: [Int64] = [], edits = 0
        let all = business.suggestions("", choose: { chosen.append($0.id) }, edit: { edits += 1 })
        XCTAssertEqual(all.count, 5)
        XCTAssertEqual(business.suggestions("PR", choose: { _ in }, edit: {}).map(\.id), ["quickReplySettings", "shortcut.4"])
        XCTAssertEqual(business.suggestions("zzz", choose: { _ in }, edit: {}).count, 0)
        replies.send(4, to: Self.person)
        await wait("sent") { !self.server.requests("sendQuickReplyShortcutMessages").isEmpty }
        XCTAssertEqual(server.requests("sendQuickReplyShortcutMessages").first?.int("chat_id"), Self.person)
    }
}

@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// AlkuGram's chat features on a stand-in TDLib: what is drawn, and exactly what is sent.
@MainActor
final class AlkuGramChatsTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var pane: ChatPaneLibrary!
    var history: ChatHistoryLibrary!
    var settings: LocalSettings!
    var before: LocalSettings!
    let group: Int64 = 3001, person: Int64 = 2001

    override func setUp() async throws {
        before = LocalSettings.shared
        settings = LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent("chats-\(UUID().uuidString).json"))
        LocalSettings.shared = settings
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("chats-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        account.client.deliver = { $0() }
        for update in Demo.updates() { account.store.apply(update) }
        for message in Demo.messages() { account.history.insert([message]) }
        let palette = try XCTUnwrap(Palette.builtIn("day")), avatars = Avatars(account: account, palette: palette, scale: 1)
        pane = ChatPaneLibrary(account: account, avatars: avatars, strings: .shared)
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: .shared)
        history.loadsFromServer = false
        history.width = 700
    }
    override func tearDown() async throws { LocalSettings.shared = before }

    func set(_ key: String, _ value: Any) { settings.set("alkugram." + key, value) }
    func texts() -> [String] { server.requests("sendMessage").compactMap { $0.object("input_message_content")?.object("text")?.string("text") } }
    func checkSchema(_ types: String..., line: UInt = #line) {
        for type in types { for request in server.requests(type) { XCTAssertEqual(TDSchema.shared?.problems(request) ?? [], [], line: line) } }
    }

    // MARK: Avatars

    func faces(_ chat: Int64) -> [(name: String, x: Double, y: Double)] {
        history.show(chat)
        history.publish()
        return history.presentations.values.flatMap { value -> [(name: String, x: Double, y: Double)] in
            guard case let .record(row) = value, case let .record(chrome)? = row["chrome"], case let .list(faces)? = chrome["av"] else { return [] }
            return faces.compactMap { if case let .record(face) = $0, let n = face["n"]?.asString { return (n, face["x"]?.asDouble ?? 0, face["y"]?.asDouble ?? 0) } else { return nil } }
        }
    }

    func testGroupAvatars() {
        XCTAssertFalse(faces(group).isEmpty)
        set("hideGroupAvatars", true)
        XCTAssertTrue(faces(group).isEmpty)
    }

    func testUnreadCountOnAvatars() throws {
        let sender = try XCTUnwrap(account.history.messages(group).last { $0.isIncoming }?.senderUserId)
        func unread(_ count: Int) { account.store.apply(TDObject("updateChatReadInbox", ["chat_id": sender, "last_read_inbox_message_id": 1, "unread_count": count])) }
        unread(0)
        XCTAssertFalse(faces(group).contains { $0.name.hasPrefix("alkuUnread:0") })
        unread(1234)
        let badge = try XCTUnwrap(faces(group).first { $0.name.hasPrefix("alkuUnread:999+:") })
        let face = try XCTUnwrap(faces(group).first { !$0.name.hasPrefix("alkuUnread") })
        XCTAssertGreaterThan(badge.x, face.x)
        let image = try XCTUnwrap(AvatarUnread.image(badge.name, scale: 2))
        XCTAssertEqual(image.height, 32)
        XCTAssertTrue(faces(person).allSatisfy { !$0.name.hasPrefix("alkuUnread") }, "not in a private chat")
        set("unreadCountOnAvatars", false)
        XCTAssertFalse(faces(group).contains { $0.name.hasPrefix("alkuUnread") })
    }

    func testTheBadgesPlace() {
        XCTAssertEqual(AvatarUnread.frame(5), CGRect(x: 24, y: 22, width: 16, height: 16))
        XCTAssertEqual(AvatarUnread.frame(5000).maxX, 40, accuracy: 0.01)
    }

    // MARK: Bot buttons

    func testABotButtonsMenu() {
        func button(_ action: ReplyMarkup.Action) -> [String] { ReplyMarkup.Button(text: "Go", emoji: nil, style: .normal, action: action).copies.map(\.text) }
        XCTAssertEqual(button(.url("https://a.b")), ["Go", "https://a.b"])
        XCTAssertEqual(button(.callback(Data("vote:1".utf8).base64EncodedString())), ["Go", "vote:1"])
        XCTAssertEqual(button(.callback(Data([0xff, 0x01]).base64EncodedString())), ["Go", "ff01"])
        XCTAssertEqual(button(.switchInline(query: "", .current)), ["Go"])
        XCTAssertEqual(button(.pay), ["Go"])
    }

    // MARK: Triple click

    func testATripleClick() throws {
        let actions = ChatActions(account: account, strings: .shared, pane: pane, history: history, menu: MenuOverlay())
        pane.show(person); history.show(person)
        let message = try XCTUnwrap(account.history.messages(person).last { !$0.isService && $0.delivery == .sent && $0.deletedAt == nil && $0.reactions.isEmpty })
        pane.setReply(message.id)
        XCTAssertTrue(actions.tripleClicked(message.id))
        XCTAssertNil(pane.replyTo, "the double click's reply goes")
        let premium = account.store.users[try XCTUnwrap(account.store.myId)]?.isPremium ?? false
        XCTAssertEqual(server.requests("addMessageReaction").map { $0.object("reaction_type")?.string("emoji") }, premium ? ["👍", "❤", "🔥"] : ["👍"])
        checkSchema("addMessageReaction")
        server.reset()
        set("tripleTapEnabled", false)
        XCTAssertFalse(actions.tripleClicked(message.id))
        XCTAssertTrue(server.requests.isEmpty)
    }

    // MARK: Several times, long texts

    func testSeveralTimes() {
        pane.show(person)
        XCTAssertFalse(pane.mayRepeat, "an empty field")
        pane.field.set("ping")
        XCTAssertTrue(pane.mayRepeat)
        var waits: [Double] = [], later: [() -> Void] = []
        pane.submitRepeatedly(3, pause: 1.5) { waits.append($0); later.append($1) }
        XCTAssertEqual(waits, [0, 1.5, 3])
        XCTAssertTrue(pane.field.isBlank)
        XCTAssertEqual(texts(), [], "nothing before its time")
        // Another chat meanwhile: they still go where they were meant for.
        pane.show(group)
        later.forEach { $0() }
        XCTAssertEqual(texts(), ["ping", "ping", "ping"])
        XCTAssertEqual(Set(server.requests("sendMessage").compactMap { $0.int("chat_id") }), [person])
        checkSchema("sendMessage")
    }

    func testALongText() throws {
        pane.show(person)
        let long = String(repeating: "word ", count: 1000).trimmingCharacters(in: .whitespaces)
        var asked: (Int, Int)?, answer: ((LongText) -> Void)?
        pane.onLongText = { asked = ($0, $1); answer = $2 }
        pane.field.set(long)
        XCTAssertFalse(pane.submit())
        XCTAssertEqual(asked?.0, 4999); XCTAssertEqual(asked?.1, 2)
        XCTAssertTrue(server.requests("sendMessage").isEmpty); XCTAssertFalse(pane.field.isBlank, "the text stays until the answer")
        answer?(.split)
        XCTAssertEqual(texts().count, 2); XCTAssertTrue(pane.field.isBlank)
        server.reset(); asked = nil
        set("longTextMode", 1)
        pane.field.set(long)
        pane.submit()
        XCTAssertNil(asked)
        let sent = try XCTUnwrap(server.requests("sendMessage").first?.object("input_message_content"))
        XCTAssertEqual(sent.type, "inputMessageDocument")
        let path = try XCTUnwrap(sent.object("document")?.object("document")?.string("path"))
        XCTAssertEqual((path as NSString).lastPathComponent, "message.txt")
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), long)
        XCTAssertTrue(pane.field.isBlank)
        checkSchema("sendMessage")
        server.reset(); set("longTextMode", 2)
        pane.field.set(long); pane.submit()
        XCTAssertEqual(texts().count, 2)
        server.reset(); set("longTextMode", 0)
        pane.field.set("short"); pane.submit()
        XCTAssertEqual(texts(), ["short"])
    }

    // MARK: Delete Unread

    func testDeleteUnread() throws {
        var clock = 1000.0, timers: [(Double, () -> Void)] = []
        let deleter = UnreadAutoDelete(account: account, settings: settings)
        deleter.now = { clock }
        deleter.later = { timers.append(($0, $1)) }
        func send(_ id: Int64, to chat: Int64) { deleter.handle(TDObject("updateMessageSendSucceeded", ["old_message_id": 1, "message": ["@type": "message", "id": id, "chat_id": chat] as [String: Any]])) }
        func read(_ id: Int64) { account.store.apply(TDObject("updateChatReadOutbox", ["chat_id": person, "last_read_outbox_message_id": id])) }
        let first: Int64 = 9_000_000 << 20, second = first + (1 << 20)
        send(first, to: person)
        XCTAssertTrue(deleter.entries.isEmpty, "off unless a time is chosen")
        set("deleteUnreadAfter", 60)
        send(first, to: person); send(second, to: person)
        send(second, to: group); send(second, to: 1000)
        XCTAssertEqual(deleter.entries.map(\.message), [first, second], "private chats with others only")
        XCTAssertTrue(timers.isEmpty, "not before TDLib has caught up")
        clock = 1100
        deleter.handle(TDObject("updateConnectionState", ["state": ["@type": "connectionStateReady"] as [String: Any]]))
        read(first)
        timers.last?.1()
        let request = try XCTUnwrap(server.requests("deleteMessages").first)
        XCTAssertEqual(request["message_ids"] as? [Int64], [second], "the read one stays")
        XCTAssertTrue(request.bool("revoke")); XCTAssertEqual(request.int("chat_id"), person)
        XCTAssertEqual(server.requests("deleteMessages").count, 1); checkSchema("deleteMessages")
        XCTAssertTrue(deleter.entries.isEmpty)
    }

    func testDeleteUnreadWaitsForItsTimeAndAsksForAnUnknownChat() {
        var clock = 1000.0, timers: [(Double, () -> Void)] = []
        let deleter = UnreadAutoDelete(account: account, settings: settings)
        deleter.now = { clock }
        deleter.later = { timers.append(($0, $1)) }
        deleter.entries = [.init(account: account.store.myId ?? 0, chat: 777_777, message: 5 << 20, deadline: 1200)]
        deleter.handle(TDObject("updateConnectionState", ["state": ["@type": "connectionStateReady"] as [String: Any]]))
        timers.last?.1()
        XCTAssertTrue(server.requests("deleteMessages").isEmpty); XCTAssertEqual(deleter.entries.count, 1)
        clock = 1300
        timers.last?.1()
        XCTAssertEqual(server.requests("getChat").count, 1)
        XCTAssertTrue(server.requests("deleteMessages").isEmpty)
    }

    // MARK: Folders

    func testHideAllChats() {
        let all = account.shownFolders
        XCTAssertTrue(all.contains(.main)); XCTAssertEqual(account.folderPlace(1), 1)
        set("hideAllChatsFolder", true)
        XCTAssertEqual(account.shownFolders, all.filter { $0 != .main })
        XCTAssertEqual(account.folderPlace(0), 1, "All Chats is first, unseen")
        account.store.apply(TDObject("updateChatFolders", ["chat_folders": [] as [Any], "main_chat_list_position": 0]))
        XCTAssertEqual(account.shownFolders, [.main], "without folders it stays")
    }

    // MARK: Mass block

    func testMassBlockExceptions() async {
        let menu = ChatMenuController(account: account, strings: .shared, pane: pane, menu: MenuOverlay())
        func member(_ id: Int64, _ status: String) -> [String: Any] {
            ["@type": "chatMember", "member_id": ["@type": "messageSenderUser", "user_id": id] as [String: Any], "status": ["@type": status] as [String: Any]]
        }
        func user(_ id: Int64, bot: Bool = false, contact: Bool = false) {
            account.store.apply(TDObject("updateUser", ["user": ["@type": "user", "id": id, "first_name": "u", "is_contact": contact, "type": ["@type": bot ? "userTypeBot" : "userTypeRegular"] as [String: Any]] as [String: Any]]))
        }
        user(1); user(2); user(3, bot: true); user(4, contact: true); user(5)
        let members = [member(1, "chatMemberStatusMember"), member(2, "chatMemberStatusAdministrator"), member(3, "chatMemberStatusMember"), member(4, "chatMemberStatusMember"),
                       member(5, "chatMemberStatusMember"), member(account.store.myId ?? 0, "chatMemberStatusMember")]
        for type in ["getSupergroupMembers", "getBasicGroupFullInfo"] { server.on(type, TDObject("chatMembers", ["total_count": members.count, "members": members])) }
        server.on("getBlockedMessageSenders", TDObject("messageSenders", ["total_count": 1, "senders": [["@type": "messageSenderUser", "user_id": 5]]]))
        var ids = await menu.massBlockTargets(group, block: true)
        XCTAssertEqual(ids, [1], "without admins, bots, contacts, the blocked and oneself")
        for name in ["massBlockSkipAdmins", "massBlockSkipBots", "massBlockSkipContacts"] { set(name, false) }
        ids = await menu.massBlockTargets(group, block: true)
        XCTAssertEqual(ids, [1, 2, 3, 4])
        XCTAssertTrue(server.requests("setMessageSenderBlockList").isEmpty, "nobody is blocked by looking")
    }

    // MARK: To the first unread message

    func testTheButtonToUnread() {
        let buttons = ChatNavigation.buttons(mentions: 0, reactions: 2, unread: 3, scrollerShown: true, toUnread: true, x: 10, scrollerY: 400, strings: .shared)
        XCTAssertEqual(buttons.map(\.id), ["reactions", "unread"]); XCTAssertEqual(buttons.map(\.y), [344, 288])
    }
}

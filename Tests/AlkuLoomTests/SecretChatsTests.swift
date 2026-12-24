@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
@testable import TDClient
import XCTest

/// Secret chats: what goes to TDLib and what must not, what the chat, the list and the profile show, against a fake TDLib whose
/// requests are checked with the schema.
@MainActor
final class SecretChatsTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var pane: ChatPaneLibrary!
    let person: Int64 = 2003, secret = DemoSecretChats.first

    override func setUp() async throws {
        server = FakeTDServer()
        let client = TDClient(fake: server)
        client.deliver = { $0() }
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("secret-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: client)
        for update in Demo.updates() { account.store.apply(update) }
        DemoSecretChats.install(server, account: account, state: nil)
        account.store.apply(TDObject("updateNewChat", ["chat": DemoSecretChats.chat(1000, person, "Lena")]))
        state(.ready)
        pane = ChatPaneLibrary(account: account, avatars: Avatars(account: account, palette: try XCTUnwrap(Palette.builtIn("day")), scale: 1), strings: Strings.shared)
        pane.show(secret)
    }

    override func tearDown() async throws {
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl")
        for sent in server.requests { XCTAssertEqual(schema.problems(sent), [], sent.type) }
    }

    func state(_ state: SecretChatState) { account.store.apply(DemoSecretChats.secret(1000, person, state)) }

    func message(_ text: String = "hello", content: [String: Any]? = nil, outgoing: Bool = true, chat: Int64? = nil) -> HistoryMessage {
        HistoryMessage(TDObject("message", ["id": 5, "chat_id": chat ?? secret, "date": 1, "is_outgoing": outgoing,
                                            "content": content ?? ["@type": "messageText", "text": ["@type": "formattedText", "text": text] as [String: Any]] as [String: Any]]))
    }

    func testStartWaitsThenOpens() async throws {
        server.on("createNewSecretChat", TDObject("chat", DemoSecretChats.chat(2000, person, "Lena")))
        let chat = try await account.startSecretChat(with: person)
        XCTAssertEqual(server.requests("createNewSecretChat").first?.int("user_id"), person)
        XCTAssertEqual(account.store.chats[chat]?.type, "chatTypeSecret")
        XCTAssertTrue(HistoryStore.isSecret(chat))
    }

    func testStatesInTheComposer() {
        state(.waiting)
        XCTAssertEqual(pane.composerMode(), .restricted)
        XCTAssertNil(account.store.secretKey(secret))
        state(.ready)
        XCTAssertEqual(pane.composerMode(), .send)
        XCTAssertNotNil(account.store.secretKey(secret))
        state(.closed)
        XCTAssertEqual(pane.composerMode(), .delete)
    }

    func testLinksHaveNoPreviewWithoutConsent() throws {
        func disabled(_ index: Int) -> Bool? { server.requests("sendMessage")[index].object("input_message_content")?.object("link_preview_options")?.bool("is_disabled") }
        account.sendText("https://example.org", to: secret)
        account.sendText("https://example.org", to: secret, options: SendOptions(linkPreview: .init(url: "https://example.org")))
        account.sendText("https://example.org", to: person)
        account.secretLinkPreviews = true
        account.sendText("https://example.org", to: secret)
        XCTAssertEqual([disabled(0), disabled(1)], [true, true])
        XCTAssertNil(server.requests("sendMessage")[2].object("input_message_content")?["link_preview_options"])
        XCTAssertNil(server.requests("sendMessage")[3].object("input_message_content")?["link_preview_options"])
    }

    func testNothingIsForwarded() {
        var failed = false
        account.forwardMessages([1, 2], from: secret, to: [person], comment: "look") { if case .failure = $0 { failed = true } }
        XCTAssertTrue(failed)
        XCTAssertTrue(SendOptions().forward([1], from: secret, to: person, asCopy: true).isEmpty)
        XCTAssertEqual(server.requests.count, 0, "not even the comment")
        let may = MessagePermissions.guess(message(), canSend: true, isPrivate: true, canPin: true)
        XCTAssertEqual([may.canForward, may.canEdit, may.canPin], [false, false, false])
        XCTAssertTrue(may.canReply && may.canDelete)
        let voice = message(content: ["@type": "messageVoiceNote", "voice_note": ["@type": "voiceNote", "duration": 3] as [String: Any]])
        let transcriptions = Transcriptions(account: account, strings: Strings.shared)
        transcriptions.handle(TDObject("updateSpeechRecognitionTrial", ["max_media_duration": 300, "weekly_count": 2, "left_count": 2, "next_reset_date": 0]))
        XCTAssertNil(transcriptions.state(voice), "Telegram would have to hear it")
        let history = ChatHistoryLibrary(account: account, palette: Palette.builtIn("day")!, avatars: pane.avatars, strings: .shared)
        let translation = ChatTranslation(account: account, history: history, strings: Strings(language: "ru"))
        XCTAssertFalse(translation.offers(message("The weather is lovely today, let us go outside")), "Telegram would have to read it")
        XCTAssertFalse(translation.wants(message("The weather is lovely today, let us go outside", outgoing: false), to: "ru"))
        XCTAssertTrue(translation.wants(message("The weather is lovely today, let us go outside", outgoing: false, chat: person), to: "ru"), "elsewhere it is")
    }

    func testEndingDeletesOnBothSides() {
        XCTAssertEqual(account.secretRemoval(secret).map(\.type), ["deleteChat", "deleteChatHistory"])
        for request in account.secretRemoval(secret) { account.client.send(request) { _ in } }
        XCTAssertEqual(server.requests("deleteChatHistory").first?.bool("revoke"), true)
        XCTAssertEqual(account.secretRemoval(secret).map(\.type), ["deleteChatHistory"])
    }

    func testTheKeysPicture() throws {
        XCTAssertNil(SecretChatKey(""))
        XCTAssertNil(SecretChatKey(Data(count: 20).base64EncodedString()))
        var bytes = [UInt8](repeating: 0, count: 36)
        bytes[0] = 0b11_10_01_00
        bytes[35] = 0b01_00_00_00
        let key = try XCTUnwrap(SecretChatKey(Data(bytes).base64EncodedString()))
        XCTAssertEqual(key.squares.count, 144)
        XCTAssertEqual(Array(key.squares[0..<4]), SecretChatKey.colors, "the lowest bits first")
        XCTAssertEqual(key.squares[143], SecretChatKey.colors[1])
        XCTAssertEqual([key.sha1.count, key.sha256.count], [16, 16])
        let image = try XCTUnwrap(SecretKeyImage.image(SecretKeyImage.name(key, points: 24), scale: 2))
        XCTAssertEqual([image.width, image.height], [48, 48])
    }

    func testTimer() {
        XCTAssertEqual([5, 120, 3600, 172_800, 604_800].map { ChatPaneLibrary.shortTime($0, russian: false) }, ["5s", "2m", "1h", "2d", "1w"])
        XCTAssertEqual(SecretTimer.values.flatMap(\.seconds), SecretTimer.values.flatMap(\.seconds).sorted())
        account.client.send(TDObject("setChatMessageAutoDeleteTime", ["chat_id": secret, "message_auto_delete_time": 5])) { _ in }
        account.store.apply(TDObject("updateChatMessageAutoDeleteTime", ["chat_id": secret, "message_auto_delete_time": 5]))
        guard case let .record(record) = pane.composerRecord() else { return XCTFail() }
        XCTAssertEqual(record["bell"]?.asString, "icon.chatSecretTimer")
        XCTAssertTrue(["5s", "5с"].contains(record["bt"]?.asString ?? ""))
    }

    func testKeyHashIsNotPrinted() {
        let update = DemoSecretChats.secret(1, person, .ready)
        XCTAssertFalse("\(update)".contains(DemoSecretChats.key(1)))
    }

    func testProfileOffersTheChatAndTheKey() throws {
        var peer = ProfileModel.Peer(kind: .user)
        XCTAssertTrue(ProfileModel.actions(peer, fit: 5).more.contains { $0.id == "secretChat" })
        peer.isSecretChat = true
        XCTAssertFalse(ProfileModel.actions(peer, fit: 5).more.contains { $0.id == "secretChat" })
    }
}

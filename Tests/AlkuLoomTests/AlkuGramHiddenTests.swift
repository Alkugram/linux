@testable import AlkuLoom
import AlkuCore
import AlkuTheme
import Foundation
import TDClient
import XCTest

/// The format of hidden messages, against what the Mac's own code sealed (scripts/hidden-vectors) with invented keys.
final class HiddenFormatTests: XCTestCase {
    static func key(_ name: String) -> Data { Data(AlkuGramHiddenCrypto.sha256(Data("alkugram test \(name)".utf8))) }
    static func hex(_ text: String) -> [UInt8] { stride(from: 0, to: text.count, by: 2).compactMap { UInt8(text.dropFirst($0).prefix(2), radix: 16) } }
    let mac = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/hidden-mac.json"))) as! [String: Any]

    func testKeysAndFingerprint() throws {
        let alice = try XCTUnwrap(AlkuGramHiddenCrypto.publicKey(of: Self.key("alice"))), bob = try XCTUnwrap(AlkuGramHiddenCrypto.publicKey(of: Self.key("bob"))), eve = try XCTUnwrap(AlkuGramHiddenCrypto.publicKey(of: Self.key("eve")))
        XCTAssertEqual(alice.hex, mac["alicePublic"] as? String)
        XCTAssertEqual(bob.hex, mac["bobPublic"] as? String)
        XCTAssertEqual(AlkuGramHiddenCrypto.sha256(bob).prefix(4).hex, mac["bobKeyId"] as? String)
        XCTAssertEqual(AlkuGramHiddenCrypto.fingerprint([alice], [bob, eve]).joined(), mac["fingerprint"] as? String)
        XCTAssertEqual(AlkuGramHiddenCrypto.fingerprint([eve, bob], [alice]).joined(), mac["fingerprint"] as? String, "the same on the other side")
    }

    func testOpensWhatTheMacSealed() throws {
        let messages = try XCTUnwrap(mac["messages"] as? [[String: String]])
        XCTAssertEqual(messages.count, 4)
        XCTAssertTrue(messages.contains { Self.hex($0["payload"]!)[3] == 1 }, "one of them is deflated by Apple's code")
        for message in messages {
            let payload = Self.hex(message["payload"]!), text = message["cover"]! + HiddenCarrier.invisible(payload)
            let parts = try XCTUnwrap(HiddenCarrier.split(text))
            XCTAssertEqual(parts.cover, message["cover"])
            XCTAssertEqual(parts.payload, payload)
            XCTAssertEqual(AlkuGramHiddenCrypto.open(parts.payload, with: Self.key("bob")), message["hidden"])
            XCTAssertNil(AlkuGramHiddenCrypto.open(parts.payload, with: Self.key("mallory")))
            for at in [3, 10, 36, 40, 60, payload.count - 1] {
                var changed = payload
                changed[at] ^= 1
                XCTAssertNil(AlkuGramHiddenCrypto.open(changed, with: Self.key("bob")), "byte \(at)")
            }
            for length in [0, 3, 37, 64, payload.count - 1] { XCTAssertNil(AlkuGramHiddenCrypto.open(Array(payload.prefix(length)), with: Self.key("bob"))) }
        }
    }

    func testRoundTrip() throws {
        let alice = try XCTUnwrap(AlkuGramHiddenCrypto.publicKey(of: Self.key("alice"))), bob = try XCTUnwrap(AlkuGramHiddenCrypto.publicKey(of: Self.key("bob")))
        var written: [[String: String]] = []
        for (cover, hidden) in [("ок", "встречаемся в 7"), ("люблю ❤️", "x"), ("hi 👋", String(repeating: "a long text, ", count: 90)), ("👍", "👩‍👩‍👧 \"quotes\"\nand lines"), ("", "0")] {
            let payload = try XCTUnwrap(AlkuGramHiddenCrypto.seal(hidden, for: [alice, bob, alice]))
            XCTAssertEqual(payload[36], 2, "doubled keys count once")
            for key in ["alice", "bob"] {
                XCTAssertEqual(AlkuGramHiddenCrypto.open(payload, with: Self.key(key)), hidden)
                written.append(["text": cover + HiddenCarrier.invisible(payload), "cover": cover, "hidden": hidden, "key": key])
            }
        }
        // For the Mac to open: scripts/hidden-vectors/make.sh <file>.
        if let path = ProcessInfo.processInfo.environment["ALKUGRAM_HIDDEN_OUT"] { try JSONSerialization.data(withJSONObject: written).write(to: URL(fileURLWithPath: path)) }
        XCTAssertNil(AlkuGramHiddenCrypto.seal("a", for: []))
        XCTAssertNil(AlkuGramHiddenCrypto.seal("a", for: [Data(count: 32)]), "a key of small order")
        XCTAssertNil(AlkuGramHiddenCrypto.seal("a", for: [Data(count: 31)]))
        XCTAssertNil(AlkuGramHiddenCrypto.seal("a", for: (0..<33).map { AlkuGramHiddenCrypto.publicKey(of: Self.key("\($0)"))! }))
    }

    func testOrdinaryTexts() {
        for text in ["", "ok", "❤️", "❤️❤️", String(repeating: "\u{FE0F}", count: 100)] {
            XCTAssertNil(HiddenCarrier.split(text))
            XCTAssertEqual(HiddenCarrier.coverOnly(text), text)
        }
    }

    func testMoods() {
        XCTAssertEqual(HiddenCoverMood.of("Привет, как дела?"), .greeting)
        XCTAssertEqual(HiddenCoverMood.of("когда встречаемся"), .question)
        XCTAssertEqual(HiddenCoverMood.of("которую держу"), .neutral)
        XCTAssertEqual(HiddenCoverMood.of("Thank you"), .thanks)
    }
}

/// Keys, the directory and sending, with stand-ins for both servers.
@MainActor
final class HiddenMessagesTests: XCTestCase {
    let bench = CloudBench(), keyring = MemoryKeyring()
    var time = 1_700_000_000.0
    var directory: [String: [String]] = [:]
    let theirs = AlkuGramHiddenCrypto.publicKey(of: HiddenFormatTests.key("bob"))!

    final class Box: @unchecked Sendable { var keys: [String: [String]] = [:]; var status = 200 }
    let box = Box()

    override func setUp() async throws {
        await MainActor.run { bench.chat(2001, "Marina"); bench.chat(2002, "Bot", bot: true); box.keys = ["2001": [theirs.base64EncodedString()]] }
    }
    func server() throws -> AlkuGramStandIn {
        let box = box
        return try XCTUnwrap(AlkuGramStandIn { request in
            guard request.path == "/keys/lookup" else { return .init(204) }
            let ids = request.object["ids"] as? [String] ?? []
            return .init(box.status, box.keys.filter { ids.contains($0.key) })
        })
    }
    func hidden(_ server: AlkuGramStandIn, isOpen: Bool = true) -> HiddenMessages {
        let service = AlkuGramService(standIn: server.port, isOpen: isOpen), proof = AlkuGramProof(bench.account, service)
        let hidden = HiddenMessages(bench.account, service: service, settings: bench.settings, keyring: keyring) { await proof.initData() }
        hidden.now = { [unowned self] in time }
        return hidden
    }

    func testPublishesTheKey() async throws {
        let server = try server(), hidden = hidden(server)
        await hidden.update()
        XCTAssertEqual(server.requests.map(\.path), ["/keys/register"])
        let key = try XCTUnwrap(keyring.items["hidden-1000"]), publicKey = try XCTUnwrap(AlkuGramHiddenCrypto.publicKey(of: key)).base64EncodedString()
        XCTAssertEqual(server.requests[0].object["publicKey"] as? String, publicKey)
        XCTAssertEqual(server.requests[0].object["initData"] as? String, CloudBench.initData)
        XCTAssertEqual(server.requests[0].object.count, 2)
        // The key itself is in the keyring and nowhere else.
        for case let file as URL in try XCTUnwrap(FileManager.default.enumerator(at: bench.folder, includingPropertiesForKeys: nil)) {
            guard let data = try? Data(contentsOf: file) else { continue }
            XCTAssertNil(data.range(of: Data(key.base64EncodedString().utf8)), file.path)
            XCTAssertNil(data.range(of: key), file.path)
        }
        let next = self.hidden(server)
        await next.update()
        XCTAssertEqual(server.requests.count, 1, "at most every three days")
        XCTAssertEqual(next.publicKey?.base64EncodedString(), publicKey)
        time += 4 * 86400
        await next.update()
        XCTAssertEqual(server.requests.count, 2)
        bench.settings.set(AlkuGramSwitch.hiddenEnabled.key, false)
        next.settingsChanged()
        await next.update(force: true)
        XCTAssertEqual(server.requests.last?.path, "/keys/remove")
        XCTAssertNil(next.reader)
        await next.update(force: true)
        XCTAssertEqual(server.requests.count, 3)
    }

    func testWithoutAKeyringThereIsNothing() async throws {
        let server = try server(), hidden = hidden(server)
        keyring.isAbsent = true
        await hidden.update()
        XCTAssertNil(hidden.publicKey)
        XCTAssertNotNil(hidden.problem)
        XCTAssertTrue(server.requests.isEmpty)
        keyring.isAbsent = false
        keyring.isLocked = true
        await hidden.update(force: true)
        XCTAssertEqual(keyring.prompts, 0, "the desktop is not asked by itself")
        XCTAssertTrue(keyring.items.isEmpty)
    }

    func testSealsForBothSides() async throws {
        let server = try server(), hidden = hidden(server)
        XCTAssertFalse(hidden.canHide(2002), "not for a bot")
        XCTAssertFalse(hidden.canHide(CloudBench.me))
        XCTAssertFalse(hidden.isHidden(2001))
        hidden.setHidden(2001, true)
        XCTAssertTrue(hidden.isHidden(2001))
        guard case let .text(text) = await hidden.seal("секрет", chat: 2001) else { return XCTFail() }
        XCTAssertEqual(server.requests.last?.object["ids"] as? [String], ["1000", "2001"])
        XCTAssertEqual(server.requests.last?.object.count, 1)
        let parts = try XCTUnwrap(HiddenCarrier.split(text))
        XCTAssertFalse(parts.cover.isEmpty)
        XCTAssertEqual(AlkuGramHiddenCrypto.open(parts.payload, with: HiddenFormatTests.key("bob")), "секрет")
        let message = HistoryMessage(TDObject("message", ["id": 1, "chat_id": 2001, "sender_id": ["@type": "messageSenderUser", "user_id": 2001], "date": 1, "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": text, "entities": [Any]()] as [String: Any]] as [String: Any]]))
        XCTAssertEqual(hidden.reader?.shown(message)?.text, "🤫 секрет")
        XCTAssertFalse(MessageMenu.items(for: message, permissions: MessagePermissions(canEdit: true)).contains { $0.id == "edit" })
        bench.settings.set(AlkuGramSwitch.hiddenRevealOnHold.key, true)
        hidden.settingsChanged()
        let blurred = hidden.reader?.shown(message)?.formattedText?.objects("entities").first
        XCTAssertEqual(blurred?.object("type")?.type, "textEntityTypeSpoiler")
        XCTAssertEqual(blurred?.int("offset"), 3)
        XCTAssertEqual(blurred?.int("length"), 6)
        HiddenMessages.shared = hidden.reader
        defer { HiddenMessages.shared = nil }
        XCTAssertFalse(HiddenMessages.preview(text).contains("секрет"))
    }

    func testRefusals() async throws {
        let server = try server(), hidden = hidden(server)
        hidden.setHidden(2001, true)
        guard case .refused = await hidden.seal((0..<9000).map { _ in String(UnicodeScalar(UInt8.random(in: 65...90))) }.joined(), chat: 2001) else { return XCTFail("too long") }
        // A key never seen: asked first.
        let new = AlkuGramHiddenCrypto.publicKey(of: HiddenFormatTests.key("eve"))!.base64EncodedString()
        box.keys["2001"] = [new]
        guard case let .changed(user, agree) = await hidden.seal("a", chat: 2001) else { return XCTFail("a changed key") }
        XCTAssertEqual(user, 2001)
        agree()
        guard case .text = await hidden.seal("a", chat: 2001) else { return XCTFail() }
        // One that the directory calls this account's own is asked about as well.
        box.keys["1000"] = [theirs.base64EncodedString()]
        guard case .changed(CloudBench.me, _) = await hidden.seal("a", chat: 2001) else { return XCTFail("a stranger among the own keys") }
        box.keys = [:]
        guard case .refused = await hidden.seal("a", chat: 2001) else { return XCTFail("they have no key") }
        box.status = 500
        guard case .refused = await hidden.seal("a", chat: 2001) else { return XCTFail("no answer") }
    }

    func testVerification() async throws {
        let server = try server(), hidden = hidden(server)
        let found = try await hidden.verification(2001).get()
        XCTAssertEqual(found.emoji, AlkuGramHiddenCrypto.fingerprint([theirs], [try XCTUnwrap(hidden.publicKey)]))
        XCTAssertEqual(found.devices, 1)
        XCTAssertFalse(found.hasChanged)
    }

    /// The composer: a text of a hidden chat goes sealed or not at all, and is no draft at Telegram's.
    func testTheComposerNeverSendsItInTheClear() async throws {
        let demo = bench.telegram, account = bench.account
        account.client.deliver = { $0() }
        account.setRunMode(shot: false, demo: false)
        let pane = ChatPaneLibrary(account: account, avatars: Avatars(account: account, palette: Palette.builtIn("day")!, scale: 1), strings: Strings(language: "en"))
        pane.loadsFromServer = false
        pane.show(2001)
        var notices: [String] = []
        pane.onNotice = { notices.append($0) }
        pane.hidesText = { $0 == 2001 }
        func sent() -> [TDObject] { demo.requests("sendMessage") }

        pane.field.set(FormattedText("a secret with https://example.org"))
        XCTAssertFalse(pane.submit(), "nobody to seal it")
        XCTAssertEqual(pane.field.content.text, "a secret with https://example.org")
        XCTAssertEqual(notices.count, 1)
        XCTAssertFalse(pane.mayRepeat)
        pane.submitRepeatedly(3, pause: 0) { _, send in send() }
        XCTAssertTrue(sent().isEmpty)

        // The hook answers later, as in the app.
        var answer: ((ChatPaneLibrary.OutgoingText) -> Void)?
        pane.onOutgoingText = { _, _, _, done in answer = done; return true }
        XCTAssertTrue(pane.submit())
        XCTAssertTrue(sent().isEmpty)
        answer?(.back("no key"))
        XCTAssertEqual(pane.field.content.text, "a secret with https://example.org")
        XCTAssertTrue(pane.submit())
        let sealed = "ok" + HiddenCarrier.invisible(AlkuGramHiddenCrypto.seal("a secret", for: [theirs])!)
        answer?(.sealed(sealed))
        XCTAssertEqual(sent().count, 1)
        let content = sent()[0].object("input_message_content")
        XCTAssertEqual(content?.object("text")?.string("text"), sealed)
        XCTAssertEqual(content?.object("link_preview_options")?.bool("is_disabled"), true)
        XCTAssertEqual(TDSchema.shared?.problems(sent()[0]) ?? [], [])
        XCTAssertTrue(demo.requests("getLinkPreview").isEmpty)

        let drafts = ChatDrafts(account: account, pane: pane)
        var typed = "another secret"
        drafts.readText = { typed }
        drafts.writeText = { typed = $0 }
        drafts.didOpen(2001)
        typed = "another secret"
        drafts.save()
        XCTAssertTrue(demo.requests("setChatDraftMessage").isEmpty)
        XCTAssertEqual(account.store.chats[2001]?.draft?.object("content") != nil || account.store.chats[2001]?.draft != nil, true, "kept on this computer")
        pane.hidesText = { _ in false }
        typed = "not a secret"
        drafts.save()
        XCTAssertEqual(demo.requests("setChatDraftMessage").count, 1)
    }

    func testCovers() {
        let covers = HiddenCovers(bench.settings)
        covers.set(.neutral, ["a", " b ", ""])
        XCTAssertEqual(covers.words(.neutral), ["a", "b"])
        var last = ""
        for _ in 0..<10 { let next = covers.cover(for: "нечто", chat: 1); XCTAssertNotEqual(next, last); last = next }
        covers.set(.neutral, [])
        XCTAssertEqual(covers.words(.neutral), HiddenCoverMood.neutral.defaultWords)
    }
}

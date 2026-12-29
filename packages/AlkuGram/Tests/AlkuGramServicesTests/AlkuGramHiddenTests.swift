import AlkuGramBase
import ContentDigest
import Foundation
import PlatformServices
import XCTest
@testable import AlkuGramServices

private func secret(_ name: String) -> [UInt8] { SHA256Digest.hash(Array("alkugram test \(name)".utf8)) }
private func shared(_ name: String) -> Data { Data(X25519.publicKey(of: secret(name))!) }

private final class Keyring: PlatformSecrets {
    var items: [String: Data] = [:], failure: PlatformSecretsError?, reads = 0
    private func check() throws { if let failure { throw failure } }
    func services(prefix: String) throws -> [String] { [] }
    func accounts(service: String) throws -> [String] { [] }
    func read(service: String, account: String) throws -> Data? {
        reads += 1
        try check()
        return items[service + "/" + account]
    }
    func add(_ secret: Data, service: String, account: String) throws {
        try check()
        items[service + "/" + account] = secret
    }
    func replace(_ secret: Data, service: String, account: String) throws -> Bool { throw PlatformSecretsError.failed }
    func remove(service: String, account: String) throws { throw PlatformSecretsError.failed }
}

final class AlkuGramHiddenFormatTests: XCTestCase {
    private func fixture() throws -> [String: Any] {
        let file = try XCTUnwrap(Bundle.module.url(forResource: "hidden-mac", withExtension: "json"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    private func bytes(_ text: String) -> [UInt8] { stride(from: 0, to: text.count, by: 2).compactMap { UInt8(text.dropFirst($0).prefix(2), radix: 16) } }

    func testKeysAndFingerprintAreTheMacs() throws {
        let mac = try fixture()
        XCTAssertEqual(SHA256Digest.hexadecimal([UInt8](shared("alice"))), mac["alicePublic"] as? String)
        XCTAssertEqual(SHA256Digest.hexadecimal([UInt8](shared("bob"))), mac["bobPublic"] as? String)
        XCTAssertEqual(AlkuGramHiddenCrypto.fingerprint([shared("alice")], [shared("bob"), shared("eve")]).joined(), mac["fingerprint"] as? String)
        XCTAssertEqual(AlkuGramHiddenCrypto.fingerprint([shared("eve"), shared("bob")], [shared("alice")]).joined(), mac["fingerprint"] as? String)
    }

    func testOpensWhatTheMacSealed() throws {
        let messages = try XCTUnwrap(fixture()["messages"] as? [[String: String]])
        XCTAssertEqual(messages.count, 4)
        XCTAssertTrue(messages.contains { bytes($0["payload"]!)[3] == 1 })
        for message in messages {
            let payload = bytes(message["payload"]!), parts = try XCTUnwrap(AlkuGramHiddenCarrier.split(message["cover"]! + AlkuGramHiddenCarrier.invisible(payload)))
            XCTAssertEqual(parts.cover, message["cover"])
            XCTAssertEqual(parts.payload, payload)
            XCTAssertEqual(AlkuGramHiddenCrypto.open(payload, with: secret("bob")), message["hidden"])
            XCTAssertNil(AlkuGramHiddenCrypto.open(payload, with: secret("mallory")))
            for index in [3, 10, 36, 40, 60, payload.count - 1] {
                var changed = payload
                changed[index] ^= 1
                XCTAssertNil(AlkuGramHiddenCrypto.open(changed, with: secret("bob")), "byte \(index)")
            }
            for length in [0, 3, 37, 64, payload.count - 1] { XCTAssertNil(AlkuGramHiddenCrypto.open(Array(payload.prefix(length)), with: secret("bob"))) }
        }
    }

    func testBothSidesOpenAMessage() throws {
        for text in ["встречаемся в 7", String(repeating: "a long text, ", count: 90), "👩‍👩‍👧 \"quotes\"\nand lines"] {
            let payload = try XCTUnwrap(AlkuGramHiddenCrypto.seal(text, for: [shared("alice"), shared("bob"), shared("alice")]))
            XCTAssertEqual(payload[36], 2)
            for name in ["alice", "bob"] { XCTAssertEqual(AlkuGramHiddenCrypto.open(payload, with: secret(name)), text) }
            XCTAssertNil(AlkuGramHiddenCrypto.open(payload, with: secret("eve")))
        }
        XCTAssertNil(AlkuGramHiddenCrypto.seal("a", for: []))
        XCTAssertNil(AlkuGramHiddenCrypto.seal("a", for: [Data(count: 32)]))
        XCTAssertNil(AlkuGramHiddenCrypto.seal("a", for: [Data(count: 31)]))
        XCTAssertNil(AlkuGramHiddenCrypto.seal("a", for: (0 ..< 33).map { shared("\($0)") }))
    }

    func testOrdinaryTextsAreLeftAlone() {
        for text in ["", "ok", "❤️", "❤️❤️", String(repeating: "\u{FE0F}", count: 100)] {
            XCTAssertNil(AlkuGramHiddenCarrier.split(text))
            XCTAssertEqual(AlkuGramHiddenCarrier.coverOnly(text), text)
        }
        XCTAssertEqual(AlkuGramCoverMood.of("Привет, как дела?"), .greeting)
        XCTAssertEqual(AlkuGramCoverMood.of("которую держу"), .neutral)
    }
}

final class AlkuGramHiddenTests: ServiceTestCase {
    private let keyring = Keyring()
    private var directory: [String: [String]] = [:], proofs: [String?] = []

    private func hidden(isOpen: Bool = true) -> AlkuGramHidden {
        AlkuGramHidden(service: AlkuGramService(standIn: StandInNetwork(), isOpen: { isOpen }), store: store, defaults: defaults, secrets: { [keyring] in keyring }, now: { [unowned self] in time })
    }

    private var account: AlkuGramAccount { AlkuGramAccount(id: 1000) { [unowned self] parameter, done in proofs.append(parameter); done("proof") } }

    private func serve(status: Int = 200) {
        let directory = directory
        StandInServer.start { asked in
            guard asked.path == "/keys/lookup" else { return (204, [:], Data()) }
            let ids = asked.body["ids"] as? [String] ?? []
            return (status, [:], Self.json(directory.filter { ids.contains($0.key) }))
        }
    }

    private func seal(_ hidden: AlkuGramHidden, _ text: String) -> AlkuGramHidden.Sealed? {
        var answer: AlkuGramHidden.Sealed?
        hidden.seal(text, account: 1000, peer: 2001) { answer = $0 }
        wait(for: { answer != nil })
        return answer
    }

    func testTheKeyIsPublishedAndTakenOut() throws {
        serve()
        let hidden = hidden()
        hidden.setAccounts([account])
        wait(for: { StandInServer.requests.count == 1 }); settle()
        let kept = try XCTUnwrap(keyring.items["alkugram.hidden.identity/1000"]), key = Data(try XCTUnwrap(X25519.publicKey(of: [UInt8](kept))))
        XCTAssertEqual(StandInServer.requests[0].path, "/keys/register")
        XCTAssertEqual(StandInServer.requests[0].body as? [String: String], ["initData": "proof", "publicKey": key.base64EncodedString()])
        XCTAssertEqual(proofs, [SHA256Digest.hexadecimal([UInt8](key))])
        XCTAssertFalse("\(defaults.dictionaryRepresentation())".contains(kept.base64EncodedString()))
        do {
            let next = self.hidden()
            next.setAccounts([account]); settle()
            XCTAssertEqual(StandInServer.requests.count, 1)
            XCTAssertNil(next.problem)
        }
        store.update { $0.hiddenEnabled = false }
        wait(for: { StandInServer.requests.count == 2 }); settle()
        XCTAssertEqual(StandInServer.requests[1].path, "/keys/remove")
        XCTAssertEqual(keyring.items.count, 1)
    }

    func testWithoutAKeyringNothingIsPublishedOrSent() {
        directory = ["2001": [shared("bob").base64EncodedString()]]
        serve()
        for failure in [PlatformSecretsError.unavailable, .cancelled, .failed] {
            keyring.failure = failure
            let hidden = hidden(), before = keyring.reads
            hidden.setAccounts([account]); settle()
            hidden.update(); settle()
            XCTAssertEqual(keyring.reads, before + 1, "the keyring is not asked again by itself")
            XCTAssertNotNil(hidden.problem)
            guard case .refused? = seal(hidden, "секрет") else { return XCTFail() }
        }
        XCTAssertTrue(StandInServer.requests.isEmpty)
    }

    func testADamagedKeyIsNotReplaced() {
        keyring.items["alkugram.hidden.identity/1000"] = Data([1, 2, 3])
        serve()
        guard case .refused? = seal(hidden(), "секрет") else { return XCTFail() }
        XCTAssertEqual(keyring.items["alkugram.hidden.identity/1000"], Data([1, 2, 3]))
    }

    func testAClosedRunAsksNobody() {
        serve()
        let hidden = hidden(isOpen: false)
        hidden.setAccounts([account]); settle()
        XCTAssertEqual(keyring.reads, 0)
        guard case .refused? = seal(hidden, "секрет") else { return XCTFail() }
        XCTAssertTrue(StandInServer.requests.isEmpty)
    }

    func testSealsForBothSides() throws {
        directory = ["2001": [shared("bob").base64EncodedString()], "9": ["ignored"]]
        serve()
        let hidden = hidden()
        guard case let .text(text)? = seal(hidden, "секрет") else { return XCTFail() }
        XCTAssertEqual(StandInServer.requests.map(\.path), ["/keys/lookup"])
        XCTAssertEqual(StandInServer.requests[0].body["ids"] as? [String], ["1000", "2001"])
        XCTAssertFalse(text.contains("секрет"))
        XCTAssertEqual(AlkuGramHiddenCrypto.open(try XCTUnwrap(AlkuGramHiddenCarrier.split(text)).payload, with: secret("bob")), "секрет")
        XCTAssertEqual(hidden.reveal(text), "секрет")
        XCTAssertNil(self.hidden().reveal(text))
        guard case .refused? = seal(hidden, String((0 ..< 6000).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })) else { return XCTFail("too long") }
    }

    func testNewKeysAreAskedAbout() {
        directory = ["2001": [shared("bob").base64EncodedString()]]
        serve()
        let hidden = hidden()
        guard case .text? = seal(hidden, "a") else { return XCTFail() }
        directory["2001"] = [shared("bob").base64EncodedString(), shared("eve").base64EncodedString()]
        serve()
        guard case .changed(false, _)? = seal(hidden, "a"), case let .changed(false, agree)? = seal(hidden, "a") else { return XCTFail() }
        agree()
        guard case .text? = seal(hidden, "a") else { return XCTFail() }
        directory["1000"] = [shared("mallory").base64EncodedString()]
        serve()
        guard case let .changed(true, agree)? = seal(hidden, "a") else { return XCTFail() }
        agree()
        guard case .text? = seal(hidden, "a") else { return XCTFail() }
    }

    func testNoKeyOrNoAnswerIsARefusal() {
        serve()
        guard case .refused? = seal(hidden(), "a") else { return XCTFail() }
        directory = ["2001": [shared("bob").base64EncodedString()]]
        serve(status: 500)
        guard case .refused? = seal(hidden(), "a") else { return XCTFail() }
    }

    func testVerification() {
        directory = ["2001": [shared("bob").base64EncodedString()]]
        serve()
        let hidden = hidden()
        var answer: AlkuGramHidden.Verification?
        hidden.verify(account: 1000, peer: 2001) { answer = try? $0.get() }
        wait(for: { answer != nil })
        XCTAssertEqual(answer?.emoji.count, 4)
        XCTAssertEqual(answer?.devices, 1)
        XCTAssertEqual(answer?.hasChanged, false)
    }

    func testTheModeIsOfOneAccountsChat() {
        let hidden = hidden()
        hidden.setHidden(true, account: 1000, peer: 2001)
        XCTAssertTrue(self.hidden().isHidden(account: 1000, peer: 2001))
        XCTAssertFalse(hidden.isHidden(account: 1001, peer: 2001))
        XCTAssertFalse(hidden.isHidden(account: 1000, peer: 2002))
        store.update { $0.hiddenEnabled = false }
        XCTAssertTrue(hidden.isHidden(account: 1000, peer: 2001), "nothing goes in the clear after the switch")
        hidden.setHidden(false, account: 1000, peer: 2001)
        XCTAssertFalse(hidden.isHidden(account: 1000, peer: 2001))
    }
}

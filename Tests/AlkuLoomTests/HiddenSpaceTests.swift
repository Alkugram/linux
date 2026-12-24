import AlkuCore
@testable import AlkuLoom
import Foundation
import XCTest

/// The hidden space's own files and its derivation (HiddenSpaceCrypto, HiddenSpaceStore, HiddenSpaceGate).
final class HiddenSpaceTests: XCTestCase {
    private var folder: URL!, store: HiddenSpaceStore!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("space-\(UUID().uuidString)")
        store = HiddenSpaceStore(directory: folder, parameters: .init(memoryKiB: 256, iterations: 1))
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func bytes(_ hex: String) -> Data {
        let digits = Array(hex.filter { !$0.isWhitespace })
        return Data(stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...$0 + 1]), radix: 16)! })
    }
    private func hex(_ secret: SecretBytes) -> String { secret.copyData().map { String(format: "%02x", $0) }.joined() }

    /// The published vectors of the reference Argon2, of RFC 5869 and of NIST SP 800-38A.
    func testTheDerivationIsTheStandardOne() throws {
        let password = HiddenSpaceCrypto.secret(Data("password".utf8)), salt = Data("somesalt".utf8)
        XCTAssertEqual(hex(try HiddenSpaceCrypto.argon2id(password, salt: salt, .init(memoryKiB: 65536, iterations: 2))), "09316115d5cf24ed5a15a31a3ba326e5cf32edc24702987c02b6566f61913cf7")
        XCTAssertEqual(hex(try HiddenSpaceCrypto.argon2id(password, salt: salt, .init(memoryKiB: 256, iterations: 2))), "9dfeb910e80bad0311fee20f9c0e2b12c17987b4cac90c2ef54d5b3021c68bfe")
        XCTAssertEqual(HiddenSpaceKDFParameters.standard, .init(memoryKiB: 65536, iterations: 3), "the Mac's")
        XCTAssertEqual(hex(HiddenSpaceCrypto.hkdf(HiddenSpaceCrypto.secret(Data(repeating: 0x0b, count: 22)), salt: bytes("000102030405060708090a0b0c"), info: bytes("f0f1f2f3f4f5f6f7f8f9"), length: 42)),
                       "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865")
        let sealed = try HiddenSpaceCrypto.ctr(key: HiddenSpaceCrypto.secret(bytes("603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4")),
                                               counter: bytes("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"), bytes("6bc1bee22e409f96e93d7e117393172a"))
        XCTAssertEqual(sealed, bytes("601ec313775789a5b7a7f504bbf3d228"))
    }

    func testPhrasesAreReadAlike() {
        XCTAssertEqual(HiddenSpacePhrase.normalize("  two\t words \n"), "two words")
        XCTAssertEqual(HiddenSpacePhrase.normalize("cafe\u{301} noir"), HiddenSpacePhrase.normalize("caf\u{e9} noir"))
        XCTAssertNil(HiddenSpacePhrase.normalize("short 1"))
        XCTAssertNil(HiddenSpacePhrase.normalize("a          b"), "spaces do not make it longer")
        XCTAssertNotEqual(HiddenSpacePhrase.normalize("Two words"), HiddenSpacePhrase.normalize("two words"))
    }

    func testEachPhraseOpensItsOwnChats() throws {
        XCTAssertFalse(store.isPrepared)
        XCTAssertNil(store.unlock(phrase: "first phrase"))
        try store.prepare()
        let first = try store.create(phrase: "first phrase").slot, second = try store.create(phrase: "second phrase").slot
        XCTAssertNotEqual(first.index, second.index)
        try first.setChats([5, -1_000_000_000_009], of: 1)
        try second.setChats([8], of: 1)
        try first.setChats([77], of: 2)
        let again = HiddenSpaceStore(directory: folder, parameters: .init(memoryKiB: 256, iterations: 1))
        XCTAssertEqual(again.unlock(phrase: " first  phrase")?.chats(of: 1), [5, -1_000_000_000_009])
        XCTAssertEqual(again.unlock(phrase: "first phrase")?.chats(of: 2), [77])
        XCTAssertEqual(again.unlock(phrase: "second phrase")?.chats(of: 1), [8])
        XCTAssertNil(again.unlock(phrase: "third phrase"))
        guard case .existing = try again.create(phrase: "first phrase") else { return XCTFail("one phrase, one space") }
        XCTAssertFalse(first.hintDismissed(of: 1))
        first.dismissHint(of: 1)
        XCTAssertTrue(first.hintDismissed(of: 1))
        XCTAssertFalse(second.hintDismissed(of: 1))
    }

    /// Neither the phrase nor a chat's id is in any file or file name.
    func testNothingIsReadableInTheFiles() throws {
        try store.prepare()
        try store.create(phrase: "correct horse battery").slot.setChats([123_456_789], of: 1)
        var id = Int64(123_456_789).littleEndian
        let needles = [Data("correct horse".utf8), Data("correcthorse".utf8), Data("123456789".utf8), withUnsafeBytes(of: &id) { Data($0) }]
        var files = 0
        for case let file as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)! {
            for needle in needles.prefix(3) { XCTAssertFalse(file.path.contains(String(decoding: needle, as: UTF8.self))) }
            guard let data = try? Data(contentsOf: file) else { continue }
            files += 1
            for needle in needles { XCTAssertNil(data.range(of: needle), file.lastPathComponent) }
            let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
            XCTAssertEqual((mode ?? 0) & 0o077, 0, "\(file.lastPathComponent) is only this user's")
        }
        XCTAssertGreaterThan(files, 1)
    }

    func testChangingAndDeleting() throws {
        try store.prepare()
        let slot = try store.create(phrase: "the old phrase").slot
        try slot.setChats([5], of: 1)
        _ = try store.create(phrase: "somebody else's")
        XCTAssertThrowsError(try store.changePhrase(of: slot, to: "somebody else's")) { XCTAssertEqual($0 as? HiddenSpaceError, .phraseInUse) }
        let changed = try store.changePhrase(of: slot, to: "the new phrase")
        XCTAssertNil(store.unlock(phrase: "the old phrase"))
        XCTAssertEqual(store.unlock(phrase: "the new phrase")?.chats(of: 1), [5])
        try changed.setChats([6], of: 2)
        try store.remove(changed, user: 1)
        XCTAssertEqual(store.unlock(phrase: "the new phrase")?.chats(of: 1), [], "another account's chats are still behind it")
        XCTAssertEqual(store.unlock(phrase: "the new phrase")?.chats(of: 2), [6])
        try store.remove(changed, user: 2)
        XCTAssertNil(store.unlock(phrase: "the new phrase"))
        XCTAssertNotNil(store.unlock(phrase: "somebody else's"))
    }

    /// The places that are not used look like those that are, and refreshing writes them all.
    func testADamagedFileIsNotRead() throws {
        try store.prepare()
        let slot = try store.create(phrase: "correct horse battery").slot
        try slot.setChats([5], of: 1)
        let file = slot.directory.appendingPathComponent(HiddenSpaceSlot.files(of: 1)[0])
        var data = try Data(contentsOf: file)
        data[data.count / 2] ^= 1
        try data.write(to: file)
        XCTAssertEqual(slot.chats(of: 1), [])
    }

    func testTheGateAnswersEveryTextOnce() throws {
        try store.prepare()
        let slot = try store.create(phrase: "correct horse battery").slot
        let gate = HiddenSpaceGate(store: store) { $0() }
        var answers: [String] = []
        let lock = NSLock(), done = expectation(description: "all")
        done.expectedFulfillmentCount = 4
        func ask(_ text: String) {
            gate.evaluate(text) { outcome in
                lock.withLock {
                    switch outcome {
                    case .notMatched: answers.append(text + ": no")
                    case .superseded: answers.append(text + ": late")
                    case let .matched(found): answers.append(text + ": \(found.index == slot.index)")
                    }
                }
                done.fulfill()
            }
        }
        ask("short")
        XCTAssertEqual(answers, ["short: no"], "at once: it cannot be a phrase")
        ask("correct horse batter")
        ask("correct horse battery")
        ask("correct  horse battery ")
        wait(for: [done], timeout: 20)
        XCTAssertEqual(answers.last, "correct  horse battery : true")
        XCTAssertFalse(answers.contains("correct horse battery: true") && answers.contains("correct horse battery: no"))
    }
}

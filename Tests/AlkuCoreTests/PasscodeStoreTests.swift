@testable import AlkuCore
import XCTest

final class PasscodeStoreTests: XCTestCase {
    private var folder: URL!
    private var url: URL { folder.appendingPathComponent("passcode.json") }

    override func setUp() { folder = FileManager.default.temporaryDirectory.appendingPathComponent("passcode-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func set(_ store: PasscodeStore, _ passcode: String) async -> Bool { await withCheckedContinuation { c in DispatchQueue.main.async { store.set(passcode) { c.resume(returning: $0) } } } }
    private func check(_ store: PasscodeStore, _ passcode: String) async -> PasscodeStore.Answer {
        await withCheckedContinuation { c in DispatchQueue.main.async { store.check(passcode) { c.resume(returning: $0) } } }
    }
    private func isRight(_ answer: PasscodeStore.Answer) -> Bool { if case .right = answer { return true }; return false }

    func testTheFileHoldsASaltedSlowHashAndNeverThePasscode() async throws {
        let store = PasscodeStore(url: url)
        XCTAssertFalse(store.isSet)
        let saved = await set(store, "correct horse")
        XCTAssertTrue(saved)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(text.contains("correct"))
        XCTAssertFalse(text.contains(Data("correct horse".utf8).base64EncodedString()))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
        let record = try JSONDecoder().decode(PasscodeStore.Record.self, from: Data(contentsOf: url))
        XCTAssertGreaterThanOrEqual(record.n * record.r * 128, 64 << 20, "64 MB for each guess")
        guard case let .right(key) = await check(store, "correct horse") else { return XCTFail("the right one") }
        XCTAssertEqual(key.count, 32)
        XCTAssertNotEqual(key, record.hash)
        XCTAssertFalse(text.contains(key.base64EncodedString()), "the database's half is not stored")
        let first = record.hash
        _ = await set(store, "correct horse")
        let again = try JSONDecoder().decode(PasscodeStore.Record.self, from: Data(contentsOf: url))
        XCTAssertNotEqual(first, again.hash, "a new salt each time")
    }

    func testWrongOnesWaitLongerAndASecondStartRemembers() async throws {
        var time = Date(timeIntervalSince1970: 1_000_000)
        let store = PasscodeStore(url: url)
        store.now = { time }
        _ = await set(store, "1234")
        for _ in 0..<5 { let answer = await check(store, "0000"); XCTAssertEqual(answer, .wrong) }
        var answer = await check(store, "1234")
        XCTAssertEqual(answer, .wait(5), "even the right one waits")
        let restarted = PasscodeStore(url: url)
        restarted.now = { time }
        XCTAssertEqual(restarted.wait, 5)
        time += 6
        answer = await check(restarted, "0000")
        XCTAssertEqual(answer, .wrong)
        XCTAssertEqual(restarted.wait, 10)
        time += 11
        answer = await check(restarted, "1234")
        XCTAssertTrue(isRight(answer))
        XCTAssertEqual(restarted.wait, 0)
    }

    func testADamagedFileStaysLocked() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: url)
        let store = PasscodeStore(url: url)
        XCTAssertTrue(store.isSet)
        let answer = await check(store, "")
        XCTAssertEqual(answer, .wrong)
        XCTAssertTrue(store.remove())
        XCTAssertFalse(store.isSet)
    }

    func testTheTimeoutIsKeptAndThePassWorksOnce() async throws {
        let store = PasscodeStore(url: url)
        _ = await set(store, "1234")
        XCTAssertEqual(store.timeout, 300)
        store.timeout = nil
        _ = await set(store, "4321")
        XCTAssertNil(PasscodeStore(url: url).timeout, "changing the passcode keeps auto-lock off")
        let pass = try XCTUnwrap(store.makePass())
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains(pass))
        let next = PasscodeStore(url: url)
        XCTAssertTrue(next.takePass(pass))
        XCTAssertFalse(PasscodeStore(url: url).takePass(pass), "once")
        _ = next.makePass()
        XCTAssertFalse(next.takePass("bm9wZQ=="))
        XCTAssertFalse(next.takePass(nil))
        _ = store.makePass()
        store.now = { Date() + 60 }
        XCTAssertFalse(store.takePass(pass), "too late")
    }

    func testStrength() {
        XCTAssertEqual(["", "1234", "password1", "blue7Kite", "vR9#kq2!Lm8z"].map(passcodeStrength), [0, 1, 1, 2, 3])
    }
}

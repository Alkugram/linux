@testable import AlkuCore
import Foundation
import TDClient
import XCTest

/// The databases' keys against real TDLib, offline, with accounts that never existed. Each interruption is thrown at a named
/// point; what comes after works with new objects on what is on the disk, as a new process would.
@MainActor final class DatabaseKeysTests: XCTestCase {
    private var root: URL!
    private var keyring: MemoryKeyring!
    private struct Interrupted: Error {}

    override func setUp() async throws {
        TDClient.execute(TDObject("setLogVerbosityLevel", ["new_verbosity_level": 0]))
        root = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        keyring = MemoryKeyring()
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func folder(_ name: String) -> URL { root.appendingPathComponent(name) }
    private var passcodeURL: URL { root.appendingPathComponent("passcode.json") }
    private var stores: [PasscodeStore] = []
    /// A new process: nothing in memory.
    private func start() -> (keys: DatabaseKeys, passcode: PasscodeStore) {
        let passcode = PasscodeStore(url: passcodeURL)
        stores.append(passcode)
        return (DatabaseKeys(root: root, keyring: keyring, passcode: passcode), passcode)
    }
    private func text(_ name: String) throws -> String { try String(contentsOf: DatabaseKeys.recordURL(folder(name)), encoding: .utf8) }
    private func set(_ store: PasscodeStore, _ passcode: String) async -> Bool { await withCheckedContinuation { c in store.set(passcode) { c.resume(returning: $0) } } }
    private func turnOff(_ store: PasscodeStore) async -> Bool { await withCheckedContinuation { c in store.turnOff { c.resume(returning: $0) } } }
    private func check(_ store: PasscodeStore, _ passcode: String) async -> Bool {
        await withCheckedContinuation { c in store.check(passcode) { if case .right = $0 { c.resume(returning: true) } else { c.resume(returning: false) } } }
    }
    /// The key's account is signed in and TDLib took the first key offered.
    @discardableResult
    private func opens(_ name: String, _ keys: DatabaseKeys, encrypted: Bool = true, file: StaticString = #filePath, line: UInt = #line) async throws -> Data {
        let candidates = try await keys.candidates(folder(name), prompt: true)
        let (account, outcome) = await OfflineDatabase.open(folder(name), keys: candidates)
        guard case let .opened(key) = outcome else { XCTFail("not opened", file: file, line: line); return Data() }
        XCTAssertEqual(account.authState, .ready, "still signed in", file: file, line: line)
        XCTAssertEqual(account.isEncrypted, encrypted, file: file, line: line)
        await keys.opened(folder(name), with: key)
        await OfflineDatabase.close(account)
        return key
    }
    private func encrypt(_ name: String, _ keys: DatabaseKeys) async throws {
        let (account, outcome) = await OfflineDatabase.open(folder(name), keys: try await keys.candidates(folder(name), prompt: true))
        XCTAssertNotEqual(outcome, .refused)
        defer { Task { account.close() } }
        do { try await keys.migrate(account) } catch { await OfflineDatabase.close(account); throw error }
        await OfflineDatabase.close(account)
    }
    /// The wrong key and none are refused: the database is encrypted.
    private func assertClosed(_ name: String, file: StaticString = #filePath, line: UInt = #line) async {
        let (account, outcome) = await OfflineDatabase.open(folder(name), keys: [Data(), KeySeal.random()])
        XCTAssertEqual(outcome, .refused, file: file, line: line)
        await OfflineDatabase.close(account)
    }

    func testASealedKeyOpensWithItsKeyAndNameOnly() {
        let key = KeySeal.random(), wrap = KeySeal.random()
        let sealed = KeySeal.seal(key, with: wrap, name: "a")!
        XCTAssertEqual(KeySeal.open(sealed, with: wrap, name: "a"), key)
        XCTAssertNil(KeySeal.open(sealed, with: wrap, name: "b"))
        XCTAssertNil(KeySeal.open(sealed, with: KeySeal.random(), name: "a"))
        var broken = sealed
        broken[14] ^= 1
        XCTAssertNil(KeySeal.open(broken, with: wrap, name: "a"))
        XCTAssertNotEqual(KeySeal.seal(key, with: wrap, name: "a"), sealed, "a new nonce each time")
    }

    func testANewAccountIsEncryptedFromTheStart() async throws {
        let (keys, _) = start()
        XCTAssertEqual(keys.status(folder("2")), .absent)
        let candidates = try await keys.candidates(folder("2"), prompt: true)
        XCTAssertEqual(candidates.count, 1)
        let (account, outcome) = await OfflineDatabase.open(folder("2"), keys: candidates)
        XCTAssertEqual(outcome, .opened(candidates[0]))
        await keys.opened(folder("2"), with: candidates[0])
        await OfflineDatabase.close(account)
        XCTAssertEqual(keys.status(folder("2")), .encrypted(.keyring))
        XCTAssertFalse(try text("2").contains(candidates[0].base64EncodedString()), "the key is in the keyring only")
        await assertClosed("2")
        let again = try await start().keys.candidates(folder("2"), prompt: true)
        XCTAssertEqual(again.first, candidates[0])
    }

    func testAnExistingAccountStaysAsItIsUntilAsked() async throws {
        try OfflineDatabase.write(to: folder("main"))
        let (keys, _) = start()
        XCTAssertEqual(keys.status(folder("main")), .plain)
        try await opens("main", keys, encrypted: false)
        XCTAssertEqual(keys.status(folder("main")), .plain)
        XCTAssertFalse(FileManager.default.fileExists(atPath: DatabaseKeys.recordURL(folder("main")).path))
        XCTAssertTrue(keyring.items.isEmpty)

        try await encrypt("main", keys)
        XCTAssertEqual(keys.status(folder("main")), .encrypted(.keyring))
        await assertClosed("main")
        try await opens("main", start().keys)
    }

    func testWithoutAKeyringTheKeyIsInAPrivateFile() async throws {
        for (name, setUp) in [("absent", { self.keyring.isAbsent = true }), ("locked", { self.keyring.isAbsent = false; self.keyring.isLocked = true; self.keyring.unlocks = false })] {
            setUp()
            try OfflineDatabase.write(to: folder(name))
            try await encrypt(name, start().keys)
            XCTAssertEqual(start().keys.status(folder(name)), .encrypted(.file))
            let mode = try FileManager.default.attributesOfItem(atPath: DatabaseKeys.recordURL(folder(name)).path)[.posixPermissions] as? Int
            XCTAssertEqual(mode, 0o600)
            try await opens(name, start().keys)
        }
    }

    /// The program ends at each step of the encryption; the next start still signs in, and finishes it when asked again.
    func testEveryInterruptionOfTheEncryptionKeepsTheAccount() async throws {
        for keyringIsThere in [true, false] {
            keyring.isAbsent = !keyringIsThere
            for point in ["named", "stored", "pending", "before TDLib", "after TDLib", "confirmed"] {
                let name = "\(point) \(keyringIsThere)"
                try OfflineDatabase.write(to: folder(name))
                let keys = start().keys
                var hit = false
                keys.step = { if $0 == point { hit = true; throw Interrupted() } }
                do { try await encrypt(name, keys) } catch is Interrupted {}
                XCTAssertTrue(hit, name)
                let switched = ["after TDLib", "confirmed"].contains(point)
                try await opens(name, start().keys, encrypted: switched)
                if !switched { try await encrypt(name, start().keys) }
                try await opens(name, start().keys)
                XCTAssertEqual(start().keys.status(folder(name)), .encrypted(keyringIsThere ? .keyring : .file), name)
                await assertClosed(name)
            }
        }
    }

    /// TDLib itself is interrupted while it writes its binlog anew: a part of the new one lies beside the old one, or the old
    /// one is gone and the new one not yet renamed.
    func testInterruptionsInsideTDLib() async throws {
        let name = "main", binlog = folder(name).appendingPathComponent("db/td.binlog"), new = URL(fileURLWithPath: binlog.path + ".new")
        try OfflineDatabase.write(to: folder(name))
        try await opens(name, start().keys, encrypted: false)
        let before = try Data(contentsOf: binlog)
        let keys = start().keys
        keys.step = { if $0 == "after TDLib" { throw Interrupted() } }
        do { try await encrypt(name, keys) } catch is Interrupted {}
        let after = try Data(contentsOf: binlog)
        let record = try Data(contentsOf: DatabaseKeys.recordURL(folder(name)))
        XCTAssertEqual(start().keys.status(folder(name)), .unfinished)

        try before.write(to: binlog)
        try after.prefix(after.count / 2).write(to: new)
        try await opens(name, start().keys, encrypted: false)
        try await encrypt(name, start().keys)
        try await opens(name, start().keys)

        try record.write(to: DatabaseKeys.recordURL(folder(name)))
        try FileManager.default.removeItem(at: binlog)
        try after.write(to: new)
        try await opens(name, start().keys)
        XCTAssertEqual(start().keys.status(folder(name)), .encrypted(.keyring))
    }

    func testAKeyThatCannotBeWrittenNeverReachesTDLib() async throws {
        try OfflineDatabase.write(to: folder("main"))
        keyring.isAbsent = true
        // A folder in the record's place cannot be replaced by a file.
        try FileManager.default.createDirectory(at: DatabaseKeys.recordURL(folder("main")).appendingPathComponent("x"), withIntermediateDirectories: true)
        let (account, _) = await OfflineDatabase.open(folder("main"), keys: [Data()])
        do { try await start().keys.migrate(account); XCTFail("it must refuse") } catch {}
        await OfflineDatabase.close(account)
        try FileManager.default.removeItem(at: DatabaseKeys.recordURL(folder("main")))
        try await opens("main", start().keys, encrypted: false)
    }

    // MARK: The passcode

    func testThePasscodeWrapsTheKeysOfAllAccounts() async throws {
        var original: [String: Data] = [:]
        for name in ["main", "2"] {
            keyring.isAbsent = name == "2"
            try OfflineDatabase.write(to: folder(name))
            try await encrypt(name, start().keys)
            original[name] = try await opens(name, start().keys)
        }
        keyring.isAbsent = false
        try OfflineDatabase.write(to: folder("3")) // stays without a key

        var (keys, passcode) = start()
        let saved = await set(passcode, "n3w")
        XCTAssertTrue(saved)
        XCTAssertTrue(keyring.items.isEmpty, "no key is left in the keyring")
        for name in ["main", "2"] {
            XCTAssertEqual(keys.status(folder(name)), .encrypted(.passcode))
            XCTAssertFalse(try text(name).contains(original[name]!.base64EncodedString()), "nor in the file")
        }
        XCTAssertEqual(keys.status(folder("3")), .plain)

        (keys, passcode) = start()
        XCTAssertTrue(keys.needsPasscode(folder("main")))
        do { _ = try await keys.candidates(folder("main"), prompt: true); XCTFail("not without the passcode") } catch { XCTAssertEqual(error as? DatabaseKeys.Failure, .passcodeNeeded) }
        let wrong = await check(passcode, "old")
        XCTAssertFalse(wrong)
        do { _ = try await keys.candidates(folder("main"), prompt: true); XCTFail("nor with a wrong one") } catch {}
        let right = await check(passcode, "n3w")
        XCTAssertTrue(right)
        for name in ["main", "2"] { let key = try await opens(name, keys); XCTAssertEqual(key, original[name]) }

        // Changed, then turned off.
        let changed = await set(passcode, "newer")
        XCTAssertTrue(changed)
        (keys, passcode) = start()
        let old = await check(passcode, "n3w")
        XCTAssertFalse(old)
        let new = await check(passcode, "newer")
        XCTAssertTrue(new)
        try await opens("main", keys)
        // A new account while there is a passcode is wrapped at once.
        _ = try await keys.candidates(folder("4"), prompt: true)
        XCTAssertNil(keyring.items.first)
        let off = await turnOff(passcode)
        XCTAssertTrue(off)
        XCTAssertFalse(passcode.isSet)
        for name in ["main", "2"] {
            XCTAssertEqual(start().keys.status(folder(name)), .encrypted(.keyring))
            XCTAssertFalse(try text(name).contains("sealed"))
            let key = try await opens(name, start().keys)
            XCTAssertEqual(key, original[name])
        }
    }

    /// The program ends at each step of setting, changing and turning off the passcode, with two accounts. Afterwards either the
    /// old or the new passcode is in force, and with it (or without one) every account opens.
    func testEveryInterruptionOfAPasscodeChange() async throws {
        enum Change: String, CaseIterable { case set, change, turnOff }
        for change in Change.allCases {
            for (point, count) in [("rewrapped", 1), ("rewrapped", 2), ("before passcode", 1), ("after passcode", 1), ("wrapped", 1), ("wrapped", 2)] {
                try? FileManager.default.removeItem(at: root)
                keyring.items = [:]
                for name in ["1", "2"] { try OfflineDatabase.write(to: folder(name)); try await encrypt(name, start().keys) }
                var (keys, passcode) = start()
                if change != .set {
                    _ = await set(passcode, "first")
                    (keys, passcode) = start()
                    let right = await check(passcode, "first")
                    XCTAssertTrue(right)
                    try await opens("1", keys)
                }
                var left = count
                keys.step = { if $0 == point { left -= 1; if left <= 0 { throw Interrupted() } } }
                if change == .turnOff { _ = await turnOff(passcode) } else { _ = await set(passcode, "second") }

                let what = "\(change) \(point) \(count)"
                (keys, passcode) = start()
                keys.repairPasscode()
                if passcode.isSet {
                    var right = await check(passcode, "second")
                    if !right { right = await check(passcode, "first") }
                    XCTAssertTrue(right, what)
                }
                for name in ["1", "2"] { try await opens(name, keys) }
                for name in ["1", "2"] {
                    XCTAssertEqual(start().keys.status(folder(name)), .encrypted(passcode.isSet ? .passcode : .keyring), what)
                    let record = try JSONDecoder().decode(DatabaseKeys.Record.self, from: Data(contentsOf: DatabaseKeys.recordURL(folder(name))))
                    XCTAssertEqual(record.passcodes.count, passcode.isSet ? 1 : 0, what)
                }
            }
        }
    }

    func testALostPasscodeFileComesBackFromTheKeysRecord() async throws {
        try OfflineDatabase.write(to: folder("main"))
        try await encrypt("main", start().keys)
        _ = await set(start().passcode, "n3w")
        for damage in [nil, Data("{".utf8)] as [Data?] {
            if let damage { try damage.write(to: passcodeURL) } else { try FileManager.default.removeItem(at: passcodeURL) }
            let (keys, passcode) = start()
            keys.repairPasscode()
            XCTAssertTrue(passcode.isSet, "removing the file does not open the window")
            let right = await check(passcode, "n3w")
            XCTAssertTrue(right)
            try await opens("main", keys)
        }
    }

    func testAKeyringThatIsLockedOrAbsentLosesNothing() async throws {
        try OfflineDatabase.write(to: folder("main"))
        try await encrypt("main", start().keys)
        keyring.isLocked = true
        keyring.unlocks = false
        do { _ = try await start().keys.candidates(folder("main"), prompt: true); XCTFail("locked") } catch { XCTAssertEqual(error as? DatabaseKeys.Failure, .keyring(.locked)) }
        // A passcode set meanwhile: the key stays in the keyring, and is wrapped when it can be read.
        var (keys, passcode) = start()
        let saved = await set(passcode, "n3w")
        XCTAssertTrue(saved)
        XCTAssertEqual(keys.status(folder("main")), .encrypted(.keyring))
        keyring.isAbsent = true
        do { _ = try await start().keys.candidates(folder("main"), prompt: true); XCTFail("absent") } catch { XCTAssertEqual(error as? DatabaseKeys.Failure, .keyring(.absent)) }
        keyring.isAbsent = false
        keyring.unlocks = true
        (keys, passcode) = start()
        _ = await check(passcode, "n3w")
        try await opens("main", keys)
        XCTAssertEqual(keys.status(folder("main")), .encrypted(.passcode))
        XCTAssertTrue(keyring.items.isEmpty)
        // Turned off without a keyring: the key goes to the file, not away.
        keyring.isAbsent = true
        let off = await turnOff(passcode)
        XCTAssertTrue(off)
        XCTAssertEqual(start().keys.status(folder("main")), .encrypted(.file))
        try await opens("main", start().keys)
    }

    func testAKeyringThatLostTheKeyIsNotTakenForAnEmptyOne() async throws {
        try OfflineDatabase.write(to: folder("main"))
        try await encrypt("main", start().keys)
        let items = keyring.items
        keyring.items = [:]
        do { _ = try await start().keys.candidates(folder("main"), prompt: true); XCTFail("lost") } catch { XCTAssertEqual(error as? DatabaseKeys.Failure, .keyring(.notFound)) }
        keyring.items = items.mapValues { _ in KeySeal.random() }
        do { _ = try await start().keys.candidates(folder("main"), prompt: true); XCTFail("another key") } catch { XCTAssertEqual(error as? DatabaseKeys.Failure, .wrongKey) }
        keyring.items = items
        try await opens("main", start().keys)
    }

    func testTheRestartStaysUnlockedAndAForgottenAccountLeavesTheKeyring() async throws {
        try OfflineDatabase.write(to: folder("main"))
        try await encrypt("main", start().keys)
        await start().keys.discard(folder("main"))
        XCTAssertTrue(keyring.items.isEmpty)
        try FileManager.default.removeItem(at: folder("main"))

        try OfflineDatabase.write(to: folder("2"))
        try await encrypt("2", start().keys)
        let (keys, passcode) = start()
        XCTAssertNil(keys.handover)
        _ = await set(passcode, "n3w")
        let handover = try XCTUnwrap(keys.handover)
        let next = start().keys
        next.take(handover: handover)
        XCTAssertFalse(next.needsPasscode(folder("2")))
        try await opens("2", next)
    }

    /// A request sent before `start` wakes TDLib, which asks for its parameters: it must not get the empty key meanwhile, or a new
    /// account's database would be made without one and an encrypted one would look lost.
    func testParametersWaitForStart() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("early-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let account = OfflineDatabase.account(folder)
        var opened: Data?
        account.onDatabase = { opened = $0 }
        for _ in 0 ..< 30 { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNil(opened)
        XCTAssertFalse(DatabaseKeys.hasDatabase(folder))
        let key = KeySeal.random()
        account.databaseKeys = [key]
        account.start()
        for _ in 0 ..< 500 where opened == nil { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(opened, key)
        await OfflineDatabase.close(account)
    }
}

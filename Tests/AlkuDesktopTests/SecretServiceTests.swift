import AlkuCore
@testable import AlkuDesktop
import Foundation
import XCTest

/// The keyring over a real session bus, against FakeSecretService (run under dbus-run-session; skipped without one).
@MainActor final class SecretServiceTests: XCTestCase {
    private func bus() throws -> DBusConnection {
        guard ProcessInfo.processInfo.environment["DBUS_SESSION_BUS_ADDRESS"] != nil, case let .success(bus) = DBusConnection.session() else { throw XCTSkip("no session bus") }
        return bus
    }
    /// Runs the GLib loop, which brings the replies, until the work is done.
    private func run<T>(_ body: @escaping @MainActor () async throws -> T) -> Result<T, Error>? {
        var result: Result<T, Error>?
        Task { @MainActor in do { result = .success(try await body()) } catch { result = .failure(error) } }
        runGLibLoop(for: 10) { result != nil }
        return result
    }
    private func error<T>(_ result: Result<T, Error>?) -> KeyringError? { if case let .failure(error)? = result { return error as? KeyringError }; return nil }

    func testValuesOfTheSecretServiceRoundTrip() {
        for value in [DBusValue.tuple([.objectPaths(["/a", "/b"]), .objectPaths([])]), .texts([("a", "1"), ("b", "2")]), .dict([("x", .texts([("a", "1")]))]),
                      .tuple([.tuple([.objectPath("/s"), .bytes([]), .bytes([1, 2]), .string("text/plain")])])] {
            XCTAssertEqual(value.roundTrip().description, value.description)
        }
        XCTAssertFalse("\(DBusValue.bytes([65, 66]))".contains("65"), "bytes are not printed")
    }

    func testKeysOverTheBus() throws {
        let server = FakeSecretService(bus: try bus()), key = Data((0 ..< 32).map { UInt8($0) }), other = Data(repeating: 7, count: 32)
        server.log = { _ in }
        guard server.start() else { throw XCTSkip("a keyring already runs") }
        let keyring = SecretService(bus: try bus())
        XCTAssertEqual(error(run { try await keyring.load(id: "a", prompt: false) }), .notFound)
        XCTAssertNil(error(run { try await keyring.save(other, id: "a", prompt: false) }))
        XCTAssertNil(error(run { try await keyring.save(key, id: "a", prompt: false) }))
        XCTAssertNil(error(run { try await keyring.save(other, id: "b", prompt: false) }))
        XCTAssertEqual(server.count, 2, "one item for each key")
        XCTAssertEqual(try run { try await keyring.load(id: "a", prompt: false) }?.get(), key)

        server.isLocked = true
        XCTAssertEqual(error(run { try await keyring.load(id: "a", prompt: false) }), .locked)
        XCTAssertFalse(server.calls.contains("Prompt"), "it does not ask on its own")
        XCTAssertEqual(error(run { try await keyring.remove(id: "a") }), .locked)
        server.unlocks = false
        XCTAssertEqual(error(run { try await keyring.load(id: "a", prompt: true) }), .locked)
        XCTAssertEqual(error(run { try await keyring.save(key, id: "a", prompt: true) }), .locked)
        server.unlocks = true
        XCTAssertEqual(try run { try await keyring.load(id: "a", prompt: true) }?.get(), key)
        XCTAssertNotNil(try run { try await keyring.remove(id: "a") }?.get())
        XCTAssertEqual(error(run { try await keyring.load(id: "a", prompt: true) }), .notFound)
        server.hasCollection = false
        XCTAssertEqual(error(run { try await keyring.save(key, id: "c", prompt: true) }), .absent)
        server.stop()
        XCTAssertEqual(error(run { try await keyring.load(id: "b", prompt: true) }), .absent)
    }

    /// Against the desktop's own keyring, only when asked: ALKUGRAM_REAL_KEYRING says what state it is in (absent: no
    /// default collection; open; locked, where somebody answers the desktop's prompt). The key is invented and removed.
    func testKeysInTheDesktopsKeyring() throws {
        guard let state = ProcessInfo.processInfo.environment["ALKUGRAM_REAL_KEYRING"] else { throw XCTSkip("ALKUGRAM_REAL_KEYRING is not set") }
        let keyring = SecretService(bus: try bus()), id = "test-of-the-keyring", key = Data((0 ..< 32).map { UInt8($0 * 3) })
        switch state {
        case "absent":
            XCTAssertEqual(error(run { try await keyring.save(key, id: id, prompt: false) }), .absent)
        case "open":
            XCTAssertNil(error(run { try await keyring.save(key, id: id, prompt: false) }))
            XCTAssertEqual(try run { try await keyring.load(id: id, prompt: false) }?.get(), key)
        case "locked":
            XCTAssertEqual(error(run { try await keyring.load(id: id, prompt: false) }), .locked)
            var result: Result<Data, Error>?
            Task { @MainActor in do { result = .success(try await keyring.load(id: id, prompt: true)) } catch { result = .failure(error) } }
            runGLibLoop(for: 40) { result != nil }
            XCTAssertEqual(try result?.get(), key)
            XCTAssertNotNil(try run { try await keyring.remove(id: id) }?.get())
            XCTAssertEqual(error(run { try await keyring.load(id: id, prompt: false) }), .notFound)
        default: XCTFail("absent, open or locked")
        }
    }
}

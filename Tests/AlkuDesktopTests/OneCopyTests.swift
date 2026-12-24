@testable import AlkuDesktop
import Foundation
import XCTest

final class OneCopyTests: XCTestCase {
    func testASecondStartHandsOverItsLinks() throws {
        guard ProcessInfo.processInfo.environment["DBUS_SESSION_BUS_ADDRESS"] != nil, case let .success(bus) = DBusConnection.session() else { throw XCTSkip("no session bus") }
        let name = "org.alkugram.Test\(ProcessInfo.processInfo.processIdentifier)"
        let first = OneCopy(bus: bus, name: name)
        XCTAssertTrue(first.claim())
        var starts: [(links: [String], token: String?)] = []
        func call(_ method: String, _ arguments: [DBusValue]) {
            var done = false
            bus.call(name, path: OneCopy.path, interface: "org.freedesktop.Application", method: method, arguments: .tuple(arguments)) { reply in
                if case let .failure(error) = reply { XCTFail("\(method): \(error)") }
                done = true
            }
            runGLibLoop(for: 3) { done }
        }
        // What comes while the window is still being made waits for it.
        call("Open", [.strings(["tg://resolve?domain=durov", "file:///etc/passwd", "--quit"]), .dict([("activation-token", .string("t1"))])])
        XCTAssertTrue(starts.isEmpty)
        first.onStart = { starts.append(($0, $1)) }
        XCTAssertEqual(starts.map(\.links), [["tg://resolve?domain=durov"]], "only Telegram's links")
        XCTAssertEqual(starts.first?.token, "t1")
        call("Activate", [.dict([("desktop-startup-id", .string("t2"))])])
        XCTAssertEqual(starts.count, 2)
        XCTAssertEqual(starts.last?.links, [])
        XCTAssertEqual(starts.last?.token, "t2")
        first.leave()
        XCTAssertTrue(OneCopy(bus: bus, name: name).claim(), "the name is free again")
    }

    func testLinks() {
        for link in ["tg://resolve?domain=a", "TG://settings", "tg:resolve?domain=a", "https://t.me/a", "http://telegram.me/a"] { XCTAssertTrue(OneCopy.isLink(link), link) }
        for other in ["--demo", "https://example.org/t.me/", "https://t.me.example.org/", "/tmp/a", "file:///a", ""] { XCTAssertFalse(OneCopy.isLink(other), other) }
    }
}

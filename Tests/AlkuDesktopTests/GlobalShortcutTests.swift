@testable import AlkuDesktop
import XCTest

final class GlobalShortcutTests: XCTestCase {
    private func bus() throws -> DBusConnection {
        guard ProcessInfo.processInfo.environment["DBUS_SESSION_BUS_ADDRESS"] != nil, let bus = DBusConnection.privateSession() else { throw XCTSkip("no session bus") }
        return bus
    }

    func testTheDesktopTellsWhenTheKeyIsHeld() throws {
        let own = try bus(), name = "org.alkugram.test.Portal", fake = FakeShortcutPortal(bus: own)
        var client: DBusConnection?
        XCTAssertTrue(fake.start(name: name) { client?.uniqueName ?? "" })
        let shortcut = GlobalShortcut(id: "talk", app: "org.alkugram.Test", service: name) { client = DBusConnection.privateSession(); return client }
        var states: [GlobalShortcut.State] = [], presses: [Bool] = []
        shortcut.onState = { states.append($0) }
        shortcut.onPress = { presses.append($0) }
        shortcut.start(description: "Push to Talk", trigger: "CTRL+m")
        runGLibLoop(for: 5) { states.last == .on("Press CTRL+m") }
        XCTAssertEqual(states, [.asking, .on("Press CTRL+m")])
        XCTAssertEqual(fake.asked, ["CreateSession", "BindShortcuts", "CTRL+m"])
        fake.press(true, id: "talk")
        fake.press(false, id: "talk")
        fake.press(true, id: "other")
        runGLibLoop(for: 1) { presses.count > 2 }
        XCTAssertEqual(presses, [true, false])
        shortcut.stop()
        fake.press(true, id: "talk")
        runGLibLoop(for: 0.3)
        XCTAssertEqual(presses.count, 2)
        // The user closes the desktop's dialog.
        fake.refuses = true
        shortcut.start(description: "Push to Talk", trigger: "")
        runGLibLoop(for: 5) { shortcut.state == .refused }
        XCTAssertEqual(shortcut.state, .refused)
    }

    func testADesktopWithoutThePortal() throws {
        _ = try bus()
        let shortcut = GlobalShortcut(id: "talk", app: "org.alkugram.Test", service: "org.alkugram.test.Nobody")
        shortcut.start(description: "x", trigger: "")
        runGLibLoop(for: 5) { shortcut.state == .missing }
        XCTAssertEqual(shortcut.state, .missing)
    }
}

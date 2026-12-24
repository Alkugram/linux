@testable import AlkuDesktop
import XCTest

final class TrayIconTests: XCTestCase {
    private func bus() throws -> DBusConnection {
        guard ProcessInfo.processInfo.environment["DBUS_SESSION_BUS_ADDRESS"] != nil, case let .success(bus) = DBusConnection.session() else { throw XCTSkip("no session bus") }
        return bus
    }

    func testArraysOfStructsGoBothWays() {
        let value = DBusValue.tuple([.array("(iiay)", [.tuple([.int32(1), .int32(1), .bytes([255, 1, 2, 3])])]), .array("(iiay)", []), .array("i", [.int32(4)])])
        XCTAssertEqual(value.signature, "(a(iiay)a(iiay)ai)")
        XCTAssertEqual(value.roundTrip(), value)
        XCTAssertEqual(DBusValue.array("v", [.variant(.int32(1))]).roundTrip().description, "[<int32 1>]")
    }

    func testTheTrayShowsTheIconAndItsMenu() throws {
        let bus = try bus(), fake = FakeTray(bus: bus), icon = TrayIcon(bus: bus)
        var hosts: [Bool] = [], clicks: [String?] = [], picked: [String] = []
        icon.onHost = { hosts.append($0) }
        icon.onActivate = { clicks.append($0) }
        icon.menu.onPick = { picked.append($0) }
        icon.show(true)
        icon.start()
        runGLibLoop(for: 3) { !hosts.isEmpty }
        XCTAssertEqual(hosts, [false], "a desktop without a tray")

        // A tray that comes later finds the icon.
        XCTAssertTrue(fake.start())
        runGLibLoop(for: 3) { !fake.items.isEmpty }
        XCTAssertEqual(hosts, [false, true])
        let item = try XCTUnwrap(fake.items.first)
        XCTAssertTrue(item.hasPrefix("org.kde.StatusNotifierItem-"))

        icon.set([.init(width: 1, height: 1, argb: [255, 9, 8, 7])], tooltip: "Unread: 3")
        icon.menu.set([.init(id: "open", title: "Open_it"), .init(id: "mute", title: "Mute", isOn: true), .separator, .init(id: "quit", title: "Quit")])
        func read(_ name: String) -> String? {
            var value: DBusValue??
            fake.get(item, name) { value = .some($0) }
            runGLibLoop(for: 3) { value != nil }
            return (value ?? nil)?.description
        }
        XCTAssertEqual(read("IconPixmap"), "<[(int32 1, int32 1, <4 bytes>)]>")
        XCTAssertEqual(read("ToolTip"), "<(\"\", [], \"AlkuGram\", \"Unread: 3\")>")
        XCTAssertEqual(read("Menu"), "<objectpath \"/StatusNotifierItem/Menu\">")
        var rows: [(id: Int32, title: String)] = []
        fake.menu(item) { rows = $0 }
        runGLibLoop(for: 3) { !rows.isEmpty }
        XCTAssertEqual(rows.map(\.title), ["Open__it", "✓Mute", "-", "Quit"])
        fake.pick(item, rows[3].id)
        fake.pick(item, rows[2].id)
        fake.click(item, token: "token-1")
        fake.click(item)
        runGLibLoop(for: 3) { clicks.count == 2 && !picked.isEmpty }
        XCTAssertEqual(picked, ["quit"])
        XCTAssertEqual(clicks, ["token-1", nil], "a token is good for one click")

        // Switched off, the icon goes; the panel may go too.
        icon.show(false)
        runGLibLoop(for: 3) { fake.items.isEmpty }
        XCTAssertEqual(fake.items, [])
        fake.hasHost = false
        runGLibLoop(for: 3) { hosts.count == 3 }
        fake.hasHost = true
        runGLibLoop(for: 3) { hosts.count == 4 }
        fake.stop()
        runGLibLoop(for: 3) { hosts.count == 5 }
        XCTAssertEqual(hosts, [false, true, false, true, false])
    }
}

@testable import AlkuDesktop
import XCTest

final class NotificationPermissionTests: XCTestCase {
    func testPlasmaSwitch() {
        let entry = DesktopNotifier.desktopEntry
        XCTAssertTrue(NotificationPermission.kdeDenies("[Applications][\(entry)]\nSeen=true\nShowPopups=false\n"))
        XCTAssertFalse(NotificationPermission.kdeDenies("[Applications][\(entry)]\nShowPopups=true\n"))
        // Another program's switch.
        XCTAssertFalse(NotificationPermission.kdeDenies("[Applications][\(entry)]\nSeen=true\n\n[Applications][org.kde.other]\nShowPopups=false\n"))
        XCTAssertFalse(NotificationPermission.kdeDenies(""))
    }

    func testStatus() {
        XCTAssertEqual(NotificationPermission.status(["ALKUGRAM_NOTIFICATIONS": "denied"]), .denied)
        XCTAssertEqual(NotificationPermission.status(["XDG_CURRENT_DESKTOP": "sway"]), .authorized)
        XCTAssertEqual(NotificationPermission.desktops(["XDG_CURRENT_DESKTOP": "ubuntu:GNOME"]), ["ubuntu", "gnome"])
    }

    func testGnomePathIsLowerCaseWithDashes() {
        let name = NotificationPermission.gnomePath.split(separator: "/").last ?? ""
        XCTAssertFalse(name.isEmpty)
        XCTAssertTrue(name.allSatisfy { $0 == "-" || $0.isNumber || $0.isLowercase })
    }
}

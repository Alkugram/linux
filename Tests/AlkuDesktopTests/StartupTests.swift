@testable import AlkuDesktop
import Foundation
import XCTest

final class StartupTests: XCTestCase {
    private var folder: URL!
    override func setUp() { folder = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-startup-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testTheStartupEntryIsTheSetting() throws {
        var entry = Autostart(directory: folder.appendingPathComponent("autostart"), command: ["/opt/Alku Gram/alkugram", "--hidden"])
        XCTAssertFalse(entry.isOn)
        try entry.refresh()
        XCTAssertFalse(FileManager.default.fileExists(atPath: entry.file.path), "nothing is written unasked")
        try entry.set(true)
        XCTAssertTrue(entry.isOn)
        XCTAssertEqual(entry.file.lastPathComponent, "org.alkugram.AlkuGram.desktop")
        XCTAssertTrue(try String(contentsOf: entry.file, encoding: .utf8).contains("\nExec=\"/opt/Alku Gram/alkugram\" --hidden\n"))
        // The app moved.
        entry.command = ["/usr/bin/alkugram"]
        try entry.refresh()
        XCTAssertTrue(try String(contentsOf: entry.file, encoding: .utf8).contains("\nExec=/usr/bin/alkugram\n"))
        // Switched off in the desktop's own list: it stays off, whatever moves.
        for off in ["X-GNOME-Autostart-enabled=false", "Hidden=true"] {
            let text = "[Desktop Entry]\nExec=/old\n\(off)\n"
            try text.write(to: entry.file, atomically: true, encoding: .utf8)
            XCTAssertFalse(entry.isOn, off)
            try entry.refresh()
            XCTAssertEqual(try String(contentsOf: entry.file, encoding: .utf8), text)
        }
        try entry.set(true)
        XCTAssertTrue(entry.isOn)
        try entry.set(false)
        try entry.set(false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: entry.file.path))
    }

    func testPlacesAndQuoting() throws {
        XCTAssertEqual(Autostart.defaultDirectory(["XDG_CONFIG_HOME": "/c"]).path, "/c/autostart")
        XCTAssertEqual(Autostart.quoted("/usr/bin/alkugram"), "/usr/bin/alkugram")
        XCTAssertEqual(Autostart.quoted("100% a"), "\"100%% a\"")
        XCTAssertEqual(Autostart.quoted("a$b"), "\"a\\\\$b\"")
        XCTAssertEqual(Autostart.program(["APPIMAGE": "/home/me/AlkuGram.AppImage"]), "/home/me/AlkuGram.AppImage")
        let apps = folder.appendingPathComponent("applications")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        let file = apps.appendingPathComponent("org.alkugram.AlkuGram.desktop")
        try "[Desktop Entry]\nExec=/bin/sh %u\nTryExec=/bin/sh\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(Autostart.program(["XDG_DATA_HOME": folder.path]), "/bin/sh")
        // What it names is gone: this program itself.
        try "[Desktop Entry]\nTryExec=/nowhere/alkugram\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertNotEqual(Autostart.program(["XDG_DATA_HOME": folder.path, "XDG_DATA_DIRS": folder.path]), "/nowhere/alkugram")
    }
}

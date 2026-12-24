@testable import AlkuLoom
import Foundation
import LoomCore
import XCTest

final class CrashRecoveryTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("recovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() { CrashRecovery.disarm(); try? FileManager.default.removeItem(at: folder) }

    func testTheMarkIsReadOnce() throws {
        XCTAssertNil(CrashRecovery.take(folder))
        try "11 14999\n".write(to: CrashRecovery.file(folder), atomically: true, encoding: .utf8)
        let marker = try XCTUnwrap(CrashRecovery.take(folder))
        XCTAssertEqual(marker.signal, 11)
        XCTAssertTrue(marker.isInstant)
        XCTAssertNil(CrashRecovery.take(folder))
        XCTAssertEqual(CrashRecovery.Marker("6 15000")?.isInstant, false)
        for text in ["", "11", "x 5", "11 -5", "0 5", "11 5 6"] { XCTAssertNil(CrashRecovery.Marker(text), text) }
    }

    /// A program that crashes (this test, in a process of its own) leaves the mark.
    func testACrashLeavesTheMark() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath()
        child.arguments = ["AlkuLoomTests.CrashRecoveryTests/testCrashesWhenAsked"]
        child.environment = ProcessInfo.processInfo.environment.merging(["ALKUGRAM_MARK_TEST": folder.path, "SWIFT_BACKTRACE": "enable=no"]) { $1 }
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        child.waitUntilExit()
        XCTAssertEqual(child.terminationReason, .uncaughtSignal)
        XCTAssertEqual(CrashRecovery.take(folder)?.signal, Int(SIGSEGV))
    }
    func testCrashesWhenAsked() {
        guard let path = ProcessInfo.processInfo.environment["ALKUGRAM_MARK_TEST"] else { return }
        CrashRecovery.arm(URL(fileURLWithPath: path))
        raise(SIGSEGV)
    }

    /// Nothing is deleted without the question, and Return answers it with no.
    func testResetNeedsAConfirmation() {
        var model = CrashRecovery.Model()
        XCTAssertEqual(model.press("confirmReset"), .none)
        XCTAssertEqual(model.press("reset"), .none)
        XCTAssertTrue(model.isConfirming)
        XCTAssertEqual(model.pressReturn(), .none)
        XCTAssertFalse(model.isConfirming)
        _ = model.press("reset")
        XCTAssertEqual(model.pressEscape(), .none)
        XCTAssertFalse(model.isConfirming)
        _ = model.press("reset")
        XCTAssertEqual(model.press("confirmReset"), .reset)
        XCTAssertEqual(CrashRecovery.Model().update, .idle)
    }

    func testButtons() {
        var model = CrashRecovery.Model()
        XCTAssertEqual(model.pressEscape(), .goOn)
        XCTAssertEqual(model.pressReturn(), .check)
        XCTAssertEqual(model.press("primary"), .none, "one question at a time")
        model.update = .available(version: "9", page: "https://example.org/a", opened: false)
        XCTAssertEqual(model.press("primary"), .open("https://example.org/a"))
        XCTAssertEqual(model.pressReturn(), .none, "Return never quits")
        XCTAssertEqual(model.press("primary"), .quit)
    }

    func testWhatAResetDeletes() throws {
        let data = folder.appendingPathComponent("AlkuGram"), accounts = data.appendingPathComponent("accounts"), config = folder.appendingPathComponent("config")
        for path in ["accounts/main", "accounts/2", "other"] { try FileManager.default.createDirectory(at: data.appendingPathComponent(path), withIntermediateDirectories: true) }
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        for name in ["settings.json", "api.json", "client-key"] { try Data("{}".utf8).write(to: config.appendingPathComponent(name)) }
        let settings = config.appendingPathComponent("settings.json")
        XCTAssertEqual(CrashRecovery.local(accounts: folder.appendingPathComponent("accounts"), settings: settings), [], "not AlkuGram's folder")
        let files = CrashRecovery.local(accounts: accounts, settings: settings)
        XCTAssertEqual(files.map(\.lastPathComponent), ["accounts", "settings.json"])
        XCTAssertEqual(CrashRecovery.reset(files), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: data.path), ["other"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: config.path).sorted(), ["api.json", "client-key"])
    }

    func testTextsAndDocument() throws {
        XCTAssertNoThrow(try Screens.compile("recovery.window", libraries: Screens.declarations([])))
        for language in ["ru", "en"] {
            let strings = Strings(language: language)
            for key in Strings.recoveryTexts.keys {
                XCTAssertNotEqual(strings(key), key)
                for word in ["Telegram ", "macos.telegram.org", "Mac"] { XCTAssertFalse(strings(key).contains(word), "\(language) \(key): \(strings(key))") }
            }
            for update in [CrashRecovery.Update.idle, .checking, .upToDate, .failed("x"), .available(version: "9", page: "https://example.org", opened: false)] {
                var model = CrashRecovery.Model()
                model.update = update
                XCTAssertFalse("\(model.state(strings))".contains("CrashRecovery."), "\(update)")
            }
        }
    }
}

import AlkuGramBase
import AlkuGramServices
import FeatureScreensUI
import Foundation
import LoomSignalBridge
import SwiftSignalKit
import TelegramContext
import XCTest
@testable import TelegramStart

final class StartAlkuGramServicesTests: XCTestCase {
    func testASampleRunNeverStartsTheServices() throws {
        TelegramStart.decideReports(isSample: true, isShot: false, usesTestServers: false, environment: [:])
        XCTAssertFalse(AlkuGramGate.isOpen)
        XCTAssertTrue(CrashReportMark.fields.isEmpty)
        TelegramStart.decideReports(isSample: false, isShot: false, usesTestServers: false, environment: [:])
        XCTAssertFalse(AlkuGramGate.isOpen)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), suite = "StartAlkuGramServicesTests", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let services = StartAlkuGramServices(.never(), window: PortableWindow(size: CGSize(width: 100, height: 100)), folder: folder, isLocked: { false }, defaults: defaults, store: AlkuGramSettingsStore(defaults: defaults))
        XCTAssertNil(services)
        XCTAssertNil(defaults.persistentDomain(forName: suite)?.keys.first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertFalse(AlkuGramProfile.usesAlkuGram(100_001))
    }
}

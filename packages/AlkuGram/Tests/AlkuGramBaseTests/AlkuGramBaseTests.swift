@testable import AlkuGramBase
import XCTest

final class AlkuGramBaseTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "alkugram.tests.\(UUID().uuidString)"

    override func setUp() { defaults = UserDefaults(suiteName: suite) }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testSettingsKeepTheMacsKeysAndDefaults() {
        let store = AlkuGramSettingsStore(defaults: defaults)
        XCTAssertFalse(store.current.ghostMode)
        XCTAssertTrue(store.current.hideAds)
        XCTAssertEqual(store.current.tripleTapReactions, ["b:👍", "b:❤", "b:🔥"])
        store.update { $0.ghostMode = true; $0.hideAds = false; $0.larpBotBadgeFileId = 5_368_324_170_671_202_286; $0.larpPhone = "+888" }
        XCTAssertEqual(defaults.object(forKey: "alkugram.ghostMode") as? Bool, true)
        XCTAssertEqual(AlkuGramSettingsStore(defaults: defaults).current, store.current)
        XCTAssertEqual(AlkuGramSettingsStore(defaults: defaults).current.larpBotBadgeFileId, 5_368_324_170_671_202_286)
    }

    func testObserversHearChangesOnly() {
        let store = AlkuGramSettingsStore(defaults: defaults)
        var heard: [Bool] = []
        let stop = store.observe { heard.append($0.spyMode) }
        store.update { $0.spyMode = true }
        store.update { $0.spyMode = true }
        stop()
        store.update { $0.spyMode = false }
        XCTAssertEqual(heard, [false, true])
    }

    func testExplorerLinks() {
        XCTAssertEqual(alkuGramTonviewerUrl("https://gram.org/address/EQabc", explorer: 0), "https://tonviewer.com/EQabc")
        XCTAssertEqual(alkuGramTonviewerUrl("https://gram.org/tx/1f", explorer: 1), "https://tonscan.org/tx/1f")
        XCTAssertNil(alkuGramTonviewerUrl("https://gram.org/address/EQabc", explorer: 2))
        XCTAssertNil(alkuGramTonviewerUrl("https://example.org/address/EQabc", explorer: 0))
    }

    func testWordDiff() throws {
        let diff = try XCTUnwrap(alkuGramWordDiff(old: "see you at five", new: "see you at seven today"))
        XCTAssertFalse(diff.inserted.isEmpty)
        XCTAssertEqual(diff.removed.map(\.text).joined().trimmingCharacters(in: .whitespaces), "five")
    }

    func testRegistrationMonth() {
        XCTAssertNotNil(AlkuGramRegistrationEstimate.monthString(userId: 100_000_000))
        XCTAssertNil(AlkuGramRegistrationEstimate.monthString(userId: 0))
        XCTAssertNil(AlkuGramRegistrationEstimate.exactMonthString("13.2021"))
    }

    func testPythonRuns() {
        let python = AlkuGramPythonRuntime.shared
        python.queue.sync {
            var printed: [String] = []
            python.logHandler = { printed.append($0) }
            python.ensureInitialized()
            XCTAssertNil(python.initializationError)
            XCTAssertNil(python.exec(module: "check", source: "import re\nprint(re.sub(r'(\\w+) (\\w+)', r'\\2 \\1', 'hello мир'))\nprint(sum(range(5)))", timeoutMs: 5000))
            XCTAssertEqual(printed.map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }, ["мир hello", "10"])
            XCTAssertNotNil(python.exec(module: "loop", source: "while True:\n    pass", timeoutMs: 200), "the watchdog ends it")
        }
    }
}

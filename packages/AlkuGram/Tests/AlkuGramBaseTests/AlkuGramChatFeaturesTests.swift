@testable import AlkuGramBase
import XCTest

final class AlkuGramChatFeaturesTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "alkugram.chats.\(UUID().uuidString)"

    override func setUp() { defaults = UserDefaults(suiteName: suite) }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testChatRulesAreKeptPerChat() {
        let rules = AlkuGramChatRules(defaults: defaults, interval: { -1 })
        rules.set(.noRead, true, peerId: 7)
        rules.set(.noTyping, true, peerId: 7)
        rules.set(.noTyping, true, peerId: -1_001_234_567_890)
        rules.set(.noRead, false, peerId: 7)
        let read = AlkuGramChatRules(defaults: defaults, interval: { -1 })
        XCTAssertFalse(read.has(.noRead, 7))
        XCTAssertTrue(read.has(.noTyping, 7))
        XCTAssertTrue(read.has(.noTyping, -1_001_234_567_890))
        XCTAssertFalse(read.has(.noTyping, 8))
        rules.set(.noTyping, false, peerId: 7)
        XCTAssertEqual(defaults.dictionary(forKey: "alkugram.chatRules")?.count, 1)
        XCTAssertEqual(rules.lockedChats, [])
        rules.set(.locked, true, peerId: 8)
        XCTAssertEqual([rules.lockedChats, rules.isOpen(8) ? [8] : []], [[8], [8]], "an open chat stays closed to programs")
        rules.set(.locked, false, peerId: 8)

        var seen: [Bool] = []
        let stop = rules.observe { seen.append(rules.has(.noRead, 9)) }
        rules.set(.noRead, true, peerId: 9)
        stop()
        rules.set(.noRead, false, peerId: 9)
        XCTAssertEqual(seen, [false, true])
    }

    func testAnUnlockLastsAsLongAsChosen() {
        var interval = -1, now = 1000.0
        let rules = AlkuGramChatRules(defaults: defaults, interval: { interval }, now: { now })
        XCTAssertTrue(rules.isOpen(5), "no lock")
        rules.set(.locked, true, peerId: 5)
        XCTAssertTrue(rules.isOpen(5), "the chat that was just locked stays open")
        now += 100_000
        XCTAssertTrue(rules.isOpen(5))
        rules.lockAll()
        XCTAssertFalse(rules.isOpen(5))

        interval = 0
        rules.markUnlocked(5)
        XCTAssertTrue(rules.isOpen(5))
        now += 3
        XCTAssertFalse(rules.isOpen(5))

        interval = 60
        rules.markUnlocked(5)
        rules.lockAll()
        now += 59
        XCTAssertTrue(rules.isOpen(5), "a time limit outlives the background")
        now += 1
        XCTAssertFalse(rules.isOpen(5))
        XCTAssertFalse(AlkuGramChatRules(defaults: defaults, interval: { -1 }).isOpen(5), "a restart locks")
    }

    func testFolderLocks() {
        let rules = AlkuGramChatRules(defaults: defaults, interval: { -1 })
        rules.setFolderLocked(3, true)
        rules.setFolderLocked(2, true)
        XCTAssertFalse(rules.isFolderOpen(3))
        rules.markFolderUnlocked(3)
        XCTAssertTrue(rules.isFolderOpen(3))
        XCTAssertFalse(rules.isFolderOpen(2))
        rules.lockAll()
        XCTAssertFalse(rules.isFolderOpen(3))
        rules.setFolderLocked(3, false)
        XCTAssertTrue(rules.isFolderOpen(3))
        XCTAssertTrue(AlkuGramChatRules(defaults: defaults).isFolderLocked(2))
        XCTAssertFalse(AlkuGramChatRules(defaults: defaults).isFolderLocked(3))
    }

    func testUnreadQueueWaitsForItsAccount() {
        let queue = AlkuGramUnreadQueue(defaults: defaults)
        let mine = AlkuGramUnreadQueue.Entry(accountPeerId: 1, peerId: 10, id: 100, deadline: 50)
        let later = AlkuGramUnreadQueue.Entry(accountPeerId: 1, peerId: 10, id: 101, deadline: 90)
        let other = AlkuGramUnreadQueue.Entry(accountPeerId: 2, peerId: 11, id: 102, deadline: 40)
        [mine, later, other].forEach(queue.add)
        XCTAssertEqual(queue.nearestDeadline(of: [1, 2]), 40)
        XCTAssertEqual(queue.takeDue(at: 49, accounts: [1]), [])
        XCTAssertEqual(queue.takeDue(at: 50, accounts: [1]), [mine])
        let restarted = AlkuGramUnreadQueue(defaults: defaults)
        XCTAssertEqual(restarted.entries, [later, other])
        XCTAssertEqual(restarted.takeDue(at: 100, accounts: [1, 2]), [later, other])
        XCTAssertNil(restarted.nearestDeadline(of: [1, 2]))
    }

    func testUnreadQueueHoldsFiveHundred() {
        let queue = AlkuGramUnreadQueue(defaults: defaults)
        for id in 0..<503 { queue.add(.init(accountPeerId: 1, peerId: 2, id: Int32(id), deadline: 9)) }
        XCTAssertEqual(queue.entries.count, 500)
        XCTAssertEqual(queue.entries.first?.id, 3)
    }

    func testMassBlockLeavesOutTheExceptions() {
        typealias Member = AlkuGramMassBlockTargets.Member
        let members = [Member(id: 1, isAdmin: true, isBot: false), Member(id: 2, isAdmin: true, isBot: false), Member(id: 3, isAdmin: false, isBot: true),
                       Member(id: 4, isAdmin: false, isBot: false), Member(id: 5, isAdmin: false, isBot: false), Member(id: 5, isAdmin: false, isBot: false), Member(id: 6, isAdmin: false, isBot: false)]
        var settings = AlkuGramSettings()
        let careful = AlkuGramMassBlockTargets(members, own: 1, settings: settings)
        XCTAssertEqual(careful.ids, [4, 5, 6])
        XCTAssertEqual(careful.targets(block: true, contacts: [4], blocked: [6]), [5])
        XCTAssertEqual(careful.targets(block: false, contacts: [4], blocked: [4, 6]), [6])
        (settings.massBlockSkipAdmins, settings.massBlockSkipBots, settings.massBlockSkipContacts) = (false, false, false)
        XCTAssertEqual(AlkuGramMassBlockTargets(members, own: 1, settings: settings).targets(block: true, contacts: [4], blocked: []), [2, 3, 4, 5, 6])
    }

    func testViewsGainedToday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let midnight: Int32 = 1_800_057_600
        XCTAssertEqual(midnight % 86400, 0)
        func at(_ offset: Int32) -> Date { Date(timeIntervalSince1970: Double(midnight + offset)) }
        let tracker = AlkuGramViewsTracker(calendar: calendar)
        XCTAssertEqual(tracker.gain(peerId: 1, messageId: 1, messageTimestamp: midnight + 5, views: 12, at: at(60)), 12, "posted today")
        XCTAssertNil(tracker.gain(peerId: 1, messageId: 2, messageTimestamp: midnight - 90_000, views: 100, at: at(60)), "seen for the first time")
        XCTAssertEqual(tracker.gain(peerId: 1, messageId: 2, messageTimestamp: midnight - 90_000, views: 130, at: at(1200)), 30)

        XCTAssertNil(tracker.gain(peerId: 1, messageId: 3, messageTimestamp: midnight - 90_000, views: 100, at: at(-3600)))
        XCTAssertEqual(tracker.gain(peerId: 1, messageId: 3, messageTimestamp: midnight - 90_000, views: 200, at: at(3600)), 50, "half of the time was yesterday")
    }

    func testViewsAreKeptInAFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = AlkuGramViewsTracker(), noon = Calendar.current.startOfDay(for: Date()).addingTimeInterval(43_200)
        first.open(folder)
        XCTAssertNil(first.gain(peerId: 1, messageId: 2, messageTimestamp: 1, views: 10, at: noon))
        first.save()
        let second = AlkuGramViewsTracker()
        second.open(folder)
        XCTAssertEqual(second.gain(peerId: 1, messageId: 2, messageTimestamp: 1, views: 17, at: noon.addingTimeInterval(900)), 7)
    }

    func testLongTextAndRepeats() {
        XCTAssertEqual(AlkuGramLongText.parts(length: 4097, limit: 4096), 2)
        XCTAssertEqual(AlkuGramLongText.parts(length: 8192, limit: 4096), 2)
        XCTAssertEqual(AlkuGramRepeatSend.delay(3, intervalMs: 500), 1.5)
    }

    func testTripleTapReactions() {
        XCTAssertEqual(AlkuGramTripleTap.reactions(["b:👍", "s", "c:123", "b:❤", "b:🔥"]), [.builtin("👍"), .custom(123), .builtin("❤")])
        var settings = AlkuGramSettings()
        XCTAssertEqual(settings.tripleTapPreset, 0)
        settings.tripleTapPreset = 4
        XCTAssertEqual(settings.tripleTapReactions, ["b:😁"])
        settings.tripleTapReactions = ["c:1"]
        XCTAssertEqual(settings.tripleTapPreset, 0)
    }

    func testUnreadButtonModes() {
        var settings = AlkuGramSettings()
        let shown = (0...3).map { mode -> [Bool] in
            settings.unreadButtonMode = mode
            return [settings.showsUnreadButton(isPrivate: true), settings.showsUnreadButton(isPrivate: false)]
        }
        XCTAssertEqual(shown, [[true, true], [true, false], [false, true], [false, false]])
    }

    func testASearchForANumericID() {
        XCTAssertEqual(["12345", " 777000 ", "1234", "12a45", "+12345", "１２３４５", "99999999999999999999"].map(AlkuGramUserId.typed), [12345, 777000, nil, nil, nil, nil, nil])
    }
}

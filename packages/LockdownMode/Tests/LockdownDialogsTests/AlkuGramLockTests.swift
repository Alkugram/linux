import AlkuGramBase
import Foundation
import LoomCore
import TelegramCore
import UITestSupport
import XCTest
@testable import LockdownDialogs

final class AlkuGramLockTests: XCTestCase {
    private let suite = "AlkuGramLockTests-\(UUID().uuidString)", peerId = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(7))
    private let present = AlkuGramLock.present, hasPasscode = AlkuGramLock.hasPasscode
    private var asked = 0, answers: [Value?] = []
    private lazy var rules = AlkuGramChatRules(defaults: UserDefaults(suiteName: suite)!, interval: { -1 })

    override func setUp() {
        AlkuGramLock.hasPasscode = { _ in true }
        AlkuGramLock.present = { [unowned self] _, _, result, close in
            asked += 1
            if let answer = answers.removeFirst() { result(answer) }
            close()
            return true
        }
    }

    override func tearDown() {
        (AlkuGramLock.present, AlkuGramLock.hasPasscode) = (present, hasPasscode)
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    func testALockedChatOpensAfterARightAnswerOnly() {
        let context = TestAccountContext()
        var opened = 0, cancelled = 0
        func open() { AlkuGramLock.openChat(peerId, in: context, rules: rules, cancelled: { cancelled += 1 }) { opened += 1 } }
        open()
        XCTAssertEqual([asked, opened, cancelled], [0, 1, 0], "no lock")
        rules.set(.locked, true, peerId: peerId.toInt64())
        rules.lockAll()
        answers = [.bool(false), nil, .bool(true)]
        open()
        open()
        XCTAssertEqual([asked, opened, cancelled], [2, 1, 2])
        open()
        XCTAssertEqual([asked, opened, cancelled], [3, 2, 2])
    }

    func testRemovingALockAsksAndSettingOneNeedsAPasscode() {
        let context = TestAccountContext(), id = peerId.toInt64()
        AlkuGramLock.setChatLocked(true, peerId, in: context, rules: rules)
        XCTAssertTrue(rules.has(.locked, id) && asked == 0)
        answers = [nil, .bool(true)]
        AlkuGramLock.setChatLocked(false, peerId, in: context, rules: rules)
        XCTAssertTrue(rules.has(.locked, id))
        AlkuGramLock.setChatLocked(false, peerId, in: context, rules: rules)
        XCTAssertFalse(rules.has(.locked, id))
        AlkuGramLock.setFolderLocked(true, 3, in: context, rules: rules)
        answers = [.bool(false), .bool(true)]
        AlkuGramLock.setFolderLocked(false, 3, in: context, rules: rules)
        XCTAssertTrue(rules.isFolderLocked(3))
        AlkuGramLock.setFolderLocked(false, 3, in: context, rules: rules)
        XCTAssertFalse(rules.isFolderLocked(3))
    }
}

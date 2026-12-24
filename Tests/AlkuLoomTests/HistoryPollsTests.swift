@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// Voting, retracting and quiz answers on a fake TDLib.
@MainActor
final class HistoryPollsTests: XCTestCase {
    var demo: DemoServer!
    var account: Account!
    var history: ChatHistoryLibrary!
    var polls: HistoryPolls!
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("polls-\(UUID().uuidString)")

    override func setUp() async throws {
        demo = DemoServer()
        demo.log = { _ in }
        demo.installPolls()
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let avatars = Avatars(account: account, palette: palette, scale: 1)
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: .shared)
        history.loadsFromServer = false
        account.history.insert(Demo.contentMessages(now: 1_700_000_000))
        history.show(3002)
        let modals = ModalHost(strings: .shared) { _, _ in throw CocoaError(.featureUnsupported) }
        polls = HistoryPolls(account: account, history: history, avatars: avatars, strings: .shared, modals: modals)
    }

    func poll(_ id: Int64) throws -> Poll { try XCTUnwrap(account.history.messages(3002).first { $0.id == id }?.poll) }
    func settle(_ done: () throws -> Bool) async throws {
        for _ in 0..<200 where try !done() { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(try done())
    }
    var votes: [TDObject] { demo.server.requests("setPollAnswer") }

    func testMultipleChoiceIsSentByTheButtonAndRetracted() async throws {
        polls.tap("poll:3002:50016:action") // nothing picked
        polls.tap("poll:3002:50016:o0"); polls.tap("poll:3002:50016:o1"); polls.tap("poll:3002:50016:o2"); polls.tap("poll:3002:50016:o1")
        XCTAssertEqual(votes.count, 0)
        XCTAssertEqual(history.pollAnswers["3002:50016"], [0, 2])
        polls.tap("poll:3002:50016:action")
        try await settle { try poll(50016).hasVoted && history.pollSending.isEmpty }
        XCTAssertEqual(votes.last?.ints("option_ids"), [0, 2])
        XCTAssertEqual(TDSchema.shared?.problems(try XCTUnwrap(votes.last)) ?? [], [])
        XCTAssertNil(history.pollAnswers["3002:50016"])
        let message = try XCTUnwrap(account.history.messages(3002).first { $0.id == 50016 })
        XCTAssertTrue(MessageMenu.items(for: message, permissions: MessagePermissions()).contains { $0.id == "poll.retract" })
        polls.retract(message)
        try await settle { try !poll(50016).hasVoted }
        XCTAssertEqual(votes.last?.ints("option_ids"), [])
    }

    func testAWrongQuizAnswerOpensTheExplanationAndCannotBeRetracted() async throws {
        polls.tap("poll:3002:50017:o0")
        try await settle { history.pollSolutions.contains("3002:50017") }
        XCTAssertEqual(votes.last?.ints("option_ids"), [0])
        XCTAssertEqual(try poll(50017).correct, [1])
        XCTAssertFalse(try poll(50017).canRetract)
        polls.tap("poll:3002:50017:o1") // answered already
        XCTAssertEqual(votes.count, 1)
        polls.tap("poll:3002:50017:solution")
        XCTAssertFalse(history.pollSolutions.contains("3002:50017"))
    }

    func testOrderClosedAndRestrictedPolls() throws {
        XCTAssertEqual(try poll(50018).options.map(\.index), [2, 0, 1])
        polls.tap("poll:3002:50019:o0") // closed
        polls.tap("poll:3002:50020:o0") // members only
        XCTAssertEqual(votes.count, 0)
        XCTAssertNotNil(polls.restriction(try poll(50020)))
        for id in Int64(50016)...50020 {
            let targets = history.rows(forMessage: id).flatMap { history.hits(row: $0) }.map(\.target)
            XCTAssertTrue(targets.contains("poll:3002:\(id):o0"), "\(id)")
        }
    }

    func testRemainingTime() {
        XCTAssertEqual(ChatHistoryLibrary.remaining(100, .shared, now: 95), "00:05")
        XCTAssertEqual(ChatHistoryLibrary.remaining(11_000, .shared, now: 0), "3:03:20")
    }
}

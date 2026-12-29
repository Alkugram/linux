@testable import AlkuGramMCP
import Foundation
import LoomCore
import LoomTelegramAPI
import XCTest

final class McpServiceTests: XCTestCase {
    private final class Reads: TelegramReadBackend {
        var asked: [(source: TelegramReadSource, values: [Value])] = [], answers: [TelegramReadSource: Value] = [:]
        func start(_ source: TelegramReadSource, arguments: TelegramReadArguments, emit: @escaping (Value) -> Void, complete: @escaping () -> Void) -> () -> Void {
            asked.append((source, arguments.rawValues))
            if let answer = answers[source] { emit(answer) }
            complete()
            return {}
        }
    }

    private final class Writes: TelegramWriteBackend {
        var done: [(operation: TelegramWriteOperation, values: [Value])] = []
        func resolvePeerTitle(_ peerId: TelegramReadPeerID) -> String? { "Friend" }
        func canPinMessages(in peerId: TelegramReadPeerID) -> Bool { true }
        func forwardPreview(_ ids: [TelegramReadMessageID]) -> [String]? { ids.map { _ in "forwarded" } }
        func ownMessageTexts(_ ids: [TelegramReadMessageID]) -> [String]? { ids.map { _ in "mine" } }
        func executeWrite(_ operation: TelegramWriteOperation, arguments: TelegramReadArguments, completion: @escaping (Result<TelegramWriteExecutionResult, TelegramAPIError>) -> Void) {
            done.append((operation, arguments.rawValues))
            completion(.success(TelegramWriteExecutionResult(result: "sent")))
        }
        func executeUndo(originalOperation: TelegramWriteOperation, undoPayload: Value, completion: @escaping (Result<Value, TelegramAPIError>) -> Void) {}
    }

    private let reads = Reads(), writes = Writes()
    private var isOn = true, isLocked = false, clock = 0.0, hidden: Set<String> = [], isPrivate = false, closedMessages: Set<String> = []
    private var asked: [McpQuestion] = [], answers: [Bool] = [], open: [(Bool) -> Void] = [], closed = 0
    private var defaults = UserDefaults.standard, suite = ""
    private var service: McpService!

    override func setUp() {
        suite = "alkugram.mcp.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        let host = McpHost(isLocked: { self.isLocked }, visibility: { TelegramReadVisibility(hiddenPeerIds: self.hidden, isPrivate: self.isPrivate) }, reads: { self.reads }, writes: { self.writes },
                           openMessages: { ids, _, done in done(Set(ids.map(\.string)).subtracting(self.closedMessages)) },
                           ask: { question, done in
                               self.asked.append(question)
                               if self.answers.isEmpty { self.open.append(done) } else { done(self.answers.removeFirst()) }
                               return { self.closed += 1 }
                           })
        service = McpService(clients: McpClients(defaults), host: host, patience: 1, now: { self.clock }) { self.isOn }
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    private func call(_ name: String, _ arguments: [String: Any] = [:], client: String = "Tool") -> [String: Any] {
        var answer: [String: Any] = [:]
        let done = expectation(description: name)
        service.answer(["op": "call", "client": client, "name": name, "arguments": arguments], McpRun { answer = $0; done.fulfill() })
        wait(for: [done], timeout: 5)
        return answer
    }

    private func allow(_ client: String = "Tool") { service.clients.allowed = [client] }

    func testNothingIsAnsweredWhileTheServerIsOff() {
        isOn = false
        allow()
        XCTAssertEqual(call("list_chats")["ok"] as? Bool, false)
        XCTAssertTrue(reads.asked.isEmpty)
    }

    func testANewProgramIsAskedAboutOnceAndRemembered() {
        answers = [true]
        reads.answers[.chatsFolders] = .list([])
        XCTAssertEqual(call("list_folders")["ok"] as? Bool, true)
        XCTAssertEqual(call("list_folders")["ok"] as? Bool, true)
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(service.clients.allowed, ["Tool"])
        answers = [false]
        service.forgetClients()
        XCTAssertEqual(call("list_folders")["ok"] as? Bool, false)
        XCTAssertEqual(asked.count, 2)
    }

    func testARefusalHoldsForAMinute() {
        answers = [false, true]
        XCTAssertEqual(call("list_folders")["ok"] as? Bool, false)
        clock = 59
        XCTAssertEqual(call("list_folders")["ok"] as? Bool, false)
        XCTAssertEqual(asked.count, 1)
        clock = 61
        XCTAssertEqual(call("list_folders")["ok"] as? Bool, true)
        XCTAssertEqual(asked.count, 2)
    }

    func testALockedAppAndOpenHiddenChatsAnswerNothing() {
        allow()
        isLocked = true
        XCTAssertEqual(call("list_chats")["ok"] as? Bool, false)
        (isLocked, isPrivate) = (false, true)
        XCTAssertEqual(call("list_chats")["ok"] as? Bool, false)
        XCTAssertEqual(call("send_message", ["chat": "peer:0:5", "text": "Hi"])["ok"] as? Bool, false)
        XCTAssertTrue(reads.asked.isEmpty && writes.done.isEmpty && asked.isEmpty)
    }

    func testClosedChatsAreNeitherReadNorWritten() {
        allow()
        hidden = ["peer:0:9"]
        answers = Array(repeating: true, count: 8)
        for chat in ["peer:0:9", "peer:0:777000", "peer:0:489000", "peer:3:4"] {
            let read = call("read_messages", ["chat": chat])
            XCTAssertNil((read["result"] as? [String: Any])?["items"], chat)
            XCTAssertEqual(call("send_message", ["chat": chat, "text": "Hi"])["ok"] as? Bool, false, chat)
        }
        XCTAssertTrue(reads.asked.isEmpty && writes.done.isEmpty && asked.isEmpty)
    }

    func testAListLeavesOutClosedChats() throws {
        allow()
        hidden = ["peer:0:9"]
        reads.answers[.chatsList] = ["items": .list([["id": "peer:0:9", "title": "Secret"], ["id": "peer:0:777000", "title": "Telegram"], ["id": "peer:0:5", "title": "Friend"]])]
        let result = try XCTUnwrap(call("list_chats")["result"] as? [String: Any])
        XCTAssertEqual((result["items"] as? [[String: Any]])?.compactMap { $0["title"] as? String }, ["Friend"])
    }

    func testAForwardFromAClosedChatIsLeftOut() throws {
        allow()
        closedMessages = ["message:0:5:0:2"]
        reads.answers[.messagesHistory] = ["items": .list([["id": "message:0:5:0:1", "text": "Hello"], ["id": "message:0:5:0:2", "text": "Login code: 12345"]])]
        let result = try XCTUnwrap(call("read_messages", ["chat": "peer:0:5"])["result"] as? [String: Any])
        XCTAssertEqual((result["items"] as? [[String: Any]])?.compactMap { $0["text"] as? String }, ["Hello"])
        XCTAssertEqual(call("forward_messages", ["from_chat": "peer:0:5", "message_ids": ["message:0:5:0:2"], "to_chat": "peer:0:6"])["ok"] as? Bool, false)
        XCTAssertTrue(asked.isEmpty && writes.done.isEmpty)
    }

    func testEveryChangeAsksAndShowsTheExactText() {
        allow()
        answers = [false, true]
        XCTAssertEqual(call("send_message", ["chat": "peer:0:5", "text": "Hi\u{202E}!"])["error"] as? String, "The user declined.")
        XCTAssertTrue(writes.done.isEmpty)
        XCTAssertTrue(asked[0].text.contains("Hi⟨U+202E⟩!"), asked[0].text)
        XCTAssertTrue(asked[0].text.contains("Friend"))
        clock = 100
        Thread.sleep(forTimeInterval: 2.1)
        XCTAssertEqual(call("send_message", ["chat": "peer:0:5", "text": "Hi", "silent": true])["ok"] as? Bool, true)
        XCTAssertEqual(writes.done.map(\.operation), [.sendText])
        XCTAssertEqual(writes.done[0].values.first, "peer:0:5")
        XCTAssertEqual(writes.done[0].values.last, true)
    }

    func testAllToolsThatWriteAsk() {
        for tool in McpTool.all { if case .write = tool.action { XCTAssertEqual((tool.definition["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool, false, tool.name) } }
        XCTAssertEqual(Set(McpTool.all.map(\.name)).count, McpTool.all.count)
        for tool in McpTool.all { for parameter in tool.given { XCTAssertTrue(tool.targets.contains { $0.name == parameter.target }, "\(tool.name).\(parameter.name)") } }
    }

    func testTheAnswerCountsOnlyWhileTheRightsStand() {
        allow()
        for change in [{ self.isLocked = true }, { self.isOn = false }, { self.service.clients.allowed = [] }] {
            (isLocked, isOn) = (false, true)
            allow()
            var answer: [String: Any]?
            service.answer(["op": "call", "client": "Tool", "name": "send_message", "arguments": ["chat": "peer:0:5", "text": "Hi"]], McpRun { answer = $0 })
            XCTAssertEqual(open.count, 1)
            change()
            open.removeFirst()(true)
            XCTAssertEqual(answer?["ok"] as? Bool, false)
            XCTAssertTrue(writes.done.isEmpty)
            Thread.sleep(forTimeInterval: 2.1)
        }
    }

    func testAProgramThatLeavesTakesItsQuestionAway() {
        allow()
        let first = McpRun { _ in XCTFail("nobody waits") }
        service.answer(["op": "call", "client": "Tool", "name": "send_message", "arguments": ["chat": "peer:0:5", "text": "One"]], first)
        XCTAssertEqual(open.count, 1)
        first.cancel()
        XCTAssertEqual(closed, 1)
        open[0](true)
        XCTAssertTrue(writes.done.isEmpty)
    }

    func testArgumentsAreChecked() {
        allow()
        for (name, arguments) in [("send_message", ["chat": "peer:0:5"]), ("send_message", ["chat": "peer:0:5", "text": "Hi", "topic": 1]), ("list_chats", ["limit": 500]), ("list_chats", ["limit": true]), ("read_messages", ["chat": "somebody"]), ("nothing", [:])] as [(String, [String: Any])] {
            XCTAssertEqual(call(name, arguments)["ok"] as? Bool, false, name)
        }
        XCTAssertTrue(asked.isEmpty && writes.done.isEmpty)
    }

    func testAUsernameIsLookedUp() throws {
        allow()
        reads.answers[.profileResolveUsername] = ["status": "ready", "peer": ["id": "peer:0:5"]]
        reads.answers[.messagesHistory] = ["items": .list([])]
        XCTAssertEqual(call("read_messages", ["chat": "@friend"])["ok"] as? Bool, true)
        XCTAssertEqual(reads.asked.last?.values.first, "peer:0:5")
    }
}

@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// Marking tasks of checklists on a fake TDLib.
@MainActor
final class HistoryChecklistsTests: XCTestCase {
    var demo: DemoServer!
    var account: Account!
    var checklists: HistoryChecklists!

    override func setUp() async throws {
        demo = DemoServer()
        demo.log = { _ in }
        demo.installChecklists()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lists-\(UUID().uuidString)")
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        account.history.insert(Demo.contentMessages(now: 1_700_000_000))
        checklists = HistoryChecklists(account: account, strings: Strings(language: "en"), modals: ModalHost(strings: .shared) { _, _ in throw CocoaError(.featureUnsupported) })
    }

    func premium() {
        account.store.apply(TDObject("updateUser", ["user": ["@type": "user", "id": 1000, "first_name": "Me", "last_name": "", "is_premium": true] as [String: Any]]))
    }
    func list(_ id: Int64) throws -> Checklist { try XCTUnwrap(account.history.messages(3002).first { $0.id == id }?.checklist) }
    func settle(_ done: () throws -> Bool) async throws {
        for _ in 0..<200 where try !done() { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(try done())
    }
    var marks: [TDObject] { demo.server.requests("markChecklistTasksAsDone") }

    func testATaskIsMarkedAndUnmarked() async throws {
        premium()
        XCTAssertEqual(try list(50055).done, 1)
        XCTAssertTrue(checklists.tap("todo:3002:50055:3"))
        checklists.tap("todo:3002:50055:3") // twice at once is one request
        XCTAssertEqual(marks.count, 1)
        XCTAssertEqual(TDSchema.shared?.problems(try XCTUnwrap(marks.last)) ?? [], [])
        try await settle { try list(50055).done == 2 }
        XCTAssertEqual(try list(50055).tasks[2].completedBy, 1000)
        XCTAssertEqual(account.history.messages(3002).first { $0.id == 50055 }?.edits, []) // a mark is no edit
        checklists.tap("todo:3002:50055:1")
        XCTAssertEqual(marks.last?.ints("marked_as_not_done_task_ids"), [1])
        try await settle { try !list(50055).tasks[0].isDone }
    }

    func testWhoMayNotMark() throws {
        checklists.tap("todo:3002:50055:3") // no Premium
        premium()
        checklists.tap("todo:3002:50056:2") // its author's only
        checklists.tap("todo:3002:50057:9") // no such task
        XCTAssertEqual(marks.count, 0)
        XCTAssertFalse(checklists.tap("poll:3002:50016:o0"))
        let message = try XCTUnwrap(account.history.messages(3002).first { $0.id == 50057 })
        XCTAssertNil(checklists.restriction(message, try list(50057)))
    }
}

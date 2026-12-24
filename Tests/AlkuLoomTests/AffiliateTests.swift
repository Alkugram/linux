@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
import LoomUI
@testable import TDClient
import XCTest

/// Affiliate programs: paging, joining, the link and who earns, leaving after a question.
@MainActor
final class AffiliateTests: AdminTestCase {
    private func list(_ page: AdminPage, _ key: String) -> [Value] {
        if key == "connected" { return field(page, "programs", key)?.asList ?? [] }
        guard case let .record(record)? = field(page, "programs", "suggested") else { return [] }
        return record[key]?.asList ?? []
    }
    private func text(_ row: Value?, _ key: String) -> String {
        guard case let .record(record)? = row else { return "" }
        return record[key]?.text ?? ""
    }

    func testJoinShareAndLeave() async throws {
        let me = try XCTUnwrap(account.store.myId), page = AdminAffiliatePage(admin, me)
        admin.push(page)
        await wait("both lists") { list(page, "connected").count == 1 && list(page, "profitability").count >= 2 && list(page, "date").count >= 2 }
        page.view?.handle("loadMore", [.int(2)])
        await wait("the second page") { list(page, "profitability").count == 4 }
        page.view?.handle("loadMore", [.int(4)])
        await pause()
        XCTAssertEqual(server.requests("searchAffiliatePrograms").filter { $0.object("sort_order")?.type == "affiliateProgramSortOrderProfitability" }.count, 2, "the end was reached")
        XCTAssertEqual(text(list(page, "profitability")[1], "linkURL"), text(list(page, "connected")[0], "linkURL"), "a joined one opens its link")
        XCTAssertEqual(text(list(page, "profitability")[1], "months"), "2147483647")

        page.view?.handle("openProgram", [.string("7201"), .string("7201"), .string("")])
        await wait("the program") { modals.isOpen }
        XCTAssertEqual(server.requests("connectAffiliateProgram").count, 0)
        modals.stack.last?.view.handle("join")
        await wait("joined") { list(page, "connected").count == 2 && !modals.isOpen }
        XCTAssertEqual(try last("connectAffiliateProgram").object("affiliate")?.type, "affiliateTypeCurrentUser")

        var copied = ""
        admin.onCopy = { copied = $0 }
        let id = text(list(page, "connected")[0], "id")
        page.view?.handle("openProgram", [.string(id), .string("7201"), .string(id)])
        await wait("the link") { modals.isOpen }
        let link = try XCTUnwrap(modals.stack.last?.view)
        var items: [MenuItem] = [], pick: ((String) -> Void)?
        admin.onMenu = { items = $0; pick = $1 }
        await settle { if case let .record(record)? = link.runtime.value(of: "recipients") { return (record["choices"]?.asList?.count ?? 0) > 1 } else { return false } }
        link.handle("openRecipientMenu")
        XCTAssertTrue(items.contains { $0.id == "\(channel)" }, "a channel one posts in")
        pick?("\(channel)")
        await wait("for the channel") { server.requests("connectAffiliateProgram").count == 2 }
        XCTAssertEqual(try last("connectAffiliateProgram").object("affiliate")?.int("chat_id"), channel)
        await pause()
        link.handle("copy")
        XCTAssertTrue(copied.hasSuffix("c\(channel)"), copied)
        modals.closeAll()

        page.view?.handle("programAction", [.record(["action": .string("leave"), "peerId": .string("7201"), "linkId": .string(id)])])
        await answer(false, nothingSent: ["disconnectAffiliateProgram"])
        page.view?.handle("programAction", [.record(["action": .string("leave"), "peerId": .string("7201"), "linkId": .string(id)])])
        await answer(true, nothingSent: ["disconnectAffiliateProgram"])
        await wait("left") { list(page, "connected").count == 1 }
    }
}

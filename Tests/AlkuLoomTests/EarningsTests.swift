@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
@testable import TDClient
import XCTest

/// A channel's earnings are only looked at: no button of the page sends anything that moves money or changes the channel.
@MainActor
final class EarningsTests: AdminTestCase {
    private func count(_ page: AdminPage, _ key: String) -> Int { field(page, "revenue", key)?.asList?.count ?? 0 }

    func testNothingLeavesThePage() async throws {
        let edit = await open(AdminEditPage(admin, channel))
        XCTAssertTrue(rows(edit).contains("earnings"))
        let page = AdminEarningsPage(admin, channel)
        admin.push(page)
        await wait("the numbers") { count(page, "tonRows") == 4 && count(page, "starRows") == 25 }
        XCTAssertEqual(count(page, "graphs"), 3)
        page.view?.handle("select", [.string("transactions"), .int(1)])
        await wait("the switch of ads") { field(page, "ads", "ready") == .bool(true) }
        let safe = Set(server.requests.map(\.type))
        for (event, args) in [("withdrawTon", []), ("withdrawStars", [])] as [(String, [Value])] {
            page.view?.handle(event, args)
            await wait("\(event): a notice") { modals.isOpen }
            _ = modals.key(36)
            await settle { !modals.isOpen && page.view?.runtime.value(of: "checking") == .bool(false) }
        }
        await pause()
        XCTAssertEqual(page.view?.runtime.value(of: "checking"), .bool(false), "the button is free again")
        let after = Set(server.requests.map(\.type)).subtracting(safe)
        XCTAssertEqual(after, [], "nothing was asked for")
        for type in ["getChatRevenueWithdrawalUrl", "getStarWithdrawalUrl", "toggleSupergroupCanHaveSponsoredMessages"] { XCTAssertEqual(server.requests(type).count, 0, type) }
    }

    func testWords() async throws {
        let page = AdminEarningsPage(admin, channel)
        func words(_ type: [String: Any]) -> (title: String, date: Int64, detail: String?) { page.words(TDObject("chatRevenueTransaction", ["type": type])) }
        let failed = words(["@type": "chatRevenueTransactionTypeFragmentWithdrawal", "withdrawal_date": 5, "state": ["@type": "revenueWithdrawalStateFailed"] as [String: Any]])
        XCTAssertEqual(failed.detail, Strings.shared("Monetization.Transaction.Failed"))
        XCTAssertEqual(failed.date, 5)
        XCTAssertEqual(AdminEarningsPage.balance(42_780_000_000, rate: 2.5), .record(["amount": .int(42_780_000_000), "text": .string("42.78"), "positive": .bool(true), "usd": .string("$106.95")]))
        demo.set(channel, full: ["can_get_revenue_statistics": false, "can_get_star_revenue_statistics": false])
        let edit = await open(AdminEditPage(admin, channel))
        await wait("no row") { !rows(edit).contains("earnings") }
    }
}

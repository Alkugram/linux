@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
@testable import TDClient
import XCTest

/// The buttons of the Stars pages: subscriptions.
final class StarActionTests: PaymentTestCase {
    var actions: StarActions!

    override func setUp() async throws {
        try await super.setUp()
        actions = StarActions(desk: desk)
        stars.actions = actions
    }

    private func plan(cancelled: Bool = false, link: String = "https://t.me/+abc") -> StarPlan {
        StarPlan(raw: TDObject("starSubscription", ["id": "s1", "chat_id": 2004, "expiration_date": 2_000_000_000, "is_canceled": cancelled, "pricing": ["@type": "starSubscriptionPricing", "period": 2_592_000, "star_count": 5000] as [String: Any],
                                                    "type": ["@type": "starSubscriptionTypeChannel", "can_reuse": false, "invite_link": link] as [String: Any]]))
    }

    func testCancellingIsSentOnce() async {
        server.hold("editStarSubscription")
        stars.plans = [plan()]
        actions.cancel(plan(), true)
        actions.cancel(plan(), true)
        await pause()
        XCTAssertEqual(server.requests("editStarSubscription").map { $0.json() }, [#"{"@type":"editStarSubscription","is_canceled":true,"subscription_id":"s1"}"#])
        server.release("editStarSubscription", TDObject("ok"))
        await wait("marked") { stars.plans[0].raw.bool("is_canceled") }
        XCTAssertNil(desk.open)
    }

    func testGoingOnIsAskedOnTheCard() async {
        server.on("editStarSubscription", TDObject("ok"))
        stars.plans = [plan(cancelled: true)]
        actions.cancel(stars.plans[0], false)
        XCTAssertEqual(server.requests("editStarSubscription").count, 0)
        XCTAssertEqual(card("label"), "Renew for 5 000 Stars")
        press()
        await wait("sent") { !stars.plans[0].raw.bool("is_canceled") }
        XCTAssertEqual(topUps, [], "nothing is taken now")
        XCTAssertEqual(server.requests("editStarSubscription").map { $0.bool("is_canceled") }, [false])
    }

    func testJoiningAgainIsFree() async {
        server.on("reuseStarSubscription", TDObject("ok"))
        var opened: Int64?
        stars.openChat = { opened = $0 }
        actions.fulfil(plan())
        await wait("opened") { opened == 2004 }
        XCTAssertEqual(server.requests("reuseStarSubscription").count, 1)
    }

    func testAnExpiredOneGoesByItsLink() {
        var link = ""
        stars.openURL = { link = $0 }
        actions.renew(plan())
        XCTAssertEqual(link, "https://t.me/+abc")
    }
}

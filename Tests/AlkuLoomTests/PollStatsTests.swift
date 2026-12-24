@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
@testable import TDClient
import XCTest

/// The statistics of a poll's votes, and their item in the message's menu.
@MainActor
final class PollStatsTests: AdminTestCase {
    func testPollStatistics() async throws {
        var token = true
        server.on("getPollVoteStatistics") { _ in TDObject("pollVoteStatistics", ["vote_graph": ["@type": "statisticalGraphAsync", "token": "t"] as [String: Any]]) }
        server.on("getStatisticalGraph") { _ in
            token = false
            return TDObject("statisticalGraphData", ["zoom_token": "", "json_data": DemoAdmin.graph([("A", "BLUE#3497ED", 14, 6)], points: 10, step: 3600)])
        }
        let page = AdminPollStatsPage(admin, channel, 1 << 20)
        admin.push(page)
        // The document asks for a graph that is not there yet by itself.
        await wait("the graph") { !token && field(page, "stats", "graphState") == .string("available") }
        XCTAssertEqual(try last("getPollVoteStatistics").int("message_id"), 1 << 20)
    }

    func testMenuOffersStatistics() throws {
        var extras = MessageExtras()
        extras.pollStatistics = true
        let message = try XCTUnwrap(HistoryMessage(TDObject("message", ["id": 1, "chat_id": channel, "date": 1, "sender_id": Account.sender(channel), "content": ["@type": "messagePoll"] as [String: Any]])))
        let ids = MessageMenu.items(for: message, permissions: MessagePermissions(), extras: extras).map(\.id)
        XCTAssertTrue(ids.contains("pollStatistics"))
        XCTAssertFalse(ids.contains("statistics"))
    }
}

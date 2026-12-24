import AlkuCore
import Foundation
import LoomCore
import TDClient

/// How a poll's votes came over time (message.pollstats.loom, getPollVoteStatistics), from the poll's menu.
public final class AdminPollStatsPage: AdminPage {
    private let message: Int64
    private let charts = StatsCharts()
    /// nil: not answered yet.
    private var graph: TDObject?

    public init(_ admin: Admin, _ chat: Int64, _ message: Int64) {
        self.message = message
        super.init(admin, chat, "message.pollstats", ["pollStats"])
    }

    override func start() {
        run { [self] in
            do { graph = try await account.client.request(TDObject("getPollVoteStatistics", ["chat_id": chat, "message_id": message, "is_dark": MacGlass.isDark])).object("vote_graph") } catch { graph = Self.failed(error, strings) }
            update()
        }
    }
    private static func failed(_ error: Error, _ strings: Strings) -> TDObject { TDObject("statisticalGraphError", ["error_message": (error as? TDError)?.message ?? strings("UnknownError")]) }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "pollStats.timeline") { [unowned self] in
            // A graph without a word for its error has no votes to show.
            let empty = graph?.type == "statisticalGraphError" && graph?.string("error_message")?.isEmpty != false
            return .record(["graphState": graph == nil ? .null : .string(graph?.type == "statisticalGraphAsync" ? "onDemand" : "available"),
                            "chart": empty ? .record(["id": .string("votes"), "state": .string("empty")]) : charts.record("votes", graph, .lines)])
        }
        action(libraries, "pollStats.loadTimeline") { [weak self] _ in
            guard let self, self.graph?.type == "statisticalGraphAsync", let token = self.graph?.string("token") else { return }
            self.run {
                do { self.graph = try await self.account.statisticsGraph(self.chat, token: token) } catch { self.graph = Self.failed(error, self.strings) }
                if !self.isClosed { self.update() }
            }
        }
    }
}

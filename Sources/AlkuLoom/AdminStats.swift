import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import TDClient

/// Telegram's statistics graphs as the records Loom's `StatsChart` draws (the Mac's StatisticsLoomCharts).
final class StatsCharts {
    enum Kind: String {
        case lines, pie, area, bars, hourly, twoAxis
        var type: String {
            switch self {
            case .lines: return "line"
            case .pie, .area: return "percent"
            case .bars: return "stackedBars"
            case .hourly, .twoAxis: return "step"
            }
        }
        var zooms: Bool { self == .twoAxis }
        var minRange: Double { self == .lines || self == .twoAxis ? 0.085 : 0.05 }
    }

    private var made: [String: (graph: TDObject?, source: String, record: Value, kind: Kind)] = [:]
    private var version = 0

    /// `graph` nil: TDLib has not answered yet.
    func record(_ id: String, _ graph: TDObject?, _ kind: Kind, series: Int = 2, currency: String = "", rate: Double = 1) -> Value {
        if let old = made[id], old.graph?.json == graph?.json { return old.record }
        version += 1
        let source = "chart:\(id)#\(version)"
        var fields: [String: Value]
        switch graph?.type {
        case "statisticalGraphData":
            fields = Self.fields(graph?.string("json_data") ?? "", kind, zoomable: kind.zooms && graph?.string("zoom_token")?.isEmpty == false) ?? ["state": .string("error"), "error": .string(" ")]
        case "statisticalGraphError": fields = ["state": .string("error"), "error": .string(graph?.string("error_message") ?? "")]
        default: fields = ["state": .string("skeleton"), "seriesCount": .int(series)]
        }
        // Sums: "TON" or "XTR" with what one is worth in dollars.
        if !currency.isEmpty, case var .record(options)? = fields["options"] {
            options["currency"] = .string(currency)
            options["rate"] = .double(rate)
            fields["options"] = .record(options)
        }
        fields["source"] = .string(source)
        fields["id"] = .string(id)
        let record = Value.record(fields)
        made[id] = (graph, source, record, kind)
        return record
    }

    /// The graph a chart on the page shows, and the token that zooms into it.
    func entry(source: String) -> (id: String, token: String, kind: Kind)? {
        guard let (id, entry) = made.first(where: { $0.value.source == source }), let token = entry.graph?.string("zoom_token"), !token.isEmpty else { return nil }
        return (id, token, entry.kind)
    }

    /// Telegram's chart JSON: columns of numbers with their kinds, names and colours.
    static func fields(_ json: String, _ kind: Kind, zoomable: Bool = false, zoomed: Bool = false) -> [String: Value]? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any], let columns = object["columns"] as? [[Any]], let types = object["types"] as? [String: String],
              let names = object["names"] as? [String: String], let colors = object["colors"] as? [String: String] else { return nil }
        func number(_ value: Any) -> Double { (value as? NSNumber)?.doubleValue ?? (value as? Double) ?? (value as? Int).map(Double.init) ?? 0 }
        var axis: [Double] = [], series: [Value] = []
        for column in columns {
            guard let id = column.first as? String else { return nil }
            let values = column.dropFirst().map(number)
            if types[id] == "x" {
                axis = values.map { $0 < 24 ? $0 : $0 / 1000 }
            } else {
                // "GREEN#34C759": a name Telegram maps to the theme, and the colour itself.
                let color = colors[id].map { text in text.firstIndex(of: "#").map { String(text[$0...]) } ?? text } ?? "#3497ED"
                series.append(.record(["id": .string("y\(series.count)"), "name": .string(names[id] ?? ""), "color": .string(color.uppercased()), "values": .list(values.map(Value.double))]))
            }
        }
        guard !axis.isEmpty, !series.isEmpty, series.allSatisfy({ if case let .record(r) = $0 { return r["values"]?.asList?.count == axis.count }; return false }) else { return nil }
        let trailing = axis.count > 1 && ["stackedBars", "bars", "step"].contains(kind.type) ? axis[1] - axis[0] : 0
        let span = axis[axis.count - 1] - axis[0] + trailing
        // The last two months show first.
        let start = span > 0 && !zoomed ? max(trailing / span, 1 - 60 * 86_400 / span) : 0
        let format = zoomed ? (axis.count > 1 && axis[1] - axis[0] <= 300 ? "minutes5" : "hour") : kind == .hourly ? "timeOfDay" : kind == .lines && axis.count > 1 && axis[1] - axis[0] < 43_200 ? (axis[1] - axis[0] <= 600 ? "minutes5" : "hour") : "day"
        return [
            "state": .string("chart"), "type": .string(kind.type), "series": .list(series), "x": .list(axis.map(Value.double)), "range": .list([.double(start), .double(1)]),
            "options": .record(["dualAxis": .bool(kind == .twoAxis), "xFormat": .string(format), "currency": .string(""), "rate": .double(1), "zoomable": .bool(zoomable), "zoomed": .bool(zoomed),
                                "zoomToPie": .bool(kind.type == "percent"), "minRange": .double(kind.minRange)]),
        ]
    }
}

extension TDObject {
    func number(_ key: String) -> Double { (fields[key] as? NSNumber)?.doubleValue ?? (fields[key] as? Double) ?? (fields[key] as? Int).map(Double.init) ?? 0 }
    var json: String { (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "" }
}

/// What the two statistics pages share: TDLib's statistics, and the graphs it gives later.
public class AdminStatsPage: AdminPage {
    struct Graph { var id: String, field: String, title: String, kind: StatsCharts.Kind, optional = false }
    let charts = StatsCharts()
    var stats: TDObject?
    var graphs: [String: TDObject] = [:]
    /// TDLib refused.
    private(set) var failed = false
    var all: [Graph] { [] }

    override func start() {
        run { [self] in
            guard rights != nil, await canRead() else { return }
            do { stats = try await account.statistics(chat, dark: MacGlass.isDark) } catch { failed = true; admin.fail(error); return }
            guard let stats else { return }
            for graph in all { graphs[graph.id] = stats.object(graph.field) }
            await loaded()
            update()
            for graph in all { if let token = graphs[graph.id]?.string("token"), graphs[graph.id]?.type == "statisticalGraphAsync" { load(graph.id, token) } }
        }
    }
    @MainActor func canRead() async -> Bool {
        if full == nil { await admin.reload(chat) }
        return full?.bool("can_get_statistics") == true
    }
    @MainActor func loaded() async {}
    private func load(_ id: String, _ token: String) {
        run { [self] in
            graphs[id] = (try? await account.statisticsGraph(chat, token: token)) ?? TDObject("statisticalGraphError", ["error_message": strings("UnknownError")])
            guard !isClosed else { return }
            update()
        }
    }

    /// An empty graph (TDLib: an error without a text) is left out.
    func isEmpty(_ graph: Graph) -> Bool {
        let value = graphs[graph.id]
        return value?.type == "statisticalGraphError" && value?.string("error_message")?.isEmpty != false || value?.type == "statisticalGraphData" && value?.string("json_data")?.isEmpty != false
    }
    func record(_ graph: Graph) -> Value { charts.record(graph.id, graphs[graph.id], graph.kind, series: graph.id == "growthGraph" ? 1 : 2) }

    /// "+1.2K (3.40%)" and its colour.
    static func change(_ value: TDObject) -> (text: String, tint: String) {
        let now = value.number("value"), before = value.number("previous_value"), delta = now - before
        guard Int(delta) != 0 || delta != 0 else { return ("", "") }
        var text = (delta > 0 ? "+" : "-") + Admin.short(Int(abs(delta)))
        if before > 0 { text += String(format: " (%.02f%%)", abs(delta / before) * 100) }
        return (text, delta < 0 ? "red" : "green")
    }
    func zoom(_ libraries: LoomLibraries) {
        libraries.implementAction("channelStatistics.loadChartDetail") { [weak self] args, call in
            defer { call.reply() }
            guard let self, let entry = self.charts.entry(source: Self.text(args, 0)), let x = args.indices.contains(1) ? args[1].asDouble : nil else { return }
            Task { @MainActor in
                guard let graph = try? await self.account.statisticsGraph(self.chat, token: entry.token, x: Int64((x * 1000).rounded())), !self.isClosed,
                      let fields = StatsCharts.fields(graph.string("json_data") ?? "", entry.kind, zoomed: true) else { return }
                call.send("statsChartDetail", [.string(entry.id), args[0], .record(fields)])
                LoomTransaction.flush()
            }
        }
    }
}

/// A channel's statistics (channel.statistics.loom).
public final class AdminChannelStatsPage: AdminStatsPage {
    private var posts: [(info: TDObject, message: TDObject)] = []

    init(_ admin: Admin, _ chat: Int64) { super.init(admin, chat, "channel.statistics", ["channelStatistics"]) }

    override var all: [Graph] {
        func graph(_ id: String, _ field: String, _ title: String, _ kind: StatsCharts.Kind, optional: Bool = true) -> Graph { Graph(id: id, field: field, title: "ChannelStats.Graph." + title, kind: kind, optional: optional) }
        return [graph("growthGraph", "member_count_graph", "Growth", .lines, optional: false), graph("followersGraph", "join_graph", "Followers", .lines, optional: false),
                graph("muteGraph", "mute_graph", "Notifications", .lines, optional: false), graph("topHoursGraph", "view_count_by_hour_graph", "ViewsByHours", .hourly, optional: false),
                graph("viewsBySourceGraph", "view_count_by_source_graph", "ViewsBySource", .bars), graph("newFollowersBySourceGraph", "join_by_source_graph", "NewFollowersBySource", .bars),
                graph("languagesGraph", "language_graph", "Language", .pie), graph("interactionsGraph", "message_interaction_graph", "Interactions", .twoAxis),
                graph("reactionsByEmotionGraph", "message_reaction_graph", "Reactions", .bars), graph("storyInteractionsGraph", "story_interaction_graph", "Stories", .twoAxis),
                graph("storyReactionsByEmotionGraph", "story_reaction_graph", "StoriesReactions", .bars)]
    }

    @MainActor override func loaded() async {
        for info in stats?.objects("recent_interactions") ?? [] {
            guard let type = info.object("object_type"), type.type == "chatStatisticsObjectTypeMessage", let id = type.int("message_id"),
                  let message = try? await account.client.request(TDObject("getMessage", ["chat_id": chat, "message_id": id])) else { continue }
            posts.append((info, message))
        }
        posts.sort { ($0.message.int("date") ?? 0) > ($1.message.int("date") ?? 0) }
    }

    /// The overview's tiles, in the Mac's order; what is zero is left out.
    func overview() -> [(title: String, value: String, change: (text: String, tint: String))] {
        guard let stats else { return [] }
        var tiles: [(String, String, (text: String, tint: String))] = []
        for (title, field) in [("followers", "member_count"), ("enabledNotifications", ""), ("viewsPerPost", "mean_message_view_count"), ("viewsPerStory", "mean_story_view_count"), ("sharesPerPost", "mean_message_share_count"),
                               ("sharesPerStory", "mean_story_share_count"), ("reactionsPerPost", "mean_message_reaction_count"), ("reactionsPerStory", "mean_story_reaction_count")] {
            if field.isEmpty {
                let percent = stats.number("enabled_notifications_percentage")
                if percent > 0 { tiles.append((title, String(format: "%.02f%%", percent), ("", ""))) }
            } else if let value = stats.object(field), value.number("value") > 0 { tiles.append((title, Admin.short(Int(value.number("value"))), Self.change(value))) }
        }
        return tiles
    }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "channelStatistics.state") { [unowned self] in
            let loading = stats == nil
            let tiles: [Value] = (loading ? Array(repeating: ("0", "0", ("", "")), count: 4) : overview()).enumerated().map { i, tile in
                .record(["id": .int(i), "title": .string(tile.0), "value": .string(tile.1), "spokenValue": .string(tile.1 + (tile.2.0.isEmpty ? "" : " " + tile.2.0)), "detail": .string(tile.2.0), "tint": .string(tile.2.1)])
            }
            let shown = loading ? Array(all.prefix(3)) : all.filter { !isEmpty($0) }
            return .record([
                "ready": .bool(true), "loading": .bool(loading),
                "overview": .record(["id": .string("overview"), "state": .string(loading ? "skeleton" : "overview"),
                                     "rows": .list(stride(from: 0, to: tiles.count, by: 2).map { .record(["id": .int($0), "tiles": .list(Array(tiles[$0..<min($0 + 2, tiles.count)]))]) })]),
                "graphs": .list(shown.map { .record(["id": .string($0.id), "titleKey": .string($0.title), "chart": record($0)]) }),
                "posts": .list(posts.map(post)),
            ])
        }
        action(libraries, "channelStatistics.openPost") { [weak self] args in
            guard let self, let id = Int64(Self.text(args, 0).replacingOccurrences(of: "message.", with: "")) else { return }
            self.admin.push(AdminPostStatsPage(self.admin, self.chat, id))
        }
        zoom(libraries)
    }

    private func post(_ post: (info: TDObject, message: TDObject)) -> Value {
        let message = HistoryMessage(post.message), id = post.message.int("id") ?? 0
        let shares = Int(post.info.int("forward_count") ?? 0), likes = Int(post.info.int("reaction_count") ?? 0)
        return .record(["id": .string("message.\(id)"), "title": .string(message.text.replacingOccurrences(of: "\n", with: " ")), "date": .string(admin.date(post.message.int("date") ?? 0)),
                        "views": .int(Int(post.info.int("view_count") ?? 0)), "shares": .string(shares > 0 ? Numbers.separated(Int(shares)) : ""), "likes": .string(likes > 0 ? Numbers.separated(Int(likes)) : ""),
                        "image": .string(message.photo?.path.map { "media:visual:f:" + $0 } ?? ""), "story": .bool(false), "live": .bool(false)])
    }
}

/// A group's statistics (statistics.groups.loom).
public final class AdminGroupStatsPage: AdminStatsPage {
    init(_ admin: Admin, _ chat: Int64) { super.init(admin, chat, "statistics.groups", ["groupsStats", "peers"]) }

    override var all: [Graph] {
        [("growthGraph", "member_count_graph", StatsCharts.Kind.lines), ("membersGraph", "join_graph", .lines), ("newMembersBySourceGraph", "join_by_source_graph", .bars), ("languagesGraph", "language_graph", .pie),
         ("messagesGraph", "message_content_graph", .bars), ("actionsGraph", "action_graph", .lines), ("topHoursGraph", "day_graph", .hourly), ("topWeekdaysGraph", "week_graph", .area)]
            .map { Graph(id: $0.0, field: $0.1, title: "", kind: $0.2) }
    }

    @MainActor override func loaded() async {
        guard let stats else { return }
        await admin.load(["top_senders", "top_administrators", "top_inviters"].flatMap { stats.objects($0) }.compactMap { $0.int("user_id") })
    }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "groupsStats.state") { [unowned self] in
            let loading = stats == nil
            func value(_ field: String) -> Value {
                let value = stats?.object(field), now = value?.number("value") ?? 0, before = value?.number("previous_value") ?? 0
                return .record(["current": .double(now), "previous": .double(before), "value": .string(Admin.short(Int(now))), "deltaMagnitude": .string(Admin.short(Int(abs(now - before))))])
            }
            func people(_ field: String, _ counts: [(String, String)]) -> Value {
                .list((stats?.objects(field) ?? []).map { info in
                    let id = info.int("user_id") ?? 0
                    var fields: [String: Value] = ["id": .string("\(id)"), "hasTitle": .bool(account.store.users[id]?.name.isEmpty == false)]
                    for (name, key) in counts { fields[name] = .int(Int(info.int(key) ?? 0)) }
                    return .record(fields)
                })
            }
            let shown = loading ? Array(all.prefix(2)) : all
            var charts: [String: Value] = [:]
            for graph in shown { charts[graph.id] = !loading && isEmpty(graph) ? .record(["id": .string(graph.id), "state": .string("empty")]) : record(graph) }
            let period = stats?.object("period")
            return .record([
                "dates": period.map { .record(["start": .string(admin.date($0.int("start_date") ?? 0, "dMMMy")), "end": .string(admin.date($0.int("end_date") ?? 0, "dMMMy"))]) } ?? .null,
                "overview": .record(["members": value("member_count"), "messages": value("message_count"), "viewers": value("viewer_count"), "posters": value("sender_count")]),
                "overviewColors": .record(["textMatchesGreen": .bool(false), "textMatchesRed": .bool(false), "redMatchesGreen": .bool(false)]), "charts": .record(charts),
                "posters": people("top_senders", [("messageCount", "sent_message_count"), ("averageChars", "average_character_count")]),
                "admins": people("top_administrators", [("deletedCount", "deleted_message_count"), ("kickedCount", "banned_user_count"), ("bannedCount", "restricted_user_count")]),
                "inviters": people("top_inviters", [("inviteCount", "added_member_count")]),
            ])
        }
        action(libraries, "groupsStats.openProfile") { [weak self] args in Int64(Self.text(args, 0)).map { self?.admin.onProfile?($0) } }
        installPeers(libraries)
    }
}

/// One post's statistics (statistics.message.loom): its views, its graphs, and who forwarded it in public.
public final class AdminPostStatsPage: AdminPage {
    private let message: Int64
    private let charts = StatsCharts()
    private var info: TDObject?, graphs: [(id: String, title: String, kind: StatsCharts.Kind, graph: TDObject?)]
    private var forwards: [TDObject] = [], total = 0
    private var ready = false

    public init(_ admin: Admin, _ chat: Int64, _ message: Int64) {
        self.message = message
        graphs = [("interactions", "Stats.MessageInteractionsTitle", .twoAxis, nil), ("reactions", "Stats.MessageReactionsTitle", .bars, nil)]
        super.init(admin, chat, "statistics.message", ["messageStats"])
    }

    override func start() {
        run { [self] in
            info = try? await account.client.request(TDObject("getMessage", ["chat_id": chat, "message_id": message]))
            if let page = try? await account.client.request(TDObject("getMessagePublicForwards", ["chat_id": chat, "message_id": message, "offset": "", "limit": 50])) {
                forwards = page.objects("forwards").filter { $0.type == "publicForwardMessage" }
                total = Int(page.int("total_count") ?? 0)
                await admin.load(forwards.compactMap { $0.object("message")?.int("chat_id") })
            }
            let stats = try? await account.messageStatistics(chat, message, dark: MacGlass.isDark)
            graphs[0].graph = stats?.object("message_interaction_graph") ?? TDObject("statisticalGraphError", ["error_message": strings("UnknownError")])
            graphs[1].graph = stats?.object("message_reaction_graph")
            ready = true
            update()
            for i in graphs.indices {
                guard graphs[i].graph?.type == "statisticalGraphAsync", let token = graphs[i].graph?.string("token") else { continue }
                graphs[i].graph = (try? await account.statisticsGraph(chat, token: token)) ?? TDObject("statisticalGraphError", ["error_message": strings("UnknownError")])
                guard !isClosed else { return }
                update()
            }
        }
    }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "messageStats.data") { [unowned self] in
            let interaction = info?.object("interaction_info"), shares = Int(interaction?.int("forward_count") ?? 0)
            let shown = graphs.filter { !ready || $0.graph != nil && !($0.graph?.type == "statisticalGraphError" && $0.graph?.string("error_message")?.isEmpty != false) }
            return .record([
                "ready": .bool(ready), "views": .int(Int(interaction?.int("view_count") ?? 0)), "publicShares": .int(total), "privateShares": .int(max(0, shares - total)),
                "charts": .list(shown.map { .record(["id": .string($0.id), "titleKey": .string($0.title), "chart": charts.record($0.id, $0.graph, $0.kind)]) }),
                "forwards": .list(forwards.compactMap { forward in
                    guard let message = forward.object("message"), let from = message.int("chat_id") else { return nil }
                    let info = message.object("interaction_info")
                    return .record(["id": .string("message:\(from):\(message.int("id") ?? 0)"), "title": .string(admin.title(from)), "date": .string(admin.date(message.int("date") ?? 0)), "avatar": .string(admin.avatar(from, 30)),
                                    "kind": .string("message"), "live": .bool(false), "views": .int(Int(info?.int("view_count") ?? 0)), "shares": .int(0),
                                    "reactions": .int((info?.object("reactions")?.objects("reactions") ?? []).reduce(0) { $0 + Int($1.int("total_count") ?? 0) })])
                }),
            ])
        }
        action(libraries, "messageStats.openForward") { [weak self] args in
            let parts = Self.text(args, 0).split(separator: ":").compactMap { Int64($0) }
            if parts.count == 2 { self?.admin.onMessage?(parts[0], parts[1]) }
        }
    }
}

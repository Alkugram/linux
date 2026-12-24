import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// What a channel earned from ads and Stars (the Mac's monetization.revenue), to look at. Withdrawing, buying ads and
/// switching ads off are not done here: their buttons say so.
public final class AdminEarningsPage: AdminPage {
    private let charts = StatsCharts()
    private var ton: TDObject?, stars: TDObject?
    private var graphs: [String: TDObject] = [:]
    private var tonRows: [TDObject] = [], starRows: [TDObject] = []
    /// The next page's offset; nil: the end, or nothing to ask.
    private var next: [String: String] = [:]
    private var loading: Set<String> = []
    private var ready = false
    private var ads: (level: Int, now: Int)?

    init(_ admin: Admin, _ chat: Int64) { super.init(admin, chat, "monetization.revenue", ["monetization", "navigate"]) }

    static func isOffered(_ full: TDObject) -> Bool { full.bool("can_get_revenue_statistics") || full.bool("can_get_star_revenue_statistics") }

    override func start() {
        run { [self] in
            if full == nil { await admin.reload(chat) }
            guard let full, Self.isOffered(full) else { return admin.modals.info(text: strings("Channel.Error.DontHavePermissions")) }
            var failure: Error?
            if full.bool("can_get_revenue_statistics") {
                do { ton = try await account.client.request(TDObject("getChatRevenueStatistics", ["chat_id": chat, "is_dark": MacGlass.isDark])) } catch { failure = error }
                next["TON"] = ""
            }
            if full.bool("can_get_star_revenue_statistics") {
                do { stars = try await account.client.request(TDObject("getStarRevenueStatistics", ["owner_id": Account.sender(chat), "is_dark": MacGlass.isDark])) } catch { failure = failure ?? error }
                next["XTR"] = ""
            }
            guard !isClosed else { return }
            if ton == nil, stars == nil, let failure { return admin.fail(failure) }
            for (id, graph) in [("topHours", ton?.object("revenue_by_hour_graph")), ("adRevenue", ton?.object("revenue_graph")), ("starsRevenue", stars?.object("revenue_by_day_graph"))] { graphs[id] = graph }
            ready = true
            update()
            load("TON")
            load("XTR")
            for (id, graph) in graphs where graph.type == "statisticalGraphAsync" { loadGraph(id, graph.string("token") ?? "") }
            if rights?.isChannel == true, let features = try? await account.boostFeatures(isChannel: true), let status = try? await account.boostStatus(chat), !isClosed {
                ads = (Int(features.int("min_sponsored_message_disable_boost_level") ?? 50), Int(status.int("level") ?? 0))
                update()
            }
        }
    }

    private func loadGraph(_ id: String, _ token: String) {
        run { [self] in
            graphs[id] = (try? await account.statisticsGraph(chat, token: token)) ?? TDObject("statisticalGraphError", ["error_message": strings("UnknownError")])
            if !isClosed { update() }
        }
    }

    private func load(_ currency: String) {
        guard let offset = next[currency], loading.insert(currency).inserted else { return }
        let isTon = currency == "TON"
        update()
        run { [self] in
            let request = isTon ? TDObject("getChatRevenueTransactions", ["chat_id": chat, "offset": offset, "limit": 25])
                : TDObject("getStarTransactions", ["owner_id": Account.sender(chat), "subscription_id": "", "offset": offset, "limit": 25])
            let page = try? await account.client.request(request), rows = page?.objects("transactions") ?? []
            if isTon { tonRows += rows } else {
                let known = Set(starRows.map { StarDeal(stars: $0).key })
                starRows += rows.filter { !known.contains(StarDeal(stars: $0).key) }
                await admin.load(rows.compactMap { StarDeal(stars: $0).peer })
            }
            next[currency] = page?.string("next_offset").flatMap { $0.isEmpty || rows.isEmpty ? nil : $0 }
            loading.remove(currency)
            if !isClosed { update() }
        }
    }

    // MARK: What it shows

    /// Billionths of a coin as the overview writes them, with what they are worth.
    static func balance(_ nanos: Int64, rate: Double) -> Value {
        .record(["amount": .int(Int(nanos)), "text": .string(StarsFormat.decimal(nanos)), "positive": .bool(nanos > 0), "usd": .string("$" + String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double(nanos) / 1_000_000_000 * rate))])
    }

    private func graph(_ id: String, _ title: String, _ kind: StatsCharts.Kind, currency: String = "", rate: Double = 1) -> Value? {
        guard let graph = graphs[id] else { return nil }
        // TDLib's empty graph: an error without a text.
        if graph.type == "statisticalGraphError", graph.string("error_message")?.isEmpty != false { return nil }
        return .record(["title": .string(title), "chart": charts.record(id, graph, kind, series: 1, currency: currency, rate: rate)])
    }

    /// A row of the TON history: its words, date and picture.
    func words(_ transaction: TDObject) -> (title: String, date: Int64, detail: String?) {
        let type = transaction.object("type")
        switch type?.type {
        case "chatRevenueTransactionTypeSponsoredMessageEarnings":
            return (strings("Monetization.Transaction.Proceeds"), type?.int("end_date") ?? 0, nil)
        case "chatRevenueTransactionTypeSuggestedPostEarnings":
            return (admin.name(type?.int("user_id") ?? 0), 0, nil)
        case "chatRevenueTransactionTypeFragmentWithdrawal":
            let state = type?.object("state")?.type
            return (strings.filled("Monetization.Transaction.Withdrawal", "Fragment"), type?.int("withdrawal_date") ?? 0,
                    state == "revenueWithdrawalStatePending" ? strings("Monetization.Transaction.Pending") : state == "revenueWithdrawalStateFailed" ? strings("Monetization.Transaction.Failed") : nil)
        case "chatRevenueTransactionTypeFragmentRefund":
            return (strings("Monetization.Transaction.Refund"), type?.int("refund_date") ?? 0, nil)
        default: return (strings("Star.List.Transaction.Unknown"), 0, nil)
        }
    }
    private func row(ton transaction: TDObject, _ index: Int) -> Value {
        let words = words(transaction), nanos = transaction.int("cryptocurrency_amount") ?? 0
        return row(id: "ton.\(index)", title: words.title, date: words.date, detail: words.detail, nanos: nanos, image: "icon.fragmentTransactionFragment", size: 40)
    }
    private func row(stars transaction: TDObject, _ index: Int) -> Value {
        let deal = StarDeal(stars: transaction), images = ["appstore": "Stars", "playmarket": "Android", "premiumbot": "PremiumBot", "apiLimitExtension": "Broadcast"]
        let names = ["appstore": "AppStore", "playmarket": "PlayMarket", "premiumbot": "PremiumBot", "fragment": "Fragment", "ads": "Ads"]
        let name = deal.peer.map(admin.name) ?? strings("Star.List.Transaction." + (names[deal.source] ?? "Unknown"))
        return row(id: "stars.\(index)", title: name, date: deal.date, detail: deal.refund ? strings("Monetization.Transaction.Refund") : deal.title, nanos: deal.nanos,
                   image: deal.peer.map { admin.avatar($0, 44) } ?? "icon.fragmentTransaction" + (images[deal.source] ?? "Fragment"), size: deal.peer == nil ? 40 : 44)
    }
    private func row(id: String, title: String, date: Int64, detail: String?, nanos: Int64, image: String, size: Int) -> Value {
        .record(["id": .string(id), "title": .string(title), "date": .string(date > 0 ? StarsFormat.fullDate(date) : ""), "detail": detail.map { .string($0) } ?? .null, "preview": .null,
                 "amount": .string((nanos < 0 ? "" : "+") + StarsFormat.decimal(nanos)), "negative": .bool(nanos < 0), "image": .string(image), "size": .int(size), "radius": .int(size / 2), "protected": .bool(false)])
    }

    private func revenue() -> Value {
        let amount = ton?.object("revenue_amount"), status = stars?.object("status"), tonRate = ton?.number("usd_rate") ?? 0, starRate = stars?.number("usd_rate") ?? 0
        func star(_ key: String) -> Value { stars == nil ? .null : Self.balance(StarsFormat.nanos(status?.object(key)), rate: starRate) }
        let wait = Int(status?.int("next_withdrawal_in") ?? 0)
        return .record([
            "loaded": .bool(ready), "isBot": .bool(false), "isChannel": .bool(rights?.isChannel == true), "hasStarsHistory": .bool(stars != nil),
            "skeletonCharts": .list(ready ? [] : [charts.record("topHoursSkeleton", nil, .hourly), charts.record("adRevenueSkeleton", nil, .bars, series: 1)]),
            "graphs": .list([graph("topHours", "Monetization.ImpressionsTitle", .hourly), graph("adRevenue", "Monetization.AdRevenueTitle", .bars, currency: "TON", rate: tonRate),
                             graph("starsRevenue", "Fragment.Stars.RevenueTitle", .bars, currency: "XTR", rate: starRate)].compactMap { $0 }),
            "ton": Self.balance(amount?.int("available_amount") ?? 0, rate: tonRate), "totalTon": Self.balance(amount?.int("total_amount") ?? 0, rate: tonRate), "stars": star("available_amount"), "totalStars": star("total_amount"),
            "tonWithdrawal": .bool(amount?.bool("withdrawal_enabled") == true), "canWithdrawTon": .bool(amount?.bool("withdrawal_enabled") == true && rights?.isCreator == true),
            "canWithdrawStars": .bool(status?.bool("withdrawal_enabled") == true), "unlockAt": .int(wait > 0 ? opened + wait : 0), "clockOffset": .int(0), "adsURL": .string(""),
            "affiliate": .bool(rights?.isChannel == true && rights?.has("postMessages") == true),
            "tonRows": .list(tonRows.enumerated().map { row(ton: $1, $0) }), "starRows": .list(starRows.enumerated().map { row(stars: $1, $0) }),
            "tonLoading": .bool(loading.contains("TON")), "starsLoading": .bool(loading.contains("XTR")), "moreTon": .bool(next["TON"] != nil), "moreStars": .bool(next["XTR"] != nil),
        ])
    }
    private let opened = Int(Date().timeIntervalSince1970)

    // MARK: What it does

    private func notHere() { admin.modals.info(text: strings("AlkuGram.Earnings.Elsewhere", fallback: "This is done on another device: AlkuGram for Linux only shows what was earned.")) }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "monetization.revenue") { [unowned self] in revenue() }
        source(libraries, "monetization.adControls") { [unowned self] in
            let level = ads?.level ?? 0, badge = strings.filled("Boost.Badge.Level", "\(level)")
            return .record(["ready": .bool(ads != nil), "restricted": .bool(rights?.isCreator == true && full?.bool("can_have_sponsored_messages") == false), "level": ads == nil ? .null : .int(level), "unlocked": .bool(ads.map { $0.now >= $0.level } ?? false),
                            "badge": .string(BoostBadge.prefix + badge), "badgeWidth": .int(BoostBadge.width(badge))])
        }
        action(libraries, "monetization.openPromo") { [weak self] _ in self.map { _ = $0.openModal(AdminEarningsAboutPage($0.admin, $0.chat)) } }
        action(libraries, "monetization.openAffiliate") { [weak self] _ in if let self { self.admin.push(AdminAffiliatePage(self.admin, self.chat)) } }
        action(libraries, "monetization.loadTransactions") { [weak self] args in self?.load(Self.text(args, 0)) }
        action(libraries, "monetization.openTransaction") { [weak self] args in self?.open(transaction: Self.text(args, 0)) }
        for name in ["setAdsRestricted", "showAdBoosts", "chooseWithdrawalAmount", "authorizeWithdrawal"] { action(libraries, "monetization." + name) { [weak self] _ in self?.notHere() } }
        // "none": no refusal and nothing to go on with, which gives the button back.
        answering(libraries, "monetization.checkWithdrawal") { [weak self] _ in self?.notHere(); return [.string("none")] }
        action(libraries, "navigate.link") { [weak self] args in self?.admin.onOpenLink?(Self.text(args, 0)) }
    }

    private func open(transaction id: String) {
        guard let index = id.split(separator: ".").last.flatMap({ Int($0) }) else { return }
        if id.hasPrefix("stars.") {
            if starRows.indices.contains(index) { admin.onTransaction?(starRows[index]) }
            return
        }
        guard tonRows.indices.contains(index) else { return }
        let transaction = tonRows[index], words = words(transaction), nanos = transaction.int("cryptocurrency_amount") ?? 0
        let text = [(nanos < 0 ? "" : "+") + StarsFormat.decimal(nanos) + " GRAM", words.date > 0 ? StarsFormat.fullDate(words.date) : "", words.detail ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
        let link = transaction.object("type")?.object("state")?.string("url") ?? ""
        guard link.hasPrefix("https://") else { return admin.modals.info(title: words.title, text: text) }
        run { [self] in if await admin.confirm(words.title, text, ok: strings("Monetization.TransactionInfo.ViewInExplorer"), destructive: false) { admin.onOpenLink?(link) } }
    }
}

/// How earning works (monetization.promo.loom).
final class AdminEarningsAboutPage: AdminPage {
    init(_ admin: Admin, _ chat: Int64) { super.init(admin, chat, "monetization.promo", ["navigate"]) }
    override func install(into libraries: LoomLibraries) {
        action(libraries, "navigate.link") { [weak self] args in self?.admin.onOpenLink?(Self.text(args, 0)) }
    }
}

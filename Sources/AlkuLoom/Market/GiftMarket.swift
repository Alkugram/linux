import AlkuCore
import Foundation
import LoomLinux
import TDClient

/// Signing in to a market the way its mini app does, without opening it: Telegram makes the mini app's address, and the signed
/// data in it tells the market whose account this is. Only while prices are switched on (`MarketService.maySignIn`), and kept in
/// memory only.
final class MarketSignIn {
    struct Launch: Equatable { var data: String, origin: String? }

    private let account: Account, service: MarketService
    /// A sign-in lasts 20 minutes; one that failed is not repeated for 45 seconds.
    private var launches: [String: (value: Launch?, until: Date)] = [:]
    private var token: (value: String?, origin: String, until: Date)?

    init(account: Account, service: MarketService) { self.account = account; self.service = service }

    func forget() {
        launches = [:]
        token = nil
        service.signOut()
    }

    @MainActor private func launch(_ bot: String) async -> Launch? {
        if let known = launches[bot], known.until > service.now() { return known.value }
        var launch: Launch?
        if let chat = try? await account.client.request(TDObject("searchPublicChat", ["username": bot])), let user = chat.object("type")?.int("user_id"), service.maySignIn,
           let app = try? await account.client.request(TDObject("getMainWebApp", ["chat_id": 0, "bot_user_id": user, "start_parameter": "", "parameters": [
               "@type": "webAppOpenParameters", "application_name": "tdesktop", "mode": ["@type": "webAppOpenModeCompact"]] as [String: Any]])),
           let url = app.object("url")?.string("url") { launch = Self.read(url) }
        guard service.maySignIn else { return nil }
        launches[bot] = (launch, service.now() + (launch == nil ? MarketService.failurePause : 1200))
        return launch
    }

    /// `tgWebAppData` after the "#" of a mini app's address, and the page's origin.
    static func read(_ url: String) -> Launch? {
        let parts = url.split(separator: "#", maxSplits: 1).map(String.init)
        guard parts.count == 2, let page = URLComponents(string: parts[0]) else { return nil }
        var fragment = URLComponents()
        fragment.percentEncodedQuery = parts[1]
        guard let data = fragment.queryItems?.first(where: { $0.name == "tgWebAppData" })?.value, !data.isEmpty else { return nil }
        let port = page.port.map { ":\($0)" } ?? ""
        return Launch(data: data, origin: page.scheme.flatMap { scheme in page.host.map { "\(scheme)://\($0)\(port)" } })
    }

    private static func page(_ origin: String?) -> [String: String] { origin.map { ["Origin": $0, "Referer": $0 + "/"] } ?? [:] }

    /// Portals' headers; when Telegram gave no sign-in the questions carry nothing of the user.
    @MainActor func portals() async -> [String: String]? {
        guard service.maySignIn, let launch = await launch("portals") else { return nil }
        return ["Authorization": "tma " + launch.data].merging(Self.page(launch.origin)) { $1 }
    }

    /// MRKT's: it gives a token for the signed data and answers nobody without one.
    @MainActor func mrkt() async -> [String: String]? {
        guard service.maySignIn else { return nil }
        if let token, token.until > service.now() { return token.value.map { ["Authorization": $0].merging(Self.page(token.origin)) { $1 } } }
        guard let launch = await launch("mrkt"), let origin = launch.origin else { return nil }
        let answer = try? await service.ask(.mrkt, "/auth", headers: Self.page(origin), body: ["data": launch.data, "appId": NSNull()], for: .giftMarketPrices, signed: true, keep: 0)
        guard service.maySignIn else { return nil }
        let value = answer?.object?["token"] as? String
        token = (value, origin, service.now() + (value == nil ? MarketService.failurePause : 1200))
        return value.map { ["Authorization": $0].merging(Self.page(origin)) { $1 } }
    }
}

/// What Portals and MRKT ask for gifts like this one, what those sold for, and an estimate (AlkuGramGiftMarket). Only questions:
/// nothing is listed, bought or offered.
final class GiftMarket {
    struct Gift: Hashable { var collection: String, number: Int, model: String?, backdrop: String? }
    private struct Stopped: Error {}

    let service: MarketService, signIn: MarketSignIn
    private var achromatic: [String: Bool] = [:]

    init(account: Account, service: MarketService) {
        self.service = service
        signIn = MarketSignIn(account: account, service: service)
    }

    /// Nil when neither market knows the gift. `wanted` false: its window has closed, and the rest is not asked. Throws when
    /// Portals did not answer.
    @MainActor func info(_ gift: Gift, wanted: @escaping () -> Bool = { true }) async throws -> GiftMarketInfo? {
        let search = Search(self, gift, wanted)
        do { try await search.run() } catch is Stopped { return nil }
        if search.info.isEmpty, let failure = search.failure { throw failure }
        return search.info.isEmpty ? nil : search.info
    }

    /// One gift's questions, in order.
    private final class Search {
        let market: GiftMarket, gift: Gift, wanted: () -> Bool
        var info = GiftMarketInfo(), failure: Error?
        private var portals: [String: String]?, mrkt: [String: String]?
        private var service: MarketService { market.service }

        init(_ market: GiftMarket, _ gift: Gift, _ wanted: @escaping () -> Bool) { self.market = market; self.gift = gift; self.wanted = wanted }

        private func note(_ site: MarketService.Site, _ date: Date) {
            if !info.sources.contains(where: { $0.title == site.title }) { info.sources.append(site) }
            info.date = min(info.date ?? date, date)
        }

        @MainActor private func askPortals(_ path: String, _ query: [(String, String)], keep: TimeInterval = 120) async throws -> [String: Any]? {
            guard wanted() else { throw Stopped() }
            do {
                let answer = try await service.ask(.portals, path, query: query, headers: portals ?? [:], for: .giftMarketPrices, signed: portals != nil, keep: keep)
                note(.portals, answer.date)
                return answer.object
            } catch {
                failure = failure ?? error
                return nil
            }
        }

        @MainActor private func askMrkt(_ path: String, _ body: [String: Any]?, keep: TimeInterval = 600) async throws -> Any? {
            guard wanted() else { throw Stopped() }
            guard let mrkt, let answer = try? await service.ask(.mrkt, path, headers: mrkt, body: body, for: .giftMarketPrices, signed: true, keep: keep) else { return nil }
            note(.mrkt, answer.date)
            return answer.json
        }

        private struct Collection { var id: String, short: String, floor: Double? }

        @MainActor private func collection() async throws -> Collection? {
            let list = try await askPortals("/collections", [("limit", "500"), ("offset", "0")], keep: 600)?["collections"] as? [[String: Any]] ?? [], name = MarketFormat.plain(gift.collection)
            return list.lazy.compactMap { item in
                guard [item["name"], item["short_name"]].contains(where: { MarketFormat.plain($0 as? String ?? "") == name }), let id = item["id"] as? String else { return nil }
                return Collection(id: id, short: item["short_name"] as? String ?? "", floor: MarketFormat.positive(item["floor_price"]))
            }.first
        }

        /// The cheapest listings of a collection.
        @MainActor private func listings(_ collection: Collection, model: String? = nil, backdrop: String? = nil, number: Int? = nil, limit: Int = 1) async throws -> [(price: Double, number: Int?)] {
            var query: [(String, String)] = [("offset", "0"), ("limit", "\(limit)"), ("status", "listed"), ("sort_by", "price asc"), ("collection_ids", collection.id), ("exclude_bundled", "true"), ("premarket_status", "all")]
            if let model { query.append(("filter_by_models", model)) }
            if let backdrop { query.append(("filter_by_backdrops", backdrop)) }
            if let number { query.append(("external_collection_number", "\(number)")) }
            let found = try await askPortals("/nfts/search", query)?["results"] as? [[String: Any]] ?? []
            return found.compactMap { item in MarketFormat.positive(item["price"]).map { ($0, MarketFormat.whole(item["external_collection_number"])) } }
        }

        @MainActor func run() async throws {
            portals = await market.signIn.portals()
            let place = try await collection()
            info.collectionFloor = place?.floor
            info.portalsCollection = place?.id

            var floors: [String: Double] = [:], backdropAsk: Double?
            if let place {
                if let listed = try await listings(place, number: gift.number).first(where: { $0.number == nil || $0.number == gift.number }) { (info.listedPrice, info.listedMarket) = (listed.price, .portals) }
                let filters = try await askPortals("/collections/filters", [("short_names", place.short)], keep: 600)
                for item in ((filters?["collections"] as? [String: Any])?[place.short] as? [String: Any])?["models"] as? [[String: Any]] ?? [] {
                    if let name = item["name"] as? String, let floor = MarketFormat.positive(item["floor_price"]) { floors[MarketFormat.plain(name)] = floor }
                }
                if let model = gift.model {
                    info.modelFloor = floors[MarketFormat.plain(model)]
                    if info.modelFloor == nil { info.modelFloor = try await listings(place, model: model).first?.price }
                    if info.modelFloor != nil { info.modelFloorMarket = .portals }
                }
                // What is asked for others: a listed gift is not valued by its own price tag.
                if let backdrop = gift.backdrop {
                    let cheapest = try await listings(place, backdrop: backdrop, limit: 5)
                    info.backdropFloor = cheapest.first?.price
                    backdropAsk = cheapest.first { $0.number != gift.number }?.price
                }
            }

            mrkt = await market.signIn.mrkt()
            var there: String?
            if mrkt != nil {
                there = try await mrktCollection()
                if info.listedPrice == nil, let there, let price = try await mrktListing(there) { (info.listedPrice, info.listedMarket) = (price, .mrkt) }
            }

            var input = GiftValuation.Input(now: service.now().timeIntervalSince1970)
            let floor = place?.floor ?? 0, key = MarketFormat.plain(gift.backdrop ?? ""), black = key == "black" || key == "onyxblack"
            let premium = gift.backdrop != nil && (black || (floor > 0 && (backdropAsk ?? 0) / floor >= 1.3))
            @MainActor func combination() async throws {
                guard let place, let model = gift.model, let backdrop = gift.backdrop else { return }
                info.modelBackdropFloor = try await listings(place, model: model, backdrop: backdrop, limit: 5).first { $0.number != gift.number }?.price
            }
            if premium {
                input.backdropSales = try await sales(place, there, model: nil, backdrop: gift.backdrop)
                if gift.model != nil {
                    try await combination()
                    input.comboSales = try await sales(place, there, model: gift.model, backdrop: gift.backdrop)
                    if black, let place { input.monochrome = try await isAchromatic(place) }
                }
            } else if gift.model != nil {
                input.modelSales = try await sales(place, there, model: gift.model, backdrop: nil)
                if let backdropAsk, let floor = info.modelFloor, backdropAsk <= floor * 1.5 { try await combination() }
            }
            let shown = (premium ? input.backdropSales : input.modelSales).filter { input.now - $0.time <= 7 * 86400 }
            (info.salesMedian, info.salesCount, info.salesAreOfBackdrop) = (GiftValuation.median(shown.map(\.price)), shown.count, premium)

            // Portals' own floors for the estimate: its sales are compared with what it asks, not with MRKT.
            let portalsModel = info.modelFloor
            if let there { try await fillFromMrkt(there) }
            input.collectionFloor = floor > 0 ? floor : info.collectionFloor
            (input.modelFloor, input.backdrop, input.backdropAsk, input.comboAsk, input.modelFloors) = (portalsModel ?? info.modelFloor, gift.backdrop, backdropAsk, info.modelBackdropFloor, floors)
            info.valuation = GiftValuation(input)
            if info.estimate != nil || info.collectionFloor != nil, wanted(),
               let answer = try? await service.ask(.kucoin, "/market/orderbook/level1", query: [("symbol", "GRAM-USDT")], for: .giftMarketPrices, keep: 300),
               let rate = MarketFormat.positive((answer.object?["data"] as? [String: Any])?["price"]) {
                info.usdRate = rate
                note(.kucoin, answer.date)
            }
        }

        // MARK: Sales

        @MainActor private func sales(_ place: Collection?, _ there: String?, model: String?, backdrop: String?) async throws -> [GiftSale] {
            var all: [GiftSale] = []
            if let place {
                var query: [(String, String)] = [("offset", "0"), ("limit", "20"), ("action_types", "buy"), ("collection_ids", place.id)]
                if let model { query.append(("filter_by_models", model)) }
                if let backdrop { query.append(("filter_by_backdrops", backdrop)) }
                for action in try await askPortals("/market/actions/", query, keep: 300)?["actions"] as? [[String: Any]] ?? [] {
                    // A bundle's price is for several gifts.
                    guard action["type"] as? String == "purchase", !(action["bundle"] is [String: Any]), let nft = action["nft"] as? [String: Any], nft["collection_id"] as? String == place.id,
                          let price = MarketFormat.positive(action["amount"]), let time = MarketFormat.date(action["created_at"]) else { continue }
                    let traits = nft["attributes"] as? [[String: Any]] ?? []
                    func trait(_ type: String) -> String? { traits.first { $0["type"] as? String == type }?["value"] as? String }
                    all.append(GiftSale(price: price, time: time, number: MarketFormat.whole(nft["external_collection_number"]) ?? 0, model: trait("model"), backdrop: trait("backdrop")))
                }
            }
            if let there {
                let body: [String: Any] = ["count": 20, "cursor": "", "collectionNames": [there], "modelNames": model.map { [$0] } ?? [], "backdropNames": backdrop.map { [$0] } ?? [], "number": NSNull(),
                                           "type": ["Sale"], "minPrice": NSNull(), "maxPrice": NSNull(), "ordering": "Latest", "lowToHigh": false]
                for item in (try await askMrkt("/feed", body, keep: 300) as? [String: Any])?["items"] as? [[String: Any]] ?? [] {
                    guard (item["type"] as? String)?.lowercased() ?? "sale" == "sale", let gift = item["gift"] as? [String: Any], let price = MarketFormat.mrktTon(item["amount"]), let time = MarketFormat.date(item["date"]) else { continue }
                    if let name = (gift["collectionName"] ?? gift["collectionTitle"]) as? String, MarketFormat.plain(name) != MarketFormat.plain(there) { continue }
                    all.append(GiftSale(price: price, time: time, number: MarketFormat.whole(gift["number"]) ?? 0, model: gift["modelName"] as? String, backdrop: gift["backdropName"] as? String))
                }
            }
            return GiftSale.merged(all)
        }

        // MARK: MRKT

        private static func objects(_ json: Any?) -> [[String: Any]] {
            if let list = json as? [[String: Any]] { return list }
            return ["collections", "models", "backdrops", "gifts", "items"].lazy.compactMap { (json as? [String: Any])?[$0] as? [[String: Any]] }.first ?? []
        }
        private static func named(_ item: [String: Any], _ keys: [String], _ name: String?) -> Bool {
            guard let name else { return false }
            return keys.contains { (item[$0] as? String).map(MarketFormat.plain) == MarketFormat.plain(name) }
        }

        @MainActor private func mrktCollection() async throws -> String {
            guard let item = Self.objects(try await askMrkt("/gifts/collections", nil)).first(where: { Self.named($0, ["name", "title"], gift.collection) }) else { return gift.collection }
            info.collectionFloor = [info.collectionFloor, MarketFormat.mrktTon(item["floorPriceNanoTons"])].compactMap { $0 }.min()
            return item["name"] as? String ?? gift.collection
        }

        /// MRKT may refuse this one to anybody but its own page; the service then leaves it alone.
        @MainActor private func mrktListing(_ there: String) async throws -> Double? {
            let body: [String: Any] = ["count": 5, "cursor": "", "collectionNames": [there], "modelNames": [String](), "backdropNames": [String](), "symbolNames": [String](), "number": gift.number,
                                       "minPrice": NSNull(), "maxPrice": NSNull(), "ordering": "Price", "lowToHigh": true, "query": NSNull()]
            return Self.objects(try await askMrkt("/gifts/saling", body, keep: 120)).lazy.filter { MarketFormat.whole($0["number"]) == self.gift.number }.compactMap { MarketFormat.mrktTon($0["salePrice"] ?? $0["salePriceNanoTons"]) }.first
        }

        @MainActor private func fillFromMrkt(_ there: String) async throws {
            if gift.model != nil, let item = Self.objects(try await askMrkt("/gifts/models", ["collections": [there]])).first(where: { Self.named($0, ["modelName", "name"], gift.model) }),
               let floor = MarketFormat.mrktTon(item["floorPriceNanoTons"]), floor < info.modelFloor ?? .infinity { (info.modelFloor, info.modelFloorMarket) = (floor, .mrkt) }
            guard let item = Self.objects(try await askMrkt("/gifts/backdrops", ["collections": [there]])).first(where: { Self.named($0, ["backdropName", "name"], gift.backdrop) }) else { return }
            info.backdropFloor = [info.backdropFloor, MarketFormat.mrktTon(item["floorNanoTons"] ?? item["floorPriceNanoTons"])].compactMap { $0 }.min()
        }

        // MARK: Black, grey and white models

        /// Whether at least 70 % of the model's picture has almost no colour: such models sell higher on a black backdrop.
        @MainActor private func isAchromatic(_ place: Collection) async throws -> Bool {
            let model = MarketFormat.plain(gift.model ?? ""), key = place.short + "|" + model
            if let known = market.achromatic[key] { return known }
            guard wanted() else { throw Stopped() }
            guard !place.short.contains("/"), !place.short.contains(".."),
                  let answer = try? await service.ask(.portalsPictures, "/gifts/\(place.short)/models/png/\(model).png", headers: ["Accept": "image/png"], for: .giftMarketPrices, keep: 600) else { return false }
            let data = [UInt8](answer.data)
            let result = await Task.detached { GiftMarket.isAchromatic(data) }.value
            market.achromatic[key] = result
            return result
        }
    }

    static func isAchromatic(_ png: [UInt8]) -> Bool {
        guard let (pixels, width, height) = ImageCodec.decode(png).map({ ($0.bgra, $0.width, $0.height) }), width > 0, height > 0, pixels.count >= width * height * 4 else { return false }
        var solid = 0, grey = 0
        // 32 by 32 places are enough.
        for y in 0..<32 {
            for x in 0..<32 {
                let at = (y * height / 32 * width + x * width / 32) * 4, alpha = Double(pixels[at + 3])
                guard alpha >= 128 else { continue }
                let channels = (0..<3).map { Double(pixels[at + $0]) / alpha }
                solid += 1
                if channels.max()! - channels.min()! < 0.15 { grey += 1 }
            }
        }
        return solid >= 50 && Double(grey) / Double(solid) >= 0.7
    }
}

import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// Prices and owners from outside Telegram (docs/market.md). Shots of a real account ask nobody (`OutsideGate`); demo mode
/// asks invented markets on 127.0.0.1. `--market-log` prints what the demo's markets were asked,
/// `--market-nft` makes the gift LoomShuttle-2051 one whose owner is the NFT itself, `--market-number` gives Marina (2001) an
/// anonymous number, `--market-proxy` puts the demo's proxy in the way.
func installMarket(_ app: AppContext) {
    var addresses = MarketService.addresses
    if let demo = app.demo {
        guard let web = try? MarketStandIn.demo() else { return }
        addresses = MarketService.local(port: web.port)
        demoMarkets = web
        // Their mini apps, for the sign-in; after the bots' own scripts.
        app.after(0.1) { for (id, bot) in [(9101, "portals"), (9102, "mrkt")] {
            demo.server.on("searchPublicChat", when: { $0.string("username") == bot }) { _ in TDObject("chat", ["id": id, "title": bot, "type": ["@type": "chatTypePrivate", "user_id": id] as [String: Any]]) }
            demo.server.on("getMainWebApp", when: { $0.int("bot_user_id") == Int64(id) }) { _ in
                TDObject("mainWebApp", ["url": ["@type": "webAppUrl", "url": "https://\(bot).example/#tgWebAppData=demo%3D1", "require_same_origin": false] as [String: Any], "mode": ["@type": "webAppOpenModeCompact"] as [String: Any]])
            }
        } }
        if app.flag("--market-nft") {
            demo.server.on("getUpgradedGift", when: { $0.string("name") == "LoomShuttle-2051" }) { _ in TDObject(DemoMarket.hosted(3)) }
        }
        if app.flag("--market-number") {
            app.after(0.2) {
                guard var user = app.account.store.users[2001]?.raw.fields else { return }
                user["phone_number"] = "88804175353"
                demo.server.push(TDObject("updateUser", ["user": user]))
            }
        }
        if app.flag("--market-log") {
            var told = 0
            Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
                let seen = web.seen
                for request in seen[told...] { print("alkugram: market \(request.method) \(request.path) \(request.query.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&"))") }
                told = seen.count
            }
        }
    }
    let service = MarketService(account: app.account, settings: .shared, addresses: addresses)
    service.isProxyForLocal = app.demo == nil || app.flag("--market-proxy")
    let desk = MarketDesk(account: app.account, service: service)
    starsLibrary?.market = desk
    profile.market = desk
    desk.onProfile = { profile.refreshAlkuGram() }
    let settings = LocalSettings.shared, changed = settings.onChange
    settings.onChange = { key in
        changed?(key)
        desk.settingsChanged()
        if key == AlkuGramSwitch.showNumberOwnerWallet.key { profile.refreshAlkuGram() }
    }
}

private var demoMarkets: MarketStandIn?

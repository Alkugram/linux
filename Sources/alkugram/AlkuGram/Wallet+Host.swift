import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomUICore
import TDClient

/// The wallet to look at (docs/market.md, WalletLibrary) and the mini apps of Settings. After Stars and the market.
/// Only the user's own run asks TDLib about the wallet: `OutsideGate` is shut in shots of a real account and in checks.
/// Demo mode: `--wallet transactions|collectibles|assets|nftHistory` opens the page, `--wallet-page receive|staking|info`
/// a window over it, `--wallet-deal <id>` a transaction, `--wallet-nft <n>` an NFT, `--wallet-kind empty|creating` another
/// account, `--no-wallet` one that may not have a wallet, `--card-design <id>` a look of the card.
func installWallet(_ app: AppContext, pages: TabPagesLibrary, emoji: CustomEmoji, theme: AppTheme) {
    guard let stars = starsLibrary else { return }
    if let demo = app.demo, !app.flag("--no-wallet") { demo.installWallet(app.option("--wallet-kind").flatMap(DemoServer.WalletKind.init) ?? .full) }
    if let design = app.option("--card-design"), app.demo != nil { LocalSettings.shared.set("alkugram.cardDesign", design) }
    let art = WalletArt(emoji: emoji, gifts: stars.art, icons: theme.icons, scale: theme.scale)
    for prefix in WalletArt.prefixes { theme.generated[prefix] = { [weak art] in art?.image($0) } }
    let wallet = WalletLibrary(stars: stars, art: art)
    let isDemo = app.demo != nil
    wallet.gate = { isDemo || OutsideGate.isOpen }
    app.onTheme { _ in art.reset() }

    let bots = SideMenuBots(account: app.account, emoji: emoji)
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { update in raw?(update); wallet.apply(update); bots.apply(update) }
    let fields = pages.accountFields
    pages.accountFields = { fields().merging(wallet.settingsFields) { $1 }.merging(["bots": bots.rows]) { $1 } }
    wallet.onBalance = { pages.setNeedsUpdate() }
    bots.onChange = { pages.setNeedsUpdate() }
    let icon = settingsPaidIcon
    settingsPaidIcon = { [weak bots] in $0.hasPrefix("bot") ? bots?.icon($0, app.palette) : icon?($0) }
    let changed = LocalSettings.shared.onChange
    LocalSettings.shared.onChange = { key in
        changed?(key)
        if key == AlkuGramSwitch.hideWallet.key { pages.setNeedsUpdate() }
    }

    let open = pages.onSettingsOpen
    pages.onSettingsOpen = { id in
        if id == "wallet" { wallet.open(); return true }
        guard let bot = bots.bot(id) else { return open?(id) ?? false }
        guard bot.isAdded else {
            app.modals.toast(alkuL("Это мини-приложение ещё не включено в аккаунте. Откройте его первый раз в AlkuGram на другом устройстве.", "This mini app is not turned on for the account yet. Open it for the first time in AlkuGram on another device."))
            return true
        }
        linkOpener?.openWebApp?(WebAppRequest(bot: bot.id, chat: bot.id, url: "", title: bot.name, source: .sideMenu))
        return true
    }
    walletLibrary = wallet
    sideMenuBots = bots
    app.after(isDemo ? 0.1 : 3) { wallet.start() }

    guard let demo = app.demo else { return }
    // Two mini apps of the menu: @wallet, which is hidden at first, and another.
    app.after(0.1) {
        func user(_ id: Int64, _ name: String, _ username: String) {
            demo.server.push(TDObject("updateUser", ["user": ["@type": "user", "id": id, "first_name": name, "last_name": "", "type": ["@type": "userTypeBot"], "usernames": ["@type": "usernames", "active_usernames": [username], "editable_username": username, "collectible_usernames": [String]()] as [String: Any]] as [String: Any]]))
        }
        func bot(_ id: Int64, _ name: String, added: Bool) -> [String: Any] {
            ["@type": "attachmentMenuBot", "bot_user_id": id, "is_added": added, "show_in_attachment_menu": false, "show_in_side_menu": true, "show_disclaimer_in_side_menu": false, "name": name]
        }
        user(9201, "Wallet", "wallet"); user(9202, "Loom Pro", "loom_pro_demo")
        demo.server.push(TDObject("updateAttachmentMenuBots", ["bots": [bot(9201, "Wallet", added: true), bot(9202, "Loom Pro", added: false)]]))
    }
    let tab = app.option("--wallet")
    let page = app.option("--wallet-page"), deal = app.option("--wallet-deal"), nft = app.option("--wallet-nft").flatMap(Int.init)
    guard tab != nil || page != nil || deal != nil || nft != nil else { return }
    app.after(1) { wallet.open(tab: nft != nil ? "collectibles" : tab ?? "transactions") }
    if page != nil || deal != nil || nft != nil { app.after(2.5) { wallet.show(page: page, deal: deal, nft: nft) } }
}

var walletLibrary: WalletLibrary?
private var sideMenuBots: SideMenuBots?

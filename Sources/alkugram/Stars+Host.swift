import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Stars, gifts and Premium, to look at (branch mac7-stars). Nothing here spends or changes anything: StarsLibrary.
/// For shots and checks: `--stars stars|ton` opens the page, `--star-deal <number>` the window of that transaction,
/// `--star-plan <number>` of that subscription; `--profile-gift <number>` a gift of the profile open at its Gifts tab;
/// `--collectible <name>` one by its link's name; `--collectible-username <name>` a bought username's window; `--gift-catalogue <me|user id>`, `--gift-code <code>`, `--affiliate`, `--premium-page`, `--premium-feature <id>`.
func installStars(_ app: AppContext, clicks: HistoryClicks, pages: TabPagesLibrary, profile: ProfileLibrary, column: ProfileColumnView, profileLibraries: LoomLibraries, emoji: CustomEmoji, theme: AppTheme) {
    app.demo?.installStars()
    // The demo's gift messages are made before its stickers are.
    if let demo = app.demo { app.after(0.2) { demo.fillGifts(app.account.history.messages(3001)) } }
    let art = GiftArt(emoji: emoji, icons: theme.icons, scale: theme.scale)
    art.addIcons(app.strings)
    let stars = StarsLibrary(account: app.account, strings: app.strings, modals: app.modals, avatars: app.avatars, emoji: emoji, art: art, palette: { app.palette })
    stars.openChat = { app.modals.closeAll(); app.openChat($0) }
    stars.openURL = { openLink($0) }
    stars.share = { app.actions.shareLink($0) }
    stars.openMessage = { app.modals.closeAll(); searchHost?.openMessage($0, $1) }
    stars.openAffiliate = { if let me = app.account.store.myId { adminHost?.affiliates(me) } }
    stars.copy = { app.actions.copy($0) }
    // The emoji beside a gift's message, over their button.
    stars.pickEmoji = { view, id, insert in
        guard let element = view.element(id: id) else { return }
        emojiPopover?.open(over: app.shell.convert(view.convert(view.absoluteFrame(element), to: nil), from: nil)) { insert($0, $1); LoomTransaction.flush() }
    }
    theme.generated["giftPreviewEmojiIcon"] = { _ in theme.icons.image("icon.customEmojiSmall") }
    emoji.marks = { [weak art] in art?.mark($0, side: $1, tint: $2) }
    for prefix in GiftArt.prefixes { theme.generated[prefix] = { [weak art] in art?.image($0) } }
    theme.generated["starPhoto"] = { [weak stars] in stars?.photoImage($0) }
    theme.generated["starTxPeer"] = { [weak stars] name in stars?.peerImageName(name).flatMap { app.avatars.image($0) } }
    let media = theme.generated["media"]
    theme.generated["media"] = { [weak stars] name in stars?.mediaImage(name) ?? media?(name) }
    settingsPaidIcon = { [weak art] in art?.settingsIcon($0, monochrome: app.palette.isMonochrome) }
    app.onTheme { _ in art.reset() }
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { update in raw?(update); stars.apply(update) }
    let photos = app.avatars.onChange
    app.avatars.onChange = { photos?(); stars.setNeedsUpdate() }

    // Settings: the Premium, Stars, TON and Send a Gift rows.
    let fields = pages.accountFields
    pages.accountFields = { fields().merging(stars.settingsFields) { $1 } }
    stars.onBalance = { pages.setNeedsUpdate() }
    let open = pages.onSettingsOpen
    pages.onSettingsOpen = { id in
        switch id {
        case "stars": stars.openPage()
        case "ton": stars.openPage(ton: true)
        case "premium": stars.openPremium()
        case "gift", "giftMarket": stars.act { $0.sendGift() }
        default: return open?(id) ?? false
        }
        return true
    }
    app.after(app.demo == nil ? 3 : 0.1) { stars.start() }

    // A gift's card in a chat.
    app.history.gifts = stars
    stars.onArt = { app.history.setNeedsUpdate() }
    let click = clicks.onClick
    clicks.onClick = { target, row in
        guard target.hasPrefix("gift:"), let message = target.split(separator: ":").last.flatMap({ Int64($0) }), let chat = app.history.chatId,
              let raw = app.account.history.messages(chat).first(where: { $0.id == message }) else { click?(target, row); return }
        stars.openGift(message: raw)
    }

    // The profile's Gifts tab.
    let gifts = ProfileGifts(stars: stars, owner: { profile.userId ?? profile.mediaChatId }, width: { profile.cardWidth })
    gifts.colors = { profile.palette() }
    gifts.install(profileLibraries)
    profile.onGifts = { gifts.show() }
    profile.onCollectible = { [weak stars] in stars?.openUsername($0, owner: $1, otherwise: $2) }
    profile.onCollectibleNumber = { [weak stars] in stars?.openNumber($0, owner: $1, otherwise: $2) }
    if let name = app.option("--collectible-username") { app.after(1) { stars.openUsername(name, owner: profile.userId ?? app.account.store.myId ?? 0) {} } }
    profile.onGiftsMenu = {
        let corner = app.shell.convert(CGPoint(x: column.strip.bounds.width - 22, y: 36), from: column.strip)
        app.showMenu(gifts.menu, at: corner) { gifts.pick($0) }
    }
    profileMedia = { [weak stars] in stars?.layer($0.style.image) ?? emoji.hostedLayer($0) }

    starsLibrary = stars
    reloadProfileGifts = { [weak gifts] in gifts?.reload() }
    profileGifts = gifts
    linkOpener?.openPaid = { page in
        switch page {
        case .premium: stars.openPremium()
        case .business: stars.openPremium(business: true)
        case .stars: stars.openPage(ton: false)
        case .grams: stars.openPage(ton: true)
        case .sendGift: stars.act { $0.sendGift() }
        case .gift(let name): stars.openCollectible(name: name)
        case .giftCode(let code): stars.openGiftCode(code)
        case .invoice, .buyStars, .giftPremium: stars.notHere() // Payments+Host.swift takes these
        }
    }
    if let code = app.option("--gift-code") { app.after(1) { stars.openGiftCode(code) } }
    if app.flag("--affiliate") { app.after(2) { stars.openAffiliate?() } }
    if app.flag("--premium-page") { app.after(1) { stars.openPremium() } }
    if let id = app.option("--premium-feature") { app.after(1.5) { stars.openFeature(id) } }
    if let peer = app.option("--gift-catalogue") { app.after(1) { stars.openCatalogue(for: Int64(peer)) } }
    app.after(0) { DemoStickers.answerFiles() }
    if let name = app.option("--collectible") { app.after(1) { stars.openCollectible(name: name) } }
    if let page = app.option("--stars") { app.after(1) { stars.openPage(ton: page == "ton") } }
    for (name, body) in [("--star-deal", { stars.openDeal($0) }), ("--star-plan", { stars.openPlan($0) })] as [(String, (Int) -> Void)] {
        if let index = app.option(name).flatMap(Int.init) { app.after(2.5) { body(index) } }
    }
    if let index = app.option("--profile-gift").flatMap(Int.init) {
        func open(_ tries: Int) {
            if gifts.open(index) { return }
            if tries == 0 { print("alkugram: no gift \(index) in the profile"); return }
            app.after(0.5) { open(tries - 1) }
        }
        app.after(2.5) { open(20) }
    }
}

/// The Premium page, for the places that need Premium.
func openPremiumPage() { starsLibrary?.openPremium(); LoomTransaction.flush() }

var starsLibrary: StarsLibrary?
var reloadProfileGifts: () -> Void = {}
private var profileGifts: ProfileGifts?
/// The pictures the profile's pages play: gifts and their givers.
var profileMedia: ((Element) -> LoomHostedLayer?)?
/// Settings' icons that are drawn (Premium's star, the gift): GiftArt.
var settingsPaidIcon: ((String) -> LoomCGImage?)?

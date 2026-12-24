import AlkuCore
import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// Telegram's sponsored messages: under a channel's last post and above a bot's chat.
///   --ads                   invents some (demo mode only): in the demo channel, and above a bot's chat
///   --click-ad <what>       clicks a place of the channel's advertisement: open, media, about, more, hide
///   --ad-menu <id>[,…]      picks in the menu that opened
/// In the search's results and over a channel's video too (SponsoredPlaces.swift); in demo mode:
///   --ads --search linux    a paid chat over the global results
///   --ads --chat 4001 --viewer 40900   two over a video, the first after a second (with ALKUGRAM_DEMO_MEDIA)
func installSponsored(_ app: AppContext) {
    let ads = SponsoredMessages(account: app.account, strings: app.strings)
    // A shot of a real account only looks: it shows no advertisements, as it could not report them seen.
    ads.isOn = app.demo != nil || app.account.client.tellsOthers
    ads.isHidden = { AlkuGramSwitch.hideAds.isOn }
    ads.isPremium = { app.account.store.myId.flatMap { app.account.store.users[$0]?.isPremium } ?? false }
    let panels = app.pane.panels
    panels.ad = { app.history.thread == nil ? app.history.chatId.flatMap(ads.bar) : nil }
    app.history.sponsored = { chat, posts, atEnd in ads.rows(chat, posts: posts, atEnd: atEnd) }

    // Reported once the whole of it is on screen, in a window the user looks at.
    func check() {
        guard reading.isWatching(), app.history.thread == nil, let chat = app.history.chatId else { return }
        if let bar = ads.bar(chat) { ads.viewed(chat, bar.id) }
        guard !app.history.adRows.isEmpty, let scroll = historyView.firstScroll() else { return }
        for (key, id) in app.history.adRows {
            guard let element = historyView.element(id: "m\(key)"), let bubble = app.history.bubbleFrame(row: key) else { continue }
            let row = historyView.rect(of: element), top = row.minY + bubble.minY, bottom = row.minY + bubble.maxY
            // The button need not be on screen.
            if top >= app.history.topInset - 1, bottom - 39 <= scroll.frame.height - app.history.bottomInset + 1 { ads.viewed(chat, id) }
        }
    }
    var waiting = false
    func checkSoon() {
        guard !waiting else { return }
        waiting = true
        app.after(0.3) { waiting = false; check() }
    }
    ads.onChange = { chat in
        guard chat == app.history.chatId else { return }
        app.history.setNeedsUpdate()
        app.pane.update(); app.pane.onLayout?()
        checkSoon()
    }
    let published = app.history.onPublished
    app.history.onPublished = { published?(); checkSoon() }
    let scrolled = historyView.onScroll
    historyView.onScroll = { element in scrolled?(element); checkSoon() }
    NotificationCenter.default.addObserver(forName: LoomWindow.didBecomeKeyNotification, object: app.window, queue: nil) { _ in checkSoon() }
    // Each time a chat opens.
    let load = panels.loadPinned
    panels.loadPinned = { load?(); if let chat = app.pane.chatId { ads.open(chat) } }

    func open(_ ad: SponsoredAd, media: Bool) {
        ads.clicked(ad, media: media)
        open(ad.url)
    }
    func open(_ url: String) {
        guard LinkAction.isTelegram(url) || app.demo != nil && url.isEmpty else {
            // "Open Link?" with the whole address: the advertiser's page is not Telegram's.
            Task { @MainActor in
                if await app.modals.confirm(title: app.strings("InApp.Links.OpenLinkTitle", fallback: "Open Link?"), text: url,
                                            ok: app.strings("InApp.Links.OpenLink", fallback: "Open Link")) { openLink(url) }
            }
            return
        }
        openLink(url)
    }
    func about() {
        app.modals.open("monetization.fragment_ads_info", libraries: ["monetization", "navigate"], implement: { libraries in
            libraries.implement("monetization.adInfoRuns") { args in SponsoredMessages.runs(args.first?.asString ?? "") }
            libraries.implementAction("navigate.link") { args, call in if let url = args.first?.asString { openLink(url) }; call.reply() }
        }) { _ in }
    }
    func hide() {
        app.modals.toast(ads.hide() ? app.strings("Chat.DisableAd.Tooltip", fallback: "You will no longer see ads from Telegram.")
            : app.strings("ChatSettings.Actions.PremiumRequiredToHideAds", fallback: "Hiding ads needs Telegram Premium."))
    }
    func report(_ ad: SponsoredAd) { report("", { await ads.report(ad, option: $0) }, gone: { ads.remove(ad.chatId, ad.id) }) }
    func report(_ option: String, _ ask: @escaping @MainActor (String) async -> SponsoredMessages.ReportStep, gone: @escaping () -> Void) {
        Task { @MainActor in
            switch await ask(option) {
            case let .options(title, options):
                app.actions.modal.report(title: app.strings("ChatMessage.Sponsored.Report", fallback: "Report Ad"), heading: title, rows: options.map { ($0.id, $0.text) },
                                         pick: { report($0, ask, gone: gone) }, send: { _ in })
                return
            case .done:
                gone()
                app.modals.toast(app.strings("ChatMessage.Sponsored.Report.Success", fallback: "Telegram moderators will review your report. Thank you."))
            case .hidden:
                gone()
                app.modals.toast(app.strings("Chat.DisableAd.Tooltip", fallback: "You will no longer see ads from Telegram."))
            case .premium: openPremiumPage()
            case .failed: app.modals.toast(app.strings("ChatMessage.Sponsored.Report.Aready", fallback: "This Ad is already reported"))
            }
            app.actions.modal.close()
        }
    }
    func menu(_ ad: SponsoredAd, at point: CGPoint) {
        let text = { (item: MenuItem) in item.key.isEmpty ? item.fallback : app.strings(item.key, fallback: item.fallback) }
        app.menu.open(ads.menuItems(ad), at: point, in: app.shell.bounds.size, title: text, submenu: { item in
            guard item.id == "advertiser" else { return nil }
            let lines = [ad.sponsor, ad.info].filter { !$0.isEmpty }
            return MenuSubmenu(items: lines.enumerated().map { MenuItem("copy.\($0.offset)", "", $0.element) }, title: text) { id in
                if let index = Int(id.dropFirst(5)), lines.indices.contains(index) { app.actions.copy(lines[index]) }
            }
        }) { id in
            switch id {
            case "about": about()
            case "report": report(ad)
            case "hide": hide()
            case "what":
                let link = app.strings("Chat.Message.Ad.Url", fallback: "https://ads.telegram.org")
                app.modals.info(title: app.strings("Chat.Message.Sponsored.What", fallback: "What are sponsored messages?"),
                                text: app.strings("Chat.Message.Ad.Text", fallback: "Sponsored messages on Telegram are based solely on the topic of the channel. [url]").replacingOccurrences(of: "[url]", with: link))
            default: break
            }
        }
        LoomTransaction.flush()
    }

    app.history.onAd = { what, chat, id, row in
        guard let ad = ads.ad(chat, id) else { return }
        switch what {
        case "open", "media": open(ad, media: what == "media")
        case "about": about()
        case "hide": hide()
        default:
            // Under the ⋯, or where the row was right-clicked.
            var point = CGPoint(x: app.shell.bounds.midX, y: app.shell.bounds.midY)
            if let event = historyView.menuEvent, what == "menu" { point = app.shell.convert(event.locationInWindow, from: nil) }
            else if let element = historyView.element(id: "m\(row)"), let hit = app.history.hits(row: row).first(where: { $0.target.hasPrefix("ad:more") }) {
                let place = historyView.convert(historyView.rect(of: element), to: app.shell)
                point = CGPoint(x: place.minX + hit.rect.minX, y: place.minY + hit.rect.maxY)
            }
            menu(ad, at: point)
        }
    }
    panels.onAd = { what in
        guard let chat = app.history.chatId, let ad = ads.bar(chat) else { return }
        switch what {
        case "ad": open(ad, media: false)
        case "adDismiss": hide()
        default:
            let place = headerView.element(id: "ad.what").map { headerView.convert(headerView.rect(of: $0), to: app.shell) } ?? .zero
            menu(ad, at: CGPoint(x: place.minX, y: place.maxY + 4))
        }
    }

    let text = { (item: MenuItem) in item.key.isEmpty ? item.fallback : app.strings(item.key, fallback: item.fallback) }

    // Among the search's results: told once each time it is found and seen whole.
    chatSearch.sponsored = { await ads.chats($0) }
    var told: Set<Int64> = []
    func checkSearch() {
        guard chatSearch.isActive, !chatSearch.ads.isEmpty else { told = []; return }
        guard reading.isWatching() else { return }
        for ad in chatSearch.ads where !told.contains(ad.id) {
            guard let row = searchView.element(id: ChatListLibrary.key(ad.chatId)), searchView.bounds.contains(searchView.rect(of: row)) else { continue }
            told.insert(ad.id)
            ads.viewed(ad)
        }
    }
    let results = chatSearch.onRows
    chatSearch.onRows = { rows in results?(rows); app.after(0.3) { checkSearch() } }
    let moved = searchView.onScroll
    searchView.onScroll = { element in moved?(element); checkSearch() }
    searchHost?.onAdOpened = { ads.opened($0) }
    searchHost?.onAdMenu = { ad in
        // Under the "Ad" mark at the row's end.
        var point = CGPoint(x: 200, y: 200)
        if let row = searchView.element(id: ChatListLibrary.key(ad.chatId)) {
            let r = searchView.convert(searchView.rect(of: row), to: app.shell)
            point = CGPoint(x: r.maxX - 60, y: r.midY + 12)
        }
        app.menu.open(SponsoredMessages.searchMenu(), at: point, in: app.shell.bounds.size, title: text) { id in
            switch id {
            case "about": about()
            case "report": report("", { await ads.report(ad, option: $0) }, gone: { chatSearch.removeAd(ad.chatId) })
            default: if ads.isPremium() { hide(); chatSearch.removeAd(nil) } else { openPremiumPage() }
            }
        }
        LoomTransaction.flush()
    }

    // Over a channel's video in the media viewer; what an advertisement opens is behind the viewer, so that closes.
    let over = VideoAds(ads)
    viewer.ads = over
    let overMenu = MenuOverlay()
    overMenu.native = viewerMenus
    over.isMenuOpen = { overMenu.isOpen }
    over.onOpen = { ad in viewer.close(); open(ad.url) }
    over.onAbout = { viewer.close(); about() }
    over.onReport = { ad in viewer.close(); report("", { await ads.report(ad, option: $0) }, gone: {}) }
    over.onCopy = { app.actions.copy($0) }
    over.onPremium = { viewer.close(); openPremiumPage() }
    over.onMenu = { items, ad in
        var place = CGPoint(x: app.shell.bounds.midX, y: app.shell.bounds.midY)
        if let pill = viewerVideoPanel.element(id: "adPill") {
            let r = viewerVideoPanel.convert(viewerVideoPanel.rect(of: pill), to: app.shell)
            place = CGPoint(x: r.minX, y: r.maxY + 4)
        }
        guard !inWindowMenus else { viewer.close(); about(); return } // no popups to lie over the viewer
        over.pause(true)
        overMenu.open(items, at: place, in: app.shell.bounds.size, title: text, submenu: { item in
            guard item.id == "advertiser" else { return nil }
            let lines = [ad.sponsor, ad.info].filter { !$0.isEmpty }
            return MenuSubmenu(items: lines.enumerated().map { MenuItem("copy.\($0.offset)", "", $0.element) }, title: text) { id in
                if let index = Int(id.dropFirst(5)), lines.indices.contains(index) { app.actions.copy(lines[index]) }
            }
        }) { id in _ = viewerVideoPanel.handle("adMenuPick", [.string(id)]) }
        LoomTransaction.flush()
    }

    guard let demo = app.demo, app.flag("--ads") else { return }
    LocalSettings.shared.set(AlkuGramSwitch.hideAds.key, false)
    demo.installAds()
    demo.installPaidPlaces(app.account)
    if let kind = app.option("--click-ad") {
        app.after(3) {
            for key in app.history.adRows.keys.sorted() {
                guard let hit = app.history.hits(row: key).first(where: { $0.target.hasPrefix("ad:\(kind)") }), let element = historyView.element(id: "m\(key)") else { continue }
                let row = historyView.rect(of: element)
                let found = historyClicks.hit(in: historyView, at: CGPoint(x: row.minX + hit.rect.midX, y: row.minY + hit.rect.midY))
                print("alkugram: --click-ad hits \(found?.target ?? "nothing")")
                if let found { historyClicks.onClick?(found.target, key) }
                return
            }
            print("alkugram: --click-ad: no \(kind)")
        }
    }
    if let picks = app.option("--ad-menu") {
        for (index, id) in picks.split(separator: ",").enumerated() { app.after(4 + Double(index)) { app.menu.pick(String(id)) } }
    }
}

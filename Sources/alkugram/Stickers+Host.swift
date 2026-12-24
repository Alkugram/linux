import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomLinuxGtk
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// Stickers, custom emoji and GIFs in the window: the panel's clicks and menus, the sticker set window, the settings
/// pages, and links to sets. Command line (demo mode only, except the first two, which read):
///   --sticker-set <name|id>[,…]   opens a set's window
///   --sticker-settings featured|archived|customEmoji|quick   opens that page of Settings → Stickers and Emoji
///   --set-do <event[:value]>      sends an event to the set's window: primary, rightButton, packAction:remove, …
///   --panel-do <page> <event>     sends an event to a page of the panel, --panel-menu <n> <id>: the menu of its n-th cell, one item picked
///   --panel-query <text>          types into the open panel page's search field
func installStickers(_ app: AppContext) {
    let host = StickersHost(app)
    stickersHost = host
    host.install()
    host.demo()
}
private(set) var stickersHost: StickersHost?

/// Opens a sticker set's or emoji pack's window by the name in its link (t.me/addstickers/…, t.me/addemoji/…).
func openStickerSet(name: String) { stickersHost?.window.open([.name(name)]) }
/// The same by its id, or for several sets at once.
func openStickerSet(id: Int64) { stickersHost?.window.open([.id(id)]) }
func openStickerSets(_ sources: [StickerSetWindow.Source]) { stickersHost?.window.open(sources) }

final class StickersHost {
    let app: AppContext
    let window: StickerSetWindow
    let page: StickerSettings
    let ui = entertainmentUI
    /// Telegram's emoji reactions in its order (updateActiveEmojiReactions), for the quick reaction.
    var activeReactions: [String] = []

    init(_ app: AppContext) {
        self.app = app
        window = StickerSetWindow(sets: entertainment.sets, modals: app.modals, strings: app.strings) { entertainment.isPremium }
        page = StickerSettings(sets: entertainment.sets, settings: .shared)
    }

    func install() {
        let app = app, window = window, page = page
        StickerLayer.deviceScale = scale
        entertainment.icon = { [icons = appTheme.icons] in icons.image($0) }
        entertainment.avatar = { [avatars = app.avatars] in avatars.name(for: $0, size: 30) }
        entertainment.copy = { TextClipboard.copy($0) }
        entertainment.sets.onError = { app.modals.toast($0) }
        entertainment.onNotice = { title, text in app.modals.toast(text, title: title) }
        entertainment.onPremium = { openPremiumPage() }
        entertainment.onOpenSet = { openStickerSet(id: $0) }
        entertainment.onSendSticker = { [weak self] sticker, way in self?.send(Account.stickerContent(sticker), way, reorders: true) }
        entertainment.onSendGif = { [weak self] gif, way in self?.send(Account.animationContent(gif), way) }
        entertainment.onCaptionGif = { [weak self] gif, sent in self?.caption(gif, sent) }
        entertainment.onSaveGif = { [weak self] in self?.save($0) }

        // The pages' menus, notices and alerts; a menu opens at the click that asked for it.
        app.modals.connect(ui)
        // "Subscribe to … [Learn More]()": the Mac's notice has the link in its text, here it is the button.
        let alert = ui.onAlert
        ui.onAlert = { title, text, options, buttons, done in
            guard let link = text.range(of: #"\s*\[[^\]]*\]\([^)]*\)"#, options: .regularExpression) else { alert?(title, text, options, buttons, done); return }
            var buttons = buttons
            let label = text[link].drop { $0 != "[" }.dropFirst().prefix { $0 != "]" }
            if let index = buttons.firstIndex(where: { $0.id == "ok" }), !label.isEmpty { buttons[index].title = String(label) }
            alert?(title, text.replacingCharacters(in: link, with: ""), options, buttons, done)
        }
        ui.onMenu = { items, pick in
            let event = (Array(entertainmentPages.values) + (emojiPopover.map { [$0.page] } ?? [])).compactMap(\.menuEvent).max { $0.timestamp < $1.timestamp }
            app.showMenu(items, at: event.map { app.shell.convert($0.locationInWindow, from: nil) }) { if let index = Int($0) { pick(index) } }
        }

        window.canSend = { app.pane.chatId != nil && entertainment.canSend }
        window.send = { [weak self] sticker, way in self?.send(Account.stickerContent(sticker), way, reorders: true) }
        // The panel and the set's window have already refused what needs Premium (animatedTap, StickerSetWindow).
        entertainment.onCustomEmoji = { [pane = app.pane] id, alt in
            if emojiPopover?.takes(id, alt) == true { return }
            if pane.canWrite { pane.field.insert(customEmoji: id, alt: alt) }
            LoomTransaction.flush()
        }
        window.insertEmoji = { entertainment.onCustomEmoji?($0, $1) }
        window.openStickersBot = { openUsername("stickers") }
        window.premium = { _ in openPremiumPage() }
        window.share = { links in
            app.after(0) {
                var request = PeerPickerRequest(title: app.strings("Modal.Share", fallback: "Share"), ok: app.strings("Modal.Share", fallback: "Share"), limit: 0)
                request.canPost = true
                for chat in await app.pickers.pick(request) ?? [] { app.account.sendText(links, to: chat) }
            }
        }

        linkOpener?.openStickers = { name, _ in openStickerSet(name: name) }

        page.openSet = { window.open([$0]) }
        page.push = { app.pushSettingsPage($0, "", [:]) }
        page.openStickersBot = { openUsername("stickers") }
        page.pickQuick = { [weak self] in self?.pickQuick($0) }
        page.install(into: settingsLibraries)

        let raw = app.account.onRawUpdate
        app.account.onRawUpdate = { [weak self] update in
            raw?(update)
            if update.type == "updateActiveEmojiReactions" { self?.activeReactions = update.fields["emojis"] as? [String] ?? [] }
            page.update(update)
        }
        app.onAccountChange { entertainment.accountChanged($0) }

        // A click on a sticker in the chat opens its set.
        let click = historyClicks.onClick
        historyClicks.onClick = { target, row in
            let ids = target.split(separator: ":").dropFirst().compactMap { Int64($0) }
            if target.hasPrefix("stickerset:"), ids.count == 2,
               let message = app.account.history.messages(ids[0]).first(where: { $0.id == ids[1] }), let sticker = message.content?.object("sticker"), let set = sticker.int("set_id"), set != 0 {
                if app.history.effects?.tapSticker(message) == true { return }
                return openStickerSet(id: set)
            }
            click?(target, row)
        }
    }

    // MARK: - Sending

    func send(_ content: [String: Any], _ way: Entertainment.SendWay, reorders: Bool = false) {
        let pane = app.pane
        func go(_ schedule: SendOptions.Schedule?) {
            pane.send([[content]]) { options in
                if way.silent { options.silent = true }
                if let schedule { options.schedule = schedule }
                options.reordersSets = reorders && LocalSettings.shared.bool("stickers.dynamicOrder")
            }
            LoomTransaction.flush()
        }
        if way.scheduled { pane.askSchedule(go) } else { app.window.pressed.map { app.launchMedia?(app.shell.convert($0, from: nil)) }; go(nil) }
    }

    private func caption(_ gif: TDObject, _ sent: @escaping () -> Void) {
        let place = app.pane.destination
        app.after(0) { [app, weak self] in
            guard let text = await app.modals.input(title: app.strings("Gif.Keyboard.AddCaption", fallback: "Add Caption"), limit: 1024), app.pane.destination == place else { return }
            var content = Account.animationContent(gif)
            if !text.isEmpty { content["caption"] = ["@type": "formattedText", "text": text] as [String: Any] }
            self?.send(content, .init())
            sent()
        }
    }

    /// Downloads a GIF and copies it to where the user says.
    private func save(_ gif: TDObject) {
        let name = gif.string("file_name").flatMap { $0.isEmpty ? nil : $0 } ?? "gif.mp4", modals = app.modals
        FileChooser.save(title: app.strings("Chat.Context.SaveMedia", fallback: "Save As…"), name: name) { [app] target in
            guard let target else { return }
            app.account.client.send(TDObject("downloadFile", ["file_id": gif.object("animation")?.int("id") ?? 0, "priority": 16, "offset": 0, "limit": 0, "synchronous": true])) { file in
                guard let path = file.object("local")?.string("path"), !path.isEmpty else { return modals.toast(file.string("message") ?? "The GIF was not saved.") }
                do {
                    // The file dialog has already asked about replacing.
                    if FileManager.default.fileExists(atPath: target) { try FileManager.default.removeItem(atPath: target) }
                    try FileManager.default.copyItem(atPath: path, toPath: target)
                } catch { modals.toast(error.localizedDescription) }
            }
        }
    }

    // MARK: - Quick reaction

    private func pickQuick(_ done: @escaping (String) -> Void) {
        let emojis = activeReactions.isEmpty ? ["❤️", "👍", "👎", "🔥", "🥰", "👏", "😁", "🤔", "🤯", "😱", "🎉", "🤩", "🙏", "👌"] : activeReactions
        let reactions = MessageReactions(top: Array(emojis.prefix(16)), rest: Array(emojis.dropFirst(16)), chosen: page.quick.isEmpty ? [] : [page.quick], allowsCustom: true)
        // Under the row's icon, at the page's right.
        let place = settingsDetail.top.flatMap { view -> CGRect? in
            guard let icon = view.element(id: "quickReactionIcon") else { return nil }
            return view.convert(view.rect(of: icon), to: app.shell)
        } ?? CGRect(x: app.shell.bounds.midX, y: app.shell.bounds.midY, width: 25, height: 25)
        LiveRestyle.apply(appTheme.loomTheme, to: reactionPickerView)
        reactionPicker.open(reactions, over: CGRect(x: place.maxX - ReactionPicker.size.width, y: place.maxY + 95, width: 0, height: 0), visible: [], in: app.shell.bounds.size) { key, _ in done(key) }
        LoomTransaction.flush()
    }

    // MARK: - Checks

    func demo() {
        func list(_ name: String) -> [String] { (app.option(name) ?? "").split(separator: ",").map(String.init) }
        let sets = list("--sticker-set")
        if !sets.isEmpty { app.after(1) { openStickerSets(sets.map { Int64($0).map { .id($0) } ?? .name($0) }) } }
        if let name = app.option("--sticker-settings") {
            app.after(0.8) { [app, page] in
                app.openSettings("stickers")
                if name == "quick" { app.after(0.8) { page.pickQuick { page.setQuick($0) } } } else if name != "main" { app.after(0.6) { page.push("stickers." + name) } }
            }
        }
        guard app.demo != nil else { return }
        page.update(TDObject("updateDefaultReactionType", ["reaction_type": ["@type": "reactionTypeEmoji", "emoji": "❤"]]))
        let events = list("--set-do")
        if !events.isEmpty {
            app.after(1.5) { [app] in
                for item in events {
                    for _ in 0..<100 where app.modals.top == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    let parts = item.split(separator: ":", maxSplits: 1).map(String.init)
                    print("alkugram: set window: \(item): \(app.modals.top?.view.handle(parts[0], parts.dropFirst().map { .string($0) }) == true ? "done" : "no such event")")
                    LoomTransaction.flush()
                }
            }
        }
        let pageName = panelAtStart == "gif" ? "gifs" : panelAtStart ?? "stickers"
        if let query = app.option("--panel-query") {
            app.after(2.5) {
                entertainmentPages[pageName]?.runtime.set("query", .string(query))
                _ = entertainmentPages[pageName]?.handle("queryChanged", [.string(query)])
            }
        }
        // --panel-menu "<section>/<n>/<item>", e.g. recent/0/favorite, gif/0/save
        for (index, item) in list("--panel-menu").enumerated() {
            app.after(5 + Double(index)) {
                let parts = item.split(separator: "/").map(String.init)
                guard parts.count == 3, let page = entertainmentPages[pageName], let n = Int(parts[1]) else { return }
                for _ in 0..<50 where entertainment.demoCell(parts[0], n) == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
                guard let picked = entertainment.demoCell(parts[0], n) else { return print("alkugram: --panel-menu: no such cell") }
                page.runtime.set("picked", picked)
                print("alkugram: panel menu \(item): \(page.handle(pageName == "gifs" ? "menuPicked" : "cellMenuPicked", [.string(parts[2])]))")
            }
        }
    }
}

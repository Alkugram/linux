import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// What can be laid on a new story: the menus of the composer's sticker and link buttons, and the pickers behind them.
/// Command line, with --story-new: --story-put sticker|emoji|reaction|place|weather|link|post|gift[,…] puts them there;
/// --story-music <audio file> opens the choice of its part; --story-pick stickers|emoji|reaction|place|weather|link opens that picker.
final class StoryElementPicker {
    private let app: AppContext
    private let source: StoryElementSource
    private weak var composer: StoryComposer?
    private lazy var chooser = StickerChooser(app)
    private var strings: Strings { app.strings }

    init(_ app: AppContext, _ composer: StoryComposer) {
        self.app = app
        self.composer = composer
        source = StoryElementSource(account: app.account, customEmoji: customEmoji, strings: app.strings)
        composer.onSticker = { [weak self] in self?.menu() }
        composer.onLink = { [weak self] in self?.link() }
        composer.onMusic = { [weak self] in self?.music() }
        composer.onElementMenu = { [weak self] in self?.menu($0, at: $1) }
        if let what = app.option("--story-put") { app.after(1.5) { [weak self] in self?.put(what.split(separator: ",").map(String.init)) } }
        if let path = app.option("--story-music"), app.demo != nil { app.after(1.5) { [weak self] in self?.openMusic(path) } }
        if let what = app.option("--story-pick") { app.after(1.5) { [weak self] in self?.pick(what) } }
    }

    // MARK: Menus

    /// A button of the composer in the window.
    private func place(_ id: String) -> CGRect {
        guard let view = composer?.modal?.view, let element = view.element(id: id) else { return .zero }
        return app.shell.convert(view.convert(view.absoluteFrame(element), to: nil), from: nil)
    }

    private func menu() {
        let at = place("stickerButton")
        app.showMenu([
            MenuItem("stickers", "Story.CreationView.Stickers", "Stickers", icon: "menu_view_sticker_set"),
            MenuItem("emoji", "Entertainment.Switch.Emoji", "Emoji", icon: "menu_smile"),
            MenuItem("reaction", "AlkuGram.Story.Reaction", "Reaction", icon: "menu_reactions"),
            MenuItem("place", "Story.LocationChoices.Location", "Location", icon: "menu_location"),
            MenuItem("weather", "AlkuGram.Story.Weather", "Weather", icon: "menu_show_info"),
        ], at: CGPoint(x: at.minX, y: at.minY - 170)) { [weak self] in self?.pick($0) }
    }

    private func pick(_ what: String) {
        switch what {
        case "stickers": stickers()
        case "emoji": emoji()
        case "reaction": reaction { [weak self] in self?.add($0) }
        case "place": location { [weak self] in if let self { self.add(self.source.place($0)) } }
        case "weather": weather()
        case "link": link()
        default: break
        }
    }

    private func menu(_ element: StoryElement, at point: CGPoint) {
        var items: [MenuItem] = []
        switch element.content {
        case .link, .place, .reaction: items.append(MenuItem("edit", "Modal.Edit", "Edit", icon: "menu_edit"))
        default: break
        }
        switch element.content {
        case .sticker, .emoji: items.append(MenuItem("flip", "EditImage.CanvasController.Flip", "Flip", icon: "menu_replace"))
        case .reaction: items += [MenuItem("look", "EditImage.CanvasController.ChangeStyle", "Change Style", icon: "menu_change_colors"), MenuItem("flip", "EditImage.CanvasController.Flip", "Flip", icon: "menu_replace")]
        case .gift: break
        default: items.append(MenuItem("look", "EditImage.CanvasController.ChangeStyle", "Change Style", icon: "menu_change_colors"))
        }
        let others = composer?.elements.filter { $0.id != element.id } ?? []
        if source.refusal(element.content, among: composer?.elements ?? []) == nil { items.append(MenuItem("copy", "EditImage.CanvasController.Duplicate", "Duplicate", icon: "menu_copy")) }
        if !others.isEmpty, composer?.elements.last?.id != element.id { items.append(MenuItem("forward", "EditImage.CanvasController.MoveForward", "Move Forward", icon: "menu_sort_up")) }
        items += [.separator, MenuItem("delete", "Modal.Delete", "Delete", destructive: true, icon: "menu_delete")]
        app.showMenu(items, at: app.shell.convert(point, from: nil)) { [weak self] in
            if $0 == "edit" { self?.edit(element) } else { self?.composer?.edit(element.id, $0) }
            LoomTransaction.flush()
        }
    }

    private func edit(_ element: StoryElement) {
        switch element.content {
        case let .link(url, title): link(url, title) { [weak self] in self?.composer?.replace(element.id, $0) }
        case let .place(latitude, longitude, _): location(from: (latitude, longitude)) { [weak self] in if let self { self.composer?.replace(element.id, self.source.place($0)) } }
        case .reaction: reaction { [weak self] in if let new = $0 { self?.composer?.replace(element.id, new) } }
        default: break
        }
    }

    private func add(_ content: StoryElement.Content?) {
        guard let composer else { return }
        guard let content else { app.modals.toast(strings("UnknownError")); return }
        if source.needsPremium(content) { openPremiumPage(); return }
        if let refusal = source.refusal(content, among: composer.elements) { app.modals.toast(refusal); return }
        composer.add(content)
        LoomTransaction.flush()
    }

    // MARK: Pickers

    /// The sticker panel in a window of its own.
    private func stickers() {
        chooser.open(title: strings("Story.CreationView.Stickers")) { [weak self] sticker in self?.source.sticker(sticker) { self?.add($0) } }
    }

    private func emoji() {
        emojiPopover?.open(over: place("stickerButton")) { [weak self] text, custom in
            emojiPopover?.close()
            self?.source.emoji(text, custom) { self?.add($0) }
        }
    }

    private func reaction(_ done: @escaping (StoryElement.Content?) -> Void) {
        let active = stickersHost?.activeReactions ?? [], emojis = active.isEmpty ? MessageReactions.demo.all : active
        let reactions = MessageReactions(top: Array(emojis.prefix(16)), rest: Array(emojis.dropFirst(16)), chosen: [], allowsCustom: true), box = place("stickerButton")
        LiveRestyle.apply(appTheme.loomTheme, to: reactionPickerView)
        reactionPicker.open(reactions, over: CGRect(x: box.midX - ReactionPicker.size.width / 2, y: box.minY - ReactionPicker.size.height + 81, width: 0, height: 0), visible: [], in: app.shell.bounds.size) { [weak self] key, _ in
            self?.source.reaction(key, done: done)
        }
        // Over the composer.
        reactionPickerOverlay.removeFromSuperview()
        app.shell.addSubview(reactionPickerOverlay)
        LoomTransaction.flush()
    }

    private func location(from place: (Double, Double)? = nil, _ done: @escaping (PickedPlace) -> Void) {
        attach.pickPlace(destination: "select", from: place) { if let place = $0 { done(place); LoomTransaction.flush() } }
    }

    private func weather() {
        location { [weak self] place in
            guard let self else { return }
            self.app.modals.toast(self.strings("EditImage.CanvasController.LookingUpWeather"))
            Task { @MainActor in
                let now = await self.source.weather(place)
                if let now { self.add(now) } else { self.app.modals.toast(self.strings("EditImage.CanvasController.WeatherLoadFailed")) }
                LoomTransaction.flush()
            }
        }
    }

    private func link() { link("", "") { [weak self] in self?.add($0) } }

    private func link(_ url: String, _ title: String, _ done: @escaping (StoryElement.Content) -> Void) {
        source.askLink(app.modals, address: url, title: title) { [weak self] url, title in
            Task { @MainActor in
                if let content = await self?.source.link(url, title: title) { done(content) }
                LoomTransaction.flush()
            }
        }
    }

    // MARK: Music

    private func music() {
        guard composer?.music != nil else { chooseMusic(); return }
        let at = place("musicButton")
        app.showMenu([
            MenuItem("edit", "StoryCreationController.EditAudio", "Edit Audio", icon: "menu_edit"),
            MenuItem("replace", "StoryCreationController.ReplaceAudio", "Replace Audio", icon: "menu_replace"), .separator,
            MenuItem("remove", "StoryCreationController.RemoveAudio", "Remove Audio", destructive: true, icon: "menu_delete"),
        ], at: CGPoint(x: at.minX, y: at.minY - 120)) { [weak self] in
            switch $0 {
            case "edit": self?.composer?.editMusic()
            case "replace": self?.chooseMusic()
            case "remove": self?.composer?.setMusic(nil)
            default: break
            }
            LoomTransaction.flush()
        }
    }

    private func chooseMusic() {
        FileChooser.open(title: strings("StoryCreationController.AddAudio"), media: false) { [weak self] paths in
            if let path = paths.first { self?.openMusic(path) }
            LoomTransaction.flush()
        }
    }

    private func openMusic(_ path: String) {
        guard let composer else { return }
        // Under a photo a quarter of a minute to begin with, as on the Mac.
        guard let music = StoryMusic(path: path, length: composer.isVideo ? composer.musicLimit : 15) else { app.modals.info(text: strings("StoryCreationController.AudioOpenFailed")); return }
        composer.editMusic(music)
    }

    // MARK: Demo

    private func put(_ list: [String]) {
        guard app.demo != nil else { return }
        let places = PickedPlace(latitude: 59.9398, longitude: 30.3146, venue: TDObject("venue", ["title": "Palace Square"]))
        Task { @MainActor in
            for (at, what) in list.enumerated() {
                func lay(_ content: StoryElement.Content?) {
                    self.add(content)
                    if list.count > 1, let last = self.composer?.elements.last { self.composer?.move(last.id, to: CGPoint(x: 0.5, y: 0.14 + 0.12 * Double(at))) }
                }
                switch what {
                case "sticker": if let sticker = (try? await app.account.client.request(TDObject("getFavoriteStickers")))?.objects("stickers").first { source.sticker(sticker, done: lay) }
                case "emoji": source.emoji("🏔", nil, done: lay)
                case "reaction": source.reaction("🔥", done: lay)
                case "place": lay(source.place(places))
                case "weather": lay(await source.weather(places))
                case "link": lay(await source.link("https://telegram.org/", title: ""))
                case "post": lay(await source.link("https://t.me/alkugram/42", title: ""))
                case "gift": lay(await source.link("https://t.me/nft/LoomShuttle-2048", title: ""))
                default: print("alkugram: --story-put \(what)?")
                }
            }
            LoomTransaction.flush()
        }
    }
}

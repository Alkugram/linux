import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// Making stickers (StickerMaker): from the panel's Create Sticker and from the window of one of the user's own sets.
/// Command line, demo mode only (views `editor` and `modal` for --pointer):
///   --make-sticker <picture>   what the file chooser answers with, and Create Sticker at once
func installStickerMaker(_ app: AppContext) {
    let maker = StickerMaker(sets: entertainment.sets, modals: app.modals, strings: app.strings), chooser = StickerChooser(app)
    maker.choose = { done in app.settings.pickPicture? { if let path = $0 { done(path) } } }
    maker.editors = { app.settings.photoEditors }
    maker.canSend = { app.pane.chatId != nil && entertainment.canSend }
    maker.send = { stickersHost?.send($0, .init()) }
    maker.openSet = { openStickerSet(id: $0) }
    maker.openEmoji = { view, button, insert in
        guard let element = view.element(id: button) else { return }
        emojiPopover?.open(over: app.shell.convert(view.convert(view.absoluteFrame(element), to: nil), from: nil)) { text, _ in insert(text) }
    }
    maker.closeEmoji = { emojiPopover?.close() }
    entertainment.onCreateSticker = { maker.create() }
    entertainmentPages["stickers"]?.runtime.set("canCreate", .bool(true))
    stickersHost?.window.maker = maker
    stickersHost?.window.pickSticker = { chooser.open(title: app.strings("StickerPack.PreviewModalController.AddExistingSticker"), picked: $0) }
    if app.demo != nil, let path = app.option("--make-sticker") {
        maker.choose = { $0(path) }
        app.after(1) { maker.create() }
    }
}

/// One of the user's stickers, from a window with the sticker panel's page.
final class StickerChooser {
    private let app: AppContext
    private var panel: Entertainment?
    init(_ app: AppContext) { self.app = app }

    func open(title: String, picked: @escaping (TDObject) -> Void) {
        let panel = panel ?? {
            let made = Entertainment(account: app.account, strings: app.strings, palette: app.palette, directory: FileManager.default.temporaryDirectory, customEmoji: customEmoji)
            made.icon = { appTheme.icons.image($0) }
            if app.demo != nil { made.sets.isReady = { true } }
            self.panel = made
            return made
        }()
        panel.setPalette(app.palette)
        weak var modal: Modal?
        panel.onSendSticker = { sticker, _ in
            modal?.finish(nil)
            picked(sticker)
        }
        let opened = app.modals.open("entertainment.stickers", title: title, width: 350,
                                     meta: ["height": .double(440), "fixedHeight": .double(440), "closeButton": .bool(true), "background": .string("background")],
                                     libraries: Entertainment.libraryNames.filter { $0 != "ui" && $0 != "motion" }, implement: { panel.install(into: $0) }) { _ in }
        modal = opened
        guard let view = opened?.view else { return }
        let own = view.hostedLayers
        view.hostedLayers = { panel.hostedLayer($0) ?? own?($0) }
        view.onScroll = { [weak view] element in view?.runtime.set("offset", .double(Double(element.scrollOffset.y))) }
        panel.onScroll = { [weak view] tab, key, offset in if tab == "stickers" { view?.scrollList(to: key, offset: offset) } }
        view.runtime.set("width", .double(350))
        view.updateNow()
    }
}

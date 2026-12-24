import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI

extension ModalHost {
    /// The sidebar panel's emoji or sticker page inside another window (the avatar constructor, the QR studio), with a panel of
    /// its own: what a click does is for the caller to set.
    func emojiPage(_ document: String, account: Account, strings: Strings, palette: Palette, emoji: CustomEmoji, width: Double, prepare: (Entertainment) -> Void) -> (panel: Entertainment, control: EmbeddedView)? {
        let panel = Entertainment(account: account, strings: strings, palette: palette, directory: FileManager.default.temporaryDirectory, customEmoji: emoji)
        prepare(panel)
        guard let view = part(document, libraries: Entertainment.libraryNames.filter { $0 != "ui" && $0 != "motion" }, implement: { panel.install(into: $0) }) else { return nil }
        view.hostedLayers = { panel.hostedLayer($0) }
        view.onScroll = { [weak view] element in view?.runtime.set("offset", .double(Double(element.scrollOffset.y))) }
        panel.topEmojiRow = { [weak view] in view?.topRow() }
        panel.onScroll = { [weak view] _, key, offset in view?.scrollList(to: key, offset: offset) }
        view.runtime.set("width", .double(width))
        return (panel, EmbeddedView(view))
    }
}

import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// Draws a `MenuOverlay`'s menus inside a window of their own (a call, a video chat, Instant View) when popups cannot be
/// used (`inWindowMenus`: no compositor), as the main window does: `alkugram.app.menu` over everything in `root`.
/// Its place is where the native menus' content would be; `view` is that document made with the window's theme.
func drawMenus(_ menu: MenuOverlay, _ native: NativeMenus, over root: LoomCoreView, _ palette: Palette, view: LoomView) {
    native.enabled = !inWindowMenus
    menu.native = native
    guard inWindowMenus else { return }
    let c = palette["background"], t = palette["text"], dark = 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b < 0.5, f = dark ? 0.17 : 0.02
    view.runtime.set("tint", .list([.double(c.r + (t.r - c.r) * f), .double(c.g + (t.g - c.g) * f), .double(c.b + (t.b - c.b) * f), .double(0.92)]))
    view.backgroundToken = "clear"
    view.isHidden = true
    root.addSubview(view)
    PointerScript.views["drawnMenu"] = { [weak view] in [view].compactMap { $0 } }
    view.onEmit = { [weak menu] name, args in if name == "menu" { menu?.handle(args); LoomTransaction.flush() } }
    menu.onChange = { [weak menu, weak root, weak view] record in
        guard let menu, let root, let view else { return }
        view.frame = root.bounds
        view.runtime.set("w", .double(Double(root.bounds.width)))
        view.runtime.set("h", .double(Double(root.bounds.height)))
        view.runtime.set("m", record)
        view.isHidden = !menu.isOpen
        // Over what was laid on the window since.
        if menu.isOpen, root.subviews.last !== view { view.removeFromSuperview(); root.addSubview(view) }
    }
}

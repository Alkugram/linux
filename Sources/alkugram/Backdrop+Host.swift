import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI

/// The wallpaper is laid once for the whole window, as on the Mac (chat.screen.layout.loom's "wallpaper" slot has the split
/// view's width): the chat, the columns at its right and the folder column each show their part of it, so that it stays
/// where it is when a column opens or the list is made wider.
///   --demo-wallpaper <kind>   demo: dots, photo, pattern, dark-pattern, gradient, linear, solid, plain or stock behind all chats
///   --demo-wallpaper-blur     demo: a picture blurred
private var sideFills: [LoomView] = []

func makeSideFill() -> LoomView {
    let view = makeView("alkugram.backdrop")
    sideFills.append(view)
    return view
}

/// "wallpaperColumn:<width>,<window's width>,<window's height>:<version>": behind the folders.
func columnWallpaper(_ name: String) -> LoomCGImage? {
    let parts = name.split(separator: ":"), n = parts.count > 1 ? parts[1].split(separator: ",").compactMap { Int($0) } : []
    guard n.count == 3 else { return nil }
    return wallpaper.column(window: CGSize(width: n[1], height: n[2]), width: CGFloat(n[0]), plain: chatIsPlain ? currentPalette["chatBackground"] : nil)
}

/// Draws the wallpaper for the window's own size once a resize rests.
private var sidesRest: DispatchWorkItem?
/// The window's size it was drawn for last.
private var sidesSize = CGSize.zero

func paintSides() {
    let size = shell.bounds.size
    if let fill = shell.sidebar?.fill as? LoomView, size.width > 0 {
        let picture = "wallpaperColumn:\(Int(fill.frame.width)),\(Int(size.width)),\(Int(size.height)):\(wallpaperVersion)\(currentPalette.name)\(chatIsPlain)"
        if fill.runtime.value(of: "image")?.asString != picture { fill.runtime.set("image", .string(picture)) }
    }
    // While it is resized the window shows a somewhat larger wallpaper (Wallpaper.roomy).
    sidesRest?.cancel()
    sidesRest = nil
    var drawn = size, shown = size
    if ResizePass.isRunning, size != sidesSize, !chatIsPlain, let roomy = wallpaper.roomy(size, sameHeight: size.height == sidesSize.height) {
        (drawn, shown) = roomy
        let rest = DispatchWorkItem { paintSides() }
        sidesRest = rest
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: rest)
    } else {
        sidesSize = size
    }
    let color = (chatLook?.palette ?? currentPalette)["chatBackground"].hex
    let picture = chatIsPlain || size.width <= 0 ? "" : "wallpaper:\(Int(drawn.width))x\(Int(drawn.height)):\(wallpaperVersion)"
    for view in [backdrops.last].compactMap({ $0 }) + sideFills {
        func set(_ name: String, _ value: Value) { if view.runtime.value(of: name) != value { view.runtime.set(name, value) } }
        set("color", .string(color))
        set("x", .double(Double(view.frame.minX)))
        set("w", .double(Double(shown.width)))
        set("h", .double(Double(shown.height)))
        set("image", .string(view.isHidden ? "" : picture))
    }
}

func installDemoWallpaper(_ app: AppContext) {
    guard app.demo != nil, let kind = app.option("--demo-wallpaper") else { return }
    DemoSettings.shared?.setWallpaper(kind, blurred: app.flag("--demo-wallpaper-blur"), settings: app.settings)
}

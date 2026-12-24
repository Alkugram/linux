import AlkuCore
import AlkuLoom
import CAlkuWeb
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// Bots' HTML widgets in their messages and in place of a bot's profile (docs/widgets.md).
func installWidgets(_ app: AppContext, view: LoomView, clicks: HistoryClicks, profile: ProfileLibrary, column: ProfileColumnView) {
    let widgets = BotWidgets(account: app.account, strings: app.strings) { [unowned app] in app.palette }
    app.history.widgets = widgets
    widgets.log = { print("alkugram: \($0)") }
    widgets.works = {
        guard let problem = alkuweb_load().map({ String(cString: $0) }) else { return true }
        print("alkugram: widgets are shown as text: \(problem)")
        return false
    }
    // The compiled rule that blocks every address: nothing of the user's is in it.
    let rules = app.account.config.directory.appendingPathComponent("widget-rules", isDirectory: true)
    widgets.makePage = { renderer, dark in WidgetPage(renderer: renderer, dark: dark, folder: rules) }
    let hosted = view.hostedLayers
    view.hostedLayers = { hosted?($0) ?? widgets.hostedLayer($0) }
    app.onTheme { _ in widgets.paletteChanged() }
    app.onSilence { widgets.releasePointer() }

    var asking = false
    func ask(_ title: String, _ text: String, _ ok: String, _ go: @escaping () -> Void) {
        guard !asking else { return }
        asking = true
        Task { @MainActor in
            let yes = await app.modals.confirm(title: title, text: text, ok: ok)
            asking = false
            if yes { go() }
        }
        // What a page says comes outside the window's own events, which end with this.
        app.after(0) { LoomTransaction.flush() }
    }

    // MARK: In place of a bot's profile
    column.connectWidgets(widgets)
    let action = profile.onAction
    profile.onAction = { id, chat in
        guard id == "widgetMenu" else { action?(id, chat); return }
        app.showMenu(profile.widgetMenu, at: app.shell.convert(CGPoint(x: column.bounds.width - 80, y: 56), from: column)) { picked in
            switch picked {
            case "viewInfo", "viewWidget": profile.showBotInfo(picked == "viewInfo")
            case "search":
                action?("message", chat)
                app.after(0.4) { app.pane.openSearch(); LoomTransaction.flush() }
            case "share": if let link = profile.shareLink() { app.actions.shareLink(link) }
            case "stopBot": action?("block", chat)
            case "unblock":
                action?("unblock", chat)
                action?("message", chat)
            case "privacy":
                if let page = profile.privacyPolicy {
                    ask(app.strings("InAppLinks.Confirm.OpenExternal.Header", fallback: "Open Link"), page, app.strings("InAppLinks.Confirm.OpenExternal.OK", fallback: "Open")) { openLink(page) }
                } else {
                    app.account.sendText("/privacy", to: chat)
                    action?("message", chat)
                }
            default: action?(picked, chat)
            }
        }
    }

    // MARK: Where they are
    func place() {
        for run in widgets.visible { if let frame = run.frame(in: app.shell) { run.place(frame) } }
    }
    func touch() {
        guard windowLock?.isLocked != true, !app.menu.isOpen, !app.modals.isOpen else { widgets.releasePointer(); return }
        let point = app.shell.convert(app.window.pointer, from: nil)
        ShellView.pointerEvents += 1
        let hit = app.shell.hitTest(point)
        ShellView.pointerEvents -= 1
        for run in widgets.visible { run.setTouched(at: point, free: hit != nil && hit === run.view) }
    }
    widgets.onPointer = { app.window.pointer = $0; touch() }
    let watcher = WidgetPlaces { place(); touch() }
    LoomPlugins.register { _, document in document.functions.contains("chatHistoryDrawn.presentation") ? watcher : nil }
    column.widgetCard.onScroll = { _ in place(); touch() }
    let before = app.window.onDivider
    app.window.onDivider = { event in
        if before?(event) == true { return true }
        if !widgets.visible.isEmpty, [.mouseMoved, .leftMouseDown, .leftMouseUp, .rightMouseDown, .scrollWheel].contains(event.type) {
            app.window.pointer = event.locationInWindow
            touch()
        }
        return false
    }
    // A menu or a window can open over a widget under a pointer that rests.
    let timer = Timer(timeInterval: 0.15, repeats: true) { _ in if !widgets.visible.isEmpty { place(); touch() } }
    RunLoop.main.add(timer, forMode: .common)

    // MARK: What they ask for
    widgets.onResize = { place in if case .message = place { app.history.setNeedsUpdate() } else { profile.update() } }
    widgets.onCopy = { text in
        app.actions.copy(text)
        app.modals.toast(text)
        LoomTransaction.flush()
    }
    widgets.onLink = { _, url, inTelegram in
        let address = URL(string: url), path = address?.path ?? ""
        // Lockdown Mode asks itself.
        if Lockdown.rule(.links) != .allow {
            if inTelegram, address?.host == "t.me", path.hasPrefix("/@id"), let user = Int64(path.dropFirst(4)), user > 0 { Lockdown.openLink(url) { app.openProfile(user) } } else { openLink(url) }
        } else if inTelegram, address?.host == "t.me", path.hasPrefix("/@id"), let user = Int64(path.dropFirst(4)), user > 0 {
            ask(app.strings("InAppLinks.Confirm.OpenExternal.Header", fallback: "Open Link"), url, app.strings("InAppLinks.Confirm.OpenExternal.OK", fallback: "Open")) { app.openProfile(user) }
        } else if inTelegram {
            openLink(url)
        } else {
            ask(app.strings("InAppLinks.Confirm.OpenExternal.Header", fallback: "Open Link"),
                app.strings("InAppLinks.Confirm.OpenExternalNew", fallback: "Do you want to open \"%@\"?").replacingOccurrences(of: "%@", with: url),
                app.strings("InAppLinks.Confirm.OpenExternal.OK", fallback: "Open")) { openLink(url) }
        }
    }
    let click = clicks.onClick
    clicks.onClick = { target, row in
        if target.hasPrefix("widgetnotice:") { app.modals.toast(app.strings("ChatHTML.RowItem.NetworkWarning", fallback: "A tap may send data to the bot’s server")); return }
        if target.hasPrefix("widget:") { return }
        click?(target, row)
    }

    // MARK: When they end
    let updates = app.account.client.onUpdate
    app.account.client.onUpdate = { update in
        updates?(update)
        widgets.handle(update)
    }
    Lockdown.onChange.append { widgets.stopBarred(); profile.update() }
    let hidden = app.account.hidden.onChange
    app.account.hidden.onChange = { hidden?(); widgets.stopBarred() }
    let changed = LocalSettings.shared.onChange
    LocalSettings.shared.onChange = { key in
        changed?(key)
        if key == AlkuGramSwitch.disableBotWidgets.key, AlkuGramSwitch.disableBotWidgets.isOn { widgets.stop() }
    }
}

/// Tells when the history has been drawn or scrolled.
private final class WidgetPlaces: LoomViewPlugin {
    private let moved: () -> Void
    init(_ moved: @escaping () -> Void) { self.moved = moved }
    func didRender(_ view: LoomView) { moved() }
    func didScroll(_ view: LoomView, _ scroll: Element) { moved() }
    func transform(for element: Element) -> CATransform3D? { nil }
    func mouseDown(_ view: LoomView, at point: CGPoint, event: PlatformPointerEvent) -> Bool { false }
    func mouseDragged(_ view: LoomView, at point: CGPoint) -> Bool { false }
    func mouseUp(_ view: LoomView, at point: CGPoint) -> Bool { false }
    func detach(_ view: LoomView) {}
}

/// CAlkuWeb/widgetpage.c in the main window.
private final class WidgetPage: BotWidgetPage {
    var onMessage: ((String) -> Void)?
    var onPicture: ((LoomCGImage) -> Void)?
    var onFail: ((String) -> Void)?
    var onPointer: ((CGPoint) -> Void)?
    private var page: OpaquePointer?

    init?(renderer: String, dark: Bool, folder: URL) {
        guard let window = FullScreen.mainWindow else { return nil }
        let context = Unmanaged.passUnretained(self).toOpaque()
        page = alkuwidgetpage_new(window, renderer, dark ? 1 : 0, folder.path, alkuwidgetpage_callbacks(context: context, message: { context, json in
            guard let context, let json else { return }
            Unmanaged<WidgetPage>.fromOpaque(context).takeUnretainedValue().onMessage?(String(cString: json))
        }, picture: { context, pixels, width, height in
            guard let context, let pixels, let image = LoomCGImage.bgra([UInt8](UnsafeBufferPointer(start: pixels, count: Int(width) * Int(height) * 4)), width: Int(width), height: Int(height)) else { return }
            Unmanaged<WidgetPage>.fromOpaque(context).takeUnretainedValue().onPicture?(image)
        }, pointer: { context, x, y in
            guard let context else { return }
            Unmanaged<WidgetPage>.fromOpaque(context).takeUnretainedValue().onPointer?(CGPoint(x: x, y: y))
        }, failed: { context, reason in
            guard let context, let reason else { return }
            let me = Unmanaged<WidgetPage>.fromOpaque(context).takeUnretainedValue(), text = String(cString: reason)
            // Not from inside WebKit's own call.
            DispatchQueue.main.async { me.onFail?(text) }
        }))
        if page == nil { return nil }
    }

    deinit { close() }

    func send(_ json: String) { if let page { alkuwidgetpage_send(page, json) } }
    func setDark(_ dark: Bool) { if let page { alkuwidgetpage_scheme(page, dark ? 1 : 0) } }
    func place(_ frame: CGRect) { if let page { alkuwidgetpage_place(page, frame.minX, frame.minY, Int32(frame.width.rounded()), Int32(frame.height.rounded())) } }
    func setTouchable(_ on: Bool) { if let page { alkuwidgetpage_touchable(page, on ? 1 : 0) } }
    func setVisible(_ on: Bool) { if let page { alkuwidgetpage_visible(page, on ? 1 : 0) } }
    func close() {
        guard let page else { return }
        self.page = nil
        alkuwidgetpage_free(page)
    }
}

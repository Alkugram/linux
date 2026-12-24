import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import LoomUILinux

/// Instant View (mac7-extras): the Mac's reader window with its article document. A preview's "Instant View" button
/// and the links that ask for it open here. `--instant <url>` opens one at start (demo mode), `--instant-height <h>`
/// makes the window that high, `--instant-find <text>` finds words in it, `--instant-scroll <y>` scrolls it.
func installInstantView(_ app: AppContext, theme: AppTheme, viewer: MediaViewer, menuStyle: @escaping () -> LoomMenuPresenter.Style, makeMenu: @escaping () -> LoomView) {
    let host = InstantViewHost(app, viewer: viewer, menuStyle: menuStyle, makeMenu: makeMenu)
    let icons = theme.icons
    host.reader.icons = { icons.image($0) }
    if app.demo != nil { host.reader.demoImage = { app.history.image("photo:\($0):demo") } }
    theme.generated["instantPage"] = { [weak host] in host?.reader.image($0) }
    linkOpener?.openInstantView = { url, fallback in host.open(url, fallback: fallback) }
    app.history.onInstantView = { preview in host.open(preview.string("url") ?? "", title: preview.string("title") ?? "", site: preview.string("site_name") ?? "") }
    app.onTheme { host.reader.setPalette($0) }
    app.demo?.installInstantView()
    instantViewHost = host
    host.height = app.option("--instant-height").flatMap(Double.init).map { CGFloat($0) } ?? 800
    if let url = app.option("--instant"), app.demo != nil { app.after(0.6) { host.open(url) } }
    if let y = app.option("--instant-scroll").flatMap(Double.init) { app.after(2.5) { host.scroll(to: CGFloat(y)) } }
    if let words = app.option("--instant-find"), app.demo != nil { app.after(2) { host.find(words) } }
}
private(set) var instantViewHost: InstantViewHost?

final class InstantViewWindow: LoomLinuxWindow {
    var onCloseRequest: (() -> Void)?
    var onKey: ((LoomInputEvent) -> Bool)?
    var afterEvent: (() -> Void)?

    override func closeRequested() { onCloseRequest?() }

    override func sendEvent(_ event: LoomInputEvent) {
        if let contentView { MainActor.assumeIsolated { DocumentSelection.pointer(event, in: contentView) } }
        if event.type != .keyDown || onKey?(event) != true { super.sendEvent(event) }
        afterEvent?()
        LoomTransaction.flush()
    }
}

/// The bar (instantPage.instantView.loom) fills the window; the article's view lies under it.
final class InstantRootView: LoomCoreView {
    let chrome: LoomView
    var article: LoomView? {
        didSet {
            guard article !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let article { addSubview(article) }
            place()
        }
    }

    init(chrome: LoomView) {
        self.chrome = chrome
        super.init(frame: .zero)
        addSubview(chrome)
    }
    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        ResizePass.run(in: self, window: true) {
            chrome.frame = CGRect(origin: .zero, size: newSize)
            place()
        }
    }

    /// contentWidth, gutter and pageTop of the document: 720 wide at most, under the bar and the open find bar.
    func place() {
        let size = bounds.size, width = min(size.width, 720)
        let top: CGFloat = 50 + (chrome.runtime.value(of: "findOpen") == .bool(true) ? 44 : 0)
        let frame = CGRect(x: floor((size.width - width) / 2), y: top, width: width, height: max(0, size.height - top))
        if let article, article.frame != frame { article.frame = frame }
    }
}

final class InstantViewHost {
    let reader: InstantView
    private(set) var window: InstantViewWindow?
    private(set) var menus: NativeMenus?
    private let app: AppContext
    private let menu = MenuOverlay()
    private let menuStyle: () -> LoomMenuPresenter.Style
    private let makeMenu: () -> LoomView
    private var root: InstantRootView?
    var height: CGFloat = 800
    private var views: [String: LoomView] = [:]

    init(_ app: AppContext, viewer: MediaViewer, menuStyle: @escaping () -> LoomMenuPresenter.Style, makeMenu: @escaping () -> LoomView) {
        self.app = app
        self.menuStyle = menuStyle
        self.makeMenu = makeMenu
        reader = InstantView(account: app.account, strings: app.strings, palette: app.palette)
        reader.onStack = { [weak self] in self?.showCurrent() }
        // Closed after the click that asked for it is over.
        reader.onClose = { DispatchQueue.main.async { [weak self] in self?.close(); LoomTransaction.flush() } }
        reader.onOpenOutside = { url in
            if Lockdown.rule(.links) != .allow { app.window.show() }
            Lockdown.openLink(url) { openExternal(url) }
        }
        reader.onOpenLink = { url in
            // Telegram's links show in the main window, which comes forward.
            if LinkAction.isTelegram(url) { app.window.show() }
            openLink(url)
        }
        // Telegram's share link: choose a chat, the address waits in its input; nothing is sent.
        reader.onShare = { url in
            var link = URLComponents(string: "https://t.me/share/url")
            link?.queryItems = [URLQueryItem(name: "url", value: url)]
            guard let link = link?.string else { return }
            app.window.show()
            openLink(link)
        }
        reader.onMedia = { list, index in
            app.window.show()
            viewer.openAlone(list, at: index, message: list[index].id)
        }
        reader.onMenu = { [weak self] items, pick in self?.openMenu(items, pick) }
    }

    func open(_ url: String, title: String = "", site: String = "", fallback: String? = nil) {
        guard !url.isEmpty else { return }
        Lockdown.openLink(url) { [weak self] in self?.openCleared(url, title: title, site: site, fallback: fallback) }
    }

    private func openCleared(_ url: String, title: String, site: String, fallback: String?) {
        if window == nil { makeWindow() }
        reader.open(url: url, title: title, site: site, fallback: fallback)
        window?.show()
        LoomTransaction.flush()
    }

    private func makeWindow() {
        guard let chrome = try? app.makeView("instantPage.instantView", libraries: reader.chromeLibraries()) else { print("alkugram: instant view: the bar does not compile"); return }
        let root = InstantRootView(chrome: chrome)
        let window = InstantViewWindow(title: app.strings("WebBrowser.InstantView", fallback: "Instant View"), size: CGSize(width: 720, height: height))
        window.contentMinSize = CGSize(width: 500, height: 600)
        window.contentView = root
        window.onCloseRequest = { [weak self] in self?.close() }
        window.afterEvent = { [weak root] in root?.place() }
        window.onKey = { [weak chrome, menu] event in
            if menu.takesEscape(Int(event.keyCode)) { return true }
            guard let chrome, let name = InstantView.key(Int(event.keyCode), shift: event.modifierFlags.contains(.shift),
                                                         control: event.modifierFlags.contains(.control) || event.modifierFlags.contains(.command)) else { return false }
            // The document passes these on to a focused field; so does the window.
            let focused = chrome.runtime.value(of: "findFocused") == .bool(true)
            if focused ? ["space", "shiftSpace", "up", "down"].contains(name) : ["findReturn", "findShiftReturn"].contains(name) { return false }
            return chrome.handle("key", [.string(name)])
        }
        self.root = root
        self.window = window
        PointerScript.views["iv"] = { [weak root] in [root?.article].compactMap { $0 } }
        let menus = NativeMenus(window: window, view: root, style: menuStyle, makeContent: makeMenu)
        self.menus = menus
        if let drawn = try? app.makeView("alkugram.app.menu", libraries: Screens.declarations([])) { drawMenus(menu, menus, over: root, app.palette, view: drawn) }
    }

    private func showCurrent() {
        guard let root else { return }
        let kept = Set(reader.stack.map(\.id))
        views = views.filter { kept.contains($0.key) }
        guard let article = reader.current else { root.article = nil; return }
        if views[article.id] == nil {
            do {
                let view = try app.makeView("instantPage.article", libraries: reader.libraries(for: article))
                article.view = view
                views[article.id] = view
            } catch { print("alkugram: instant view: \(error)") }
        }
        root.article = views[article.id]
        LoomTransaction.flush()
    }

    private func openMenu(_ items: [MenuItem], _ pick: @escaping (Int) -> Void) {
        guard let window else { return }
        let point = root?.chrome.element(id: "options").map { element -> CGPoint in
            let frame = root?.chrome.absoluteFrame(element) ?? .zero
            return CGPoint(x: frame.minX, y: frame.maxY + 4)
        } ?? window.mouseLocationOutsideOfEventStream
        menu.open(items, at: point, in: window.contentSize, title: { $0.fallback }, pick: { if let index = Int($0) { pick(index) } })
        LoomTransaction.flush()
    }

    func close() {
        reader.closed()
        views.removeAll()
        root?.article = nil
        window?.close()
        window = nil
        root = nil
        menus = nil
        menu.native = nil
    }

    func scroll(to y: CGFloat) {
        guard let view = root?.article, let scroll = view.firstScroll() else { return }
        view.scroll(scroll, toOffset: y, animated: false)
        LoomTransaction.flush()
    }

    /// As Ctrl+F and typing do.
    func find(_ words: String) {
        guard let chrome = root?.chrome else { return }
        _ = chrome.handle("key", [.string("search")])
        root?.place()
        chrome.runtime.set("findQuery", .string(words))
        reader.find(words)
        LoomTransaction.flush()
    }

    /// Clicks an element of the window with the pointer (`--click-ids iv:<id>`).
    func click(_ id: String) -> Bool {
        if id.hasPrefix("menu:"), menu.isOpen { menu.pick(String(id.dropFirst(5))); return true }
        guard let window, let root else { return false }
        for view in [root.chrome, root.article].compactMap({ $0 }) {
            guard let element = view.element(id: id) else { continue }
            let frame = view.absoluteFrame(element), place = view.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil)
            guard frame.width > 0, frame.height > 0 else { continue }
            print("alkugram: click \(id) at \(Int(place.x)),\(Int(place.y)) of the Instant View window")
            for type in [LoomInputEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
                window.sendEvent(LoomInputEvent(type: type, locationInWindow: place, timestamp: ProcessInfo.processInfo.systemUptime, window: window))
            }
            return true
        }
        return false
    }
}

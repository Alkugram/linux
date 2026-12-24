import AlkuCore
import AlkuLoom
import LoomLinuxGtk
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The proxy pages of this window; t.me/proxy links open through it (openLink).
var proxyHost: ProxyHost?

/// The proxy pages: in Settings (its row and `--settings proxy`), over the sign-in screen (its shield button and the
/// connection error's Use Proxy: on a blocked network nobody signs in without one), and from a t.me/proxy link.
///   --auth-proxy               opens the page over the sign-in
///   --proxy-edit <id|new>      then the editor
func installProxy(_ app: AppContext) {
    if let demo = app.demo { DemoSecurity.shared = DemoSecurity(demo.server) }
    proxyHost = ProxyHost(app)
    proxyHost?.install()
}

final class ProxyHost {
    private let app: AppContext
    let proxy: ProxyLibrary
    /// The pages over the sign-in; made the first time they open.
    private var overlay: PagesOverlay?
    private var modals: ModalHost?

    init(_ app: AppContext) {
        self.app = app
        proxy = ProxyLibrary(account: app.account)
    }

    func install() {
        let app = app, proxy = proxy
        proxy.install(into: settingsLibraries)
        linkOpener?.onProxyAdded = { proxy.load() }
        proxy.copy = { TextClipboard.copy($0); print("alkugram: copied the proxy's link") }
        proxy.onEdit = { [weak self] title, state in
            guard let self else { return }
            if self.isOverSignIn { self.push("proxy.edit", title: title, state: state) } else { app.pushSettingsPage("proxy.edit", title, state) }
            LoomTransaction.flush()
        }
        proxy.onError = { [weak self] in
            (self?.isOverSignIn == true ? self?.modals : app.modals)?.toast(app.strings("UnknownError", fallback: "An error occurred"))
        }
        appTheme.generated["proxyqr"] = { proxy.image($0) }
        let raw = app.account.onRawUpdate
        app.account.onRawUpdate = { update in raw?(update); proxy.apply(update) }
        followWebProxies(app.account) { [weak self] in
            (self?.isOverSignIn == true ? self?.modals : app.modals)?.toast(app.strings("AlkuGram.Proxy.NoEngine"))
        }
        // The Mac hides the row until there is a server (its first comes from a link or the sign-in); here it always shows.
        tabPages.proxy = { !proxy.isLoaded ? .null : .record(["enabled": .bool(proxy.active != nil), "online": .bool(proxy.isOnline)]) }
        proxy.onChange = {
            authFlow.proxy = .init(hasServers: !proxy.servers.isEmpty, isActive: proxy.active != nil, connection: proxy.network)
            tabPages.setNeedsUpdate()
        }
        authFlow.host.openProxy = { [weak self] in self?.openOverSignIn() }
        proxy.load()
        let key = app.window.onKey
        app.window.onKey = { [weak self] event in self?.key(event) == true ? true : key?(event) ?? false }
        if app.demo != nil, app.flag("--web-carrier-check") { app.after(1) { checkWebCarrier() } }
        if app.flag("--auth-proxy") { app.after(2) { [weak self] in self?.openOverSignIn() } }
        if let id = app.option("--proxy-edit") {
            app.after(app.demo == nil ? 4 : 1.2) { proxy.edit(proxy.servers.first { String($0.id) == id }) }
        }
    }

    // MARK: Over the sign-in

    private var isOverSignIn: Bool { overlay?.superview != nil }

    private func openOverSignIn() {
        let overlay = self.overlay ?? makeOverlay()
        self.overlay = overlay
        overlay.cover(authScreen)
        if let modals {
            authScreen.addSubview(modals.view)
            modals.view.frame = authScreen.bounds
        }
        authScreen.onLayout = { [weak self] in
            self?.overlay?.frame = authScreen.bounds
            self?.modals?.view.frame = authScreen.bounds
        }
        overlay.pages.clear()
        push("proxy.list", title: "ProxySettings.Title")
        LoomTransaction.flush()
    }

    private func makeOverlay() -> PagesOverlay {
        let none = Screens.declarations([])
        let bar = try! app.makeView("alkugram.settings.bar", libraries: none)
        bar.runtime.set("back", .string(app.strings("Navigation.back", fallback: "Back")))
        let pages = SettingsDetailView(bar: bar), strings = app.strings
        pages.localize = { strings($0) }
        bar.onEmit = { [weak self, weak pages] name, args in
            guard let pages, !pages.handleBar(name, args) else { return }
            if name == "back", !pages.handlesBack() { self?.back() }
        }
        modals = ModalHost(strings: strings) { [app] in try app.makeView($0, libraries: $1) }
        return PagesOverlay(pages: pages, fill: try! app.makeView("alkugram.pages.fill", libraries: none))
    }

    private lazy var libraries: LoomLibraries = {
        let libraries = Screens.declarations(["proxy", "ui", "navigate", "text", "motion"])
        proxy.install(into: libraries)
        let ui = SettingsUILibrary()
        ui.install(into: libraries)
        modals?.connect(ui)
        libraries.implementAction("navigate.back") { [weak self] _, call in self?.back(); call.reply() }
        return libraries
    }()

    private func push(_ document: String, title: String, state: [String: Value] = [:]) {
        guard let pages = overlay?.pages, let view = try? app.makeView(document, libraries: libraries) else { return }
        for (name, value) in state { view.runtime.set(name, value) }
        pages.push(view, title: app.strings(title), key: title, name: document, managed: true)
    }

    private func back() {
        guard let overlay else { return }
        if overlay.pages.stack.count > 1 { overlay.pages.pop() } else {
            overlay.pages.clear()
            overlay.removeFromSuperview()
            modals?.view.removeFromSuperview()
            authScreen.onLayout = nil
        }
        LoomTransaction.flush()
    }

    private func key(_ event: LoomInputEvent) -> Bool {
        guard isOverSignIn, let overlay else { return false }
        if let taken = modals?.key(Int(event.keyCode)) { return taken }
        guard event.keyCode == 53 else { return false }
        if !overlay.pages.handlesBack() { back() }
        return true
    }

    // MARK: Links
}

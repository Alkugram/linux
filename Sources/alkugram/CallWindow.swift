import AlkuCalls
import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import LoomUILinux

/// The call's own window (PeerCallScreen: 720×560): the Mac's call.peer.loom fills it.
final class CallWindow: LoomLinuxWindow {
    var onCloseRequest: (() -> Void)?
    var onPointerInside: ((Bool) -> Void)?
    var onKey: ((LoomInputEvent) -> Bool)?

    /// Where the last click was: its menu opens there.
    private(set) var clicked: CGPoint?

    override func closeRequested() { onCloseRequest?() }

    override func sendEvent(_ event: LoomInputEvent) {
        if event.type == .keyDown, onKey?(event) == true { LoomTransaction.flush(); return }
        switch event.type {
        case .mouseExited: onPointerInside?(false)
        case .mouseMoved, .leftMouseDragged, .leftMouseDown: onPointerInside?(true)
        default: break
        }
        if event.type == .leftMouseDown || event.type == .rightMouseDown { clicked = event.locationInWindow }
        super.sendEvent(event)
    }
}

/// Fills the window with the call's document and tells its size.
final class CallHostView: LoomCoreView {
    let content: LoomView
    var onSize: ((CGSize) -> Void)?

    init(content: LoomView) {
        self.content = content
        super.init(frame: .zero)
        addSubview(content)
    }
    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        ResizePass.run(in: self, window: true) {
            content.frame = CGRect(origin: .zero, size: newSize)
            onSize?(newSize)
        }
    }
}

/// A call's modal over the main window: the frame (alkugram.calls.modal.loom) and the Mac's page in it.
final class CallModalView: LoomCoreView {
    let backdrop: LoomView
    let page: LoomView
    let pageSize: CGSize
    let header: CGFloat, button: CGFloat

    init(backdrop: LoomView, page: LoomView, size: CGSize, titled: Bool) {
        self.backdrop = backdrop
        self.page = page
        pageSize = size
        header = titled ? 50 : 0
        button = titled ? 60 : 50
        super.init(frame: .zero)
        addSubview(backdrop)
        addSubview(page)
        // Without a header the page reaches the card's rounded top.
        if !titled {
            page.layer?.cornerRadius = 14
            page.layer?.masksToBounds = true
        }
    }
    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        backdrop.frame = CGRect(origin: .zero, size: newSize)
        backdrop.runtime.set("w", .double(Double(newSize.width)))
        backdrop.runtime.set("h", .double(Double(newSize.height)))
        page.frame = CGRect(x: floor((newSize.width - pageSize.width) / 2),
                            y: floor((newSize.height - header - pageSize.height - button) / 2) + header, width: pageSize.width, height: pageSize.height)
    }
}

/// Shows what a `CallController` says: the call window, tones, the rating.
final class CallUI {
    struct Host {
        var environment: AppEnvironment
        var theme: AppTheme
        var context: LoomUIContext
        /// Puts a view over the main window, or takes it away.
        var present: (LoomCoreView) -> Void
        var dismiss: (LoomCoreView) -> Void
        /// A menu style like the main window's.
        var menuStyle: () -> LoomMenuPresenter.Style
        var menuDocument: Document
    }

    let controller: CallController
    let screen: CallScreenLibrary
    /// Off for silent runs.
    var playsTones = true
    var onRated: ((String) -> Void)?
    private(set) var window: CallWindow?
    private(set) var view: LoomView?
    private(set) var modal: CallModalView?
    private let host: Host
    private let strings: Strings
    private let tones = CallTones()
    private let menu = MenuOverlay()
    private var nativeMenus: NativeMenus?
    private var libraries: LoomLibraries

    init(controller: CallController, screen: CallScreenLibrary, strings: Strings, host: Host) {
        self.controller = controller
        self.screen = screen
        self.strings = strings
        self.host = host
        libraries = Screens.declarations(CallScreenLibrary.names)
        screen.install(into: libraries)
        host.theme.generated["peerCall"] = { [weak screen] in screen?.image($0) }
        screen.onFrame = { LoomTransaction.flush() }
        screen.onSettings = { [weak self] in self?.openDevices() }
        controller.onTone = { [weak self] tone in if self?.playsTones == true { self?.tones.play(tone) } }
        controller.onAudioLevel = { [weak self] level in self?.setLevel(Double(level)) }
        controller.onRating = { [weak self] id, video in self?.openRating(id, video: video) }
    }

    /// The call changed; nil closes the window.
    func update(_ state: CallState?) {
        screen.update(state)
        if state == nil {
            window?.close()
            window = nil
            view = nil
            nativeMenus = nil
        } else if window == nil {
            open()
        }
        LoomTransaction.flush()
    }

    func bringToFront() { window?.show() }

    /// With the token of a click on the call's notification. The main window has the same title, so this one is marked for a moment.
    func activate(_ token: String) {
        guard let window else { return }
        let mark = "AlkuGram call"
        window.setTitle(mark)
        FullScreen.activate(token, titled: mark)
        window.setTitle("AlkuGram")
    }

    private func makeView(_ name: String, _ libraries: LoomLibraries) -> LoomView? {
        let document: Document
        do { document = try Screens.compile(name, libraries: libraries) } catch {
            FileHandle.standardError.write(Data("alkugram: \(name).loom: \(error)\n".utf8))
            return nil
        }
        var native = host.context
        native.libraries = libraries
        let view = LoomView(document: document, theme: host.theme.loomTheme, environment: host.environment, frame: .zero, native: native, trust: .app)
        view.hostedLayers = { [weak screen] in screen?.hostedLayer($0) }
        view.install(libraries: libraries)
        if let background = document.meta["background"]?.asString { view.backgroundToken = background }
        return view
    }

    private func open() {
        guard let view = makeView("call.peer", libraries) else { return }
        self.view = view
        let size = CGSize(width: 720, height: 560)
        let root = CallHostView(content: view)
        root.onSize = { [weak self] in self?.screen.size = $0 }
        let window = CallWindow(title: "AlkuGram", size: size)
        window.contentMinSize = CGSize(width: 480, height: 420)
        window.contentView = root
        window.onCloseRequest = { [weak self] in self?.controller.hangUp() }
        window.onPointerInside = { [weak self] in self?.screen.pointerInside = $0 }
        window.onKey = { [weak self] event in
            guard let self else { return false }
            return self.menu.takesEscape(Int(event.keyCode)) || self.screen.key(Int(event.keyCode))
        }
        self.window = window
        PointerScript.views["call"] = { [weak view] in [view].compactMap { $0 } }
        window.show()
    }

    private func setLevel(_ level: Double) {
        view?.runtime.set("level", .double(level))
        LoomTransaction.flush()
    }

    // MARK: Devices

    /// The gear: microphone, output and camera, the chosen one checked.
    private func openDevices() {
        guard let window, let content = window.contentView, let engine = controller.engine else { return }
        if nativeMenus == nil {
            let menus = NativeMenus(window: window, view: content, style: host.menuStyle) { [host] in
                let view = LoomView(document: host.menuDocument, theme: host.theme.loomTheme, environment: host.environment, frame: .zero, native: host.context, trust: .app)
                view.backgroundToken = "clear"
                return view
            }
            nativeMenus = menus
            if let drawn = makeView("alkugram.app.menu", Screens.declarations([])) { drawMenus(menu, menus, over: content, host.theme.palette, view: drawn) }
        }
        let sections: [(id: String, key: String, devices: [CallDevice], chosen: String)] = [
            ("input", "CallSettings.Input.Text", engine.devices(input: true), controller.inputDevice),
            ("output", "CallSettings.Output.Text", engine.devices(input: false), controller.outputDevice),
            ("camera", "Call.Video", engine.cameras(), controller.cameraDevice ?? ""),
        ]
        let standard = strings("CallSettings.Device.Default", fallback: "Default")
        let point = PointerScript.last ?? window.mouseLocationOutsideOfEventStream, size = window.contentSize
        let submenu: (MenuItem) -> MenuSubmenu? = { [weak self] item in
            guard let section = sections.first(where: { $0.id == item.id }) else { return nil }
            let list = [CallDevice(id: "", name: standard)] + section.devices.filter { !$0.id.isEmpty }
            return MenuSubmenu(items: list.map { MenuItem($0.id, "", ($0.id == section.chosen ? "✓ " : "") + $0.name) }, title: { $0.fallback }) { id in
                if let kind = CallDevices.Kind(rawValue: section.id) { chooseCallDevice(kind, id) }
                switch section.id {
                case "input": self?.controller.setDevices(input: id)
                case "output": self?.controller.setDevices(output: id)
                default: self?.controller.setDevices(camera: id)
                }
            }
        }
        let items = sections.map { MenuItem($0.id, $0.key, $0.id, submenu: true) }
        menu.open(items, at: point, in: size, title: { [strings] in strings($0.key, fallback: $0.fallback) }, submenu: submenu) { [weak self] id in
            // Only a menu drawn in the window picks an item with a submenu: that opens in its place.
            if let item = items.first(where: { $0.id == id }), let sub = submenu(item) { self?.menu.openInPlace(sub, at: point, alignRight: false, in: size) }
        }
        LoomTransaction.flush()
    }

    // MARK: Rating

    func openRating(_ callId: Int64, video: Bool) {
        let libraries = Screens.declarations(["callRating", "ui"])
        libraries.implementAction("callRating.wait") { args, call in
            guard args.count == 2 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { call.send(args[0].text, [args[1]]) }
        }
        libraries.implementAction("callRating.rate") { [weak self] args, call in
            self?.controller.rate(callId: callId, stars: args.first?.asInt ?? 5)
            self?.onRated?("\(args.first?.asInt ?? 5) stars")
            call.reply()
        }
        libraries.implementAction("callRating.openFeedback") { [weak self] args, call in
            let stars = args.first?.asInt ?? 1
            DispatchQueue.main.async { self?.openFeedback(callId, stars: stars, video: video) }
            call.reply()
        }
        libraries.implementAction("ui.done") { [weak self] _, call in self?.closeModal(); call.reply() }
        guard let page = makeView("calls.rating", libraries) else { return }
        present(page, size: CGSize(width: 300, height: 100), title: "", button: strings("Call.RatingModal.NotNow", fallback: "Not Now"))
    }

    func openFeedback(_ callId: Int64, stars: Int, video: Bool) {
        let libraries = Screens.declarations(["calls", "ui"])
        libraries.implementAction("calls.rate") { [weak self] args, call in
            guard let self, args.count == 5 else { return }
            let (comment, problems) = CallScreenLibrary.feedback(args[2].text)
            self.controller.rate(callId: callId, stars: args[1].asInt ?? stars, comment: comment, problems: problems)
            self.onRated?("\(args[1].asInt ?? stars) stars, \(problems.count) problems")
            call.reply()
        }
        libraries.implementAction("ui.done") { [weak self] _, call in self?.closeModal(); call.reply() }
        guard let page = makeView("calls.feedback", libraries) else { return }
        page.runtime.set("call", .record(["id": .int(Int(callId)), "accessHash": .int(0)]))
        page.runtime.set("stars", .int(stars))
        page.runtime.set("video", .bool(video))
        present(page, size: CGSize(width: 300, height: 400), title: strings("CallFeedback.Title", fallback: "Call Feedback"),
                button: strings("Modal.Send", fallback: "Send"))
    }

    private func present(_ page: LoomView, size: CGSize, title: String, button: String) {
        closeModal()
        guard let backdrop = makeView("alkugram.calls.modal", Screens.declarations(["ui"])) else { return }
        backdrop.runtime.set("m", .record(["width": .num(Double(size.width)), "height": .num(Double(size.height)), "title": .string(title), "button": .string(button)]))
        backdrop.onEmit = { [weak self, weak page] name, _ in
            if name == "primary" { _ = page?.handle("primary") } else { self?.closeModal() }
            LoomTransaction.flush()
        }
        let modal = CallModalView(backdrop: backdrop, page: page, size: size, titled: !title.isEmpty)
        self.modal = modal
        host.present(modal)
        LoomTransaction.flush()
    }

    func closeModal() {
        guard let modal else { return }
        self.modal = nil
        host.dismiss(modal)
        LoomTransaction.flush()
    }
}

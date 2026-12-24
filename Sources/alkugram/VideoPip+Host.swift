import AlkuCore
import AlkuLoom
import CAlkuDesktop
import CGtk
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import LoomUILinux

/// The small window over the others for a playing video (the Mac's PIPVideoWindow).
///
/// On X11 it is asked to stay above the other windows and on every workspace, stands 30 points from the right and 50 from the top
/// of the screen, and comes back when it was let go outside of it. Wayland lets no program do any of that: there the desktop puts
/// the window where it likes, and only the user can keep it on top (the window's menu, Alt+Space); a toast says so once.
/// Moving and resizing is the desktop's own on both.
///
/// For checks in demo mode: `--pip` (moves the viewer's video there, after `--viewer`), `--pip-shot <file>` with `--pip-shot-at <s>`,
/// and `--click-ids pip:<id>`.
func installVideoPip(_ app: AppContext, viewer: MediaViewer) {
    let host = VideoPipHost(app, viewer)
    videoPip = host
    viewer.onPip = { host.open($0) }
    let opened = viewer.onOpen
    viewer.onOpen = { open in
        opened?(open)
        if open { host.pip?.hold() } else { host.pip?.release() }
    }
    app.onSilence { host.pip?.pause() }
    app.after(0) {
        let change = windowLock?.onChange
        windowLock?.onChange = { locked in change?(locked); host.setHidden(locked) }
    }
    // Its message was deleted.
    let update = app.account.onRawUpdate
    app.account.onRawUpdate = { object in
        update?(object)
        guard object.type == "updateDeleteMessages", object.bool("is_permanent"), let pip = host.pip, object.int("chat_id") == pip.item.chatId else { return }
        if (object["message_ids"] as? [Any] ?? []).contains(where: { ($0 as? NSNumber)?.int64Value == pip.item.id }) { host.close() }
    }
    guard let demo = app.demo else { return }
    demo.videos.install(on: demo.server) // after the pages that answer `downloadFile` for everything
    if app.flag("--pip") { app.after(app.option("--pip-after").flatMap(Double.init) ?? 3) { _ = clickElement("togglePip", app) } }
    if let path = app.option("--pip-shot") { app.after(app.option("--pip-shot-at").flatMap(Double.init) ?? 5) { host.shot(path) } }
}
private(set) var videoPip: VideoPipHost?

final class PipWindow: LoomLinuxWindow {
    var onEvent: ((LoomInputEvent) -> Bool)?
    var onCloseRequest: (() -> Void)?

    override func closeRequested() { onCloseRequest?() }
    override func sendEvent(_ event: LoomInputEvent) {
        if onEvent?(event) != true { super.sendEvent(event) }
        LoomTransaction.flush()
    }
}

/// The picture fills the window, the controls lie over it.
final class PipRootView: LoomCoreView {
    let picture: ViewerVideoLayer, controls: LoomView
    var onSize: ((CGSize) -> Void)?

    init(picture: ViewerVideoLayer, controls: LoomView) {
        self.picture = picture
        self.controls = controls
        super.init(frame: .zero)
        layer?.backgroundColor = LoomCGColor(red: 0, green: 0, blue: 0, alpha: 1)
        layer?.addSublayer(picture.layer)
        addSubview(controls)
    }
    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        picture.layer.frame = CGRect(origin: .zero, size: newSize)
        controls.frame = CGRect(origin: .zero, size: newSize)
        onSize?(newSize)
    }
}

final class VideoPipHost {
    /// What desktops and their extensions know such windows by, so it is not translated: on Wayland their rules can keep it on top.
    static let title = "Picture in picture"
    /// How near to an edge the pointer resizes.
    static let grip: CGFloat = 8

    private let app: AppContext, viewer: MediaViewer
    private(set) var pip: MediaPip?
    private(set) var window: PipWindow?
    private var controls: LoomView?
    private var pressed: CGPoint?
    /// The desktop has the window in its hands.
    private var isDragged = false
    private var shaping = 0

    init(_ app: AppContext, _ viewer: MediaViewer) {
        self.app = app
        self.viewer = viewer
        FullScreen.others.insert(Self.title)
    }

    private var raw: UnsafeMutableRawPointer? { FullScreen.pointer(titled: Self.title) }
    private var screen: CGRect {
        var (x, y, w, h): (Int32, Int32, Int32, Int32) = (0, 0, 0, 0)
        return alkudesktop_screen(raw ?? FullScreen.pointer(titled: nil), &x, &y, &w, &h) == 0 ? CGRect(x: Double(x), y: Double(y), width: Double(w), height: Double(h)) : CGRect(x: 0, y: 0, width: 1920, height: 1080)
    }

    func open(_ pip: MediaPip) {
        close()
        let libraries = Screens.declarations(["ui", "motion", "galleryVideo"])
        pip.install(into: libraries)
        guard let controls = try? app.makeView("gallery.video", libraries: libraries) else { print("alkugram: pip: the controls do not compile"); pip.close(); return }
        controls.passesThroughUnpainted = true
        let screen = screen, size = MediaPip.size(pip.videoSize, screen: screen.size), least = MediaPip.leastSize(pip.videoSize)
        let window = PipWindow(title: Self.title, size: size)
        window.contentMinSize = least
        let root = PipRootView(picture: pip.layer, controls: controls)
        root.onSize = { [weak self, weak window] size in
            guard let self, let window else { return }
            let scale = window.backingScaleFactor
            self.pip?.pixelSize = CGSize(width: size.width * scale, height: size.height * scale)
            self.reshape(size)
        }
        window.contentView = root
        window.onCloseRequest = { [weak self] in self?.close() }
        window.onEvent = { [weak self] in self?.event($0) ?? false }
        // After the click that asked for it.
        pip.onClose = { DispatchQueue.main.async { [weak self] in self?.close(); LoomTransaction.flush() } }
        pip.onExpand = { DispatchQueue.main.async { [weak self] in self?.expand(); LoomTransaction.flush() } }
        (self.pip, self.window, self.controls) = (pip, window, controls)
        if let raw { gtk_window_set_decorated(raw.assumingMemoryBound(to: GtkWindow.self), 0) }
        window.show()
        LoomTransaction.flush()
        // Once the window manager has it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak window] in
            guard let self, let window, window === self.window else { return }
            let above = alkudesktop_keep_above(self.raw) == 0
            let placed = alkudesktop_move(self.raw, Int32(screen.maxX - size.width - 30), Int32(screen.minY + 50)) == 0
            print("alkugram: pip: \(Int(size.width))×\(Int(size.height)), \(above ? "above the others" : "not kept above"), \(placed ? "in the corner" : "where the desktop put it")")
            if FullScreen.isWayland, !LocalSettings.shared.bool("pip.told") {
                LocalSettings.shared.set("pip.told", true)
                self.app.modals.toast(self.app.strings.language.hasPrefix("ru")
                    ? "Wayland не позволяет программам держать своё окно поверх других. Включите это в меню окна (Alt+Пробел)."
                    : "Wayland does not let an app keep its window above the others. Turn that on in the window's menu (Alt+Space).")
            }
        }
    }

    func close() {
        guard let pip else { return }
        leave()
        pip.close()
        print("alkugram: pip: closed")
    }

    private func leave() {
        let old = window
        (pip, window, controls, pressed, isDragged) = (nil, nil, nil, nil, false)
        old?.close()
    }

    /// Back to the viewer, over the chat, in the main window.
    func expand() {
        guard let pip else { return }
        leave()
        app.window.show()
        viewer.open(pip)
    }

    /// While the window asks for the passcode nothing of a chat may show.
    func setHidden(_ hidden: Bool) {
        guard let pip, let raw else { return }
        if hidden { pip.pause() }
        gtk_widget_set_visible(raw.assumingMemoryBound(to: GtkWidget.self), hidden ? 0 : 1)
        if !hidden { window?.show() }
    }

    // MARK: - The pointer

    /// GdkSurfaceEdge of a place, -1 inside.
    static func edge(_ p: CGPoint, in size: CGSize) -> Int32 {
        let left = p.x < grip, right = p.x > size.width - grip, top = p.y < grip, bottom = p.y > size.height - grip
        switch (left, right, top, bottom) {
        case (true, _, true, _): return 0
        case (_, true, true, _): return 2
        case (true, _, _, true): return 5
        case (_, true, _, true): return 7
        case (_, _, true, _): return 1
        case (true, _, _, _): return 3
        case (_, true, _, _): return 4
        case (_, _, _, true): return 6
        default: return -1
        }
    }

    private static let buttons = ["pipPlayOrPause", "pipClose", "pipExpand", "pipVolumeToggle", "pipVolumeSlider", "pipProgress"]
    private func isControl(_ p: CGPoint) -> Bool {
        guard let controls, pip?.controlsHidden == false else { return false }
        return Self.buttons.contains { id in controls.element(id: id).map { controls.absoluteFrame($0).insetBy(dx: -3, dy: -3).contains(p) } ?? false }
    }

    /// Whether the window itself takes an event: a drag moves it, by an edge resizes it, two clicks close it.
    private func event(_ event: LoomInputEvent) -> Bool {
        guard let window, let pip else { return false }
        let p = event.locationInWindow, size = window.contentSize
        switch event.type {
        case .mouseExited:
            if pressed == nil { pip.controlsHidden = true }
            return false
        case .mouseMoved:
            pressed = nil
            if isDragged { isDragged = false; settle() }
            pip.controlsHidden = false
            let edge = Self.edge(p, in: size)
            guard edge >= 0 else { return false }
            window.cursor = [.resizeNorthWestSouthEast, .resizeUpDown, .resizeNorthEastSouthWest, .resizeLeftRight, .resizeLeftRight, .resizeNorthEastSouthWest, .resizeUpDown, .resizeNorthWestSouthEast][Int(edge)]
            return true
        case .leftMouseDown:
            pip.controlsHidden = false
            let edge = Self.edge(p, in: size)
            if edge >= 0 {
                isDragged = alkudesktop_drag(raw, edge, p.x, p.y) == 0
                return true
            }
            guard !isControl(p) else { return false }
            if event.clickCount == 2 { pip.onClose?(); return true }
            pressed = p
            return true
        case .leftMouseDragged:
            guard let from = pressed else { return isDragged }
            guard hypot(p.x - from.x, p.y - from.y) > 3 else { return true }
            pressed = nil
            isDragged = alkudesktop_drag(raw, -1, from.x, from.y) == 0
            return true
        case .leftMouseUp:
            let took = pressed != nil || isDragged
            pressed = nil
            if isDragged { isDragged = false; settle() }
            return took
        default: return false
        }
    }

    /// The desktop let go of it: not outside the screen (X11).
    private func settle() {
        guard let window else { return }
        var (x, y): (Int32, Int32) = (0, 0)
        guard alkudesktop_place(raw, &x, &y) == 0 else { return }
        let frame = CGRect(origin: CGPoint(x: Double(x), y: Double(y)), size: window.contentSize), to = MediaPip.corner(frame, screen: screen)
        if to != frame.origin { _ = alkudesktop_move(raw, Int32(to.x), Int32(to.y)) }
    }

    /// Half a second after the last change the window gets the video's shape back (GTK 4 cannot ask for one while it is resized).
    private func reshape(_ size: CGSize) {
        shaping += 1
        let count = shaping
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.shaping == count, let pip = self.pip, let window = self.window else { return }
            let wanted = MediaPip.shaped(size, pip.videoSize, screen: self.screen.size)
            if abs(wanted.width - size.width) > 1 || abs(wanted.height - size.height) > 1 { window.setContentSize(wanted) }
        }
    }

    // MARK: - Checks

    func click(_ id: String) -> Bool {
        guard let window, let controls, let pip else { return false }
        pip.controlsHidden = false
        LoomTransaction.flush()
        guard let element = controls.element(id: id) else { return false }
        let frame = controls.absoluteFrame(element), p = CGPoint(x: frame.midX, y: frame.midY)
        print("alkugram: click \(id) at \(Int(p.x)),\(Int(p.y)) of the small window")
        for type in [LoomInputEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            window.sendEvent(LoomInputEvent(type: type, locationInWindow: p, timestamp: ProcessInfo.processInfo.systemUptime, window: window))
        }
        return true
    }

    func shot(_ path: String) {
        guard let window, let pip, let canvas = window.snapshot() else { print("alkugram: pip: no window to take"); return }
        try? Data(canvas.png()).write(to: URL(fileURLWithPath: path))
        print("alkugram: pip: \(path), \(pip.isPlaying ? "playing" : "paused") at \(String(format: "%.1f", pip.position)) s")
        fflush(stdout)
    }
}

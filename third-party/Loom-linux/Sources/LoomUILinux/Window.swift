import Foundation
import LoomGeometry
import LoomLinux
import LoomLinuxGtk
import LoomPlatform
import LoomUICore
import LoomUI

open class LoomLinuxWindow: LoomWindow {
    public private(set) static var windows: [LoomLinuxWindow] = []
    public static var lastWindowClosed: (() -> Void)?

    let native: NativeWindow
    let isPopup: Bool
    private weak var owner: LoomLinuxWindow?
    private let root = LoomCoreLayer()
    private let input: LoomLinuxTextInput
    private var isFinished = false
    private var needsFrame = true
    /// When the last step of a running resize was drawn.
    private var resizeDrawn: Double?
    private var skipsTickAfterResize = false
    /// How long after its last step a resize counts as over: GTK tells neither its start nor its end.
    private static let resizeRest = 0.2
    private var dustMoves = false
    private var dustDrawn = 0.0
    private var wasAnimating = false
    private var pressTarget: LoomCoreView?
    private var hovered: [LoomCoreView] = []
    private var gestureTarget: LoomCoreView?
    private var scrollPhase = false
    private var links: [Link] = []
    var editMenu: LoomMenuPresenter?
    private var dropContent: LoomDropContent?
    private weak var dropDestination: (any LoomDropDestination)?
    public private(set) var frames = 0
    private var frameReport = (start: 0.0, frames: 0)
    private var backdropReport = (drawn: 0, kept: 0)
    private static let reportsFrames = ProcessInfo.processInfo.environment["LOOM_LINUX_FPS"] != nil

    public init(title: String, size: CGSize) {
        LoomLinuxDisplay.shared.start()
        native = NativeWindow(title: title, width: Int(size.width), height: Int(size.height))
        owner = nil
        isPopup = false
        input = LoomLinuxTextInput(native: native)
        super.init(backingScaleFactor: CGFloat(max(1, native.scale)))
        setUp(size: size)
    }

    private init(popupOver owner: LoomLinuxWindow) {
        native = NativeWindow(popupOver: owner.native)
        self.owner = owner
        isPopup = true
        input = LoomLinuxTextInput(native: native)
        super.init(backingScaleFactor: CGFloat(max(1, native.scale)))
        setUp(size: CGSize(width: 1, height: 1))
    }

    private func setUp(size: CGSize) {
        root.isGeometryFlipped = true
        root.isHostRoot = true
        withoutActions {
            root.contentsScale = backingScaleFactor
            root.frame = CGRect(origin: .zero, size: size)
        }
        frame = CGRect(origin: .zero, size: size)
        isVisible = false
        textInput = input
        showToolTip = { [native] text in native.setTooltip(text.isEmpty ? nil : text) }
        changeToolTip = { [native] text in native.setTooltip(text.isEmpty ? nil : text) }
        frameLink = { [weak self] handler in
            let link = Link(handler)
            self?.links.append(link)
            self?.wake()
            return link
        }
        native.onChange = { [weak self] change in self?.changed(change) }
        native.onCloseRequest = { [weak self] in
            self?.closeRequested()
            return true
        }
        native.onPointer = { [weak self] event in self?.pointer(event) }
        native.onScroll = { [weak self] event in self?.scroll(event) }
        native.onKey = { [weak self] event in self?.key(event) ?? false }
        native.onTick = { [weak self] time in self?.tick(time) ?? false }
        input.window = self
        if isPopup {
            canBecomeKey = false
        } else {
            makePopup = { [weak self] in
                guard let self, self.native.isOpen else { return nil }
                return LoomLinuxWindow(popupOver: self)
            }
            registerDrops = { [weak self] in self?.native.acceptDrops() }
            native.onDrop = { [weak self] event in self?.drop(event) ?? false }
            showEditMenu = { [weak self] commands, point in
                self?.showEditMenu(commands, at: point) ?? []
            }
            workArea = { [weak self] point in
                guard let self else { return .infinite }
                return Self.workArea(around: point, window: CGRect(origin: self.frame.origin, size: self.contentSize), monitor: self.native.monitorSize.map { CGSize(width: $0.width, height: $0.height) })
            }
        }
        Self.windows.append(self)
    }

    static func workArea(around point: CGPoint, window: CGRect, monitor: CGSize?) -> CGRect {
        guard let monitor, monitor.width >= window.width, monitor.height >= window.height else { return window }
        let x = min(max(point.x - monitor.width / 2, window.maxX - monitor.width), window.minX)
        let y = min(max(point.y - monitor.height / 2, window.maxY - monitor.height), window.minY)
        return CGRect(x: x, y: y, width: monitor.width, height: monitor.height)
    }

    public var contentSize: CGSize {
        CGSize(width: CGFloat(native.width), height: CGFloat(native.height))
    }

    public var isOpen: Bool { native.isOpen }

    public func show() {
        native.show()
        isVisible = true
        scaleChanged()
        wake()
    }

    public func setTitle(_ title: String) {
        native.setTitle(title)
    }

    public func setContentSize(_ size: CGSize) {
        native.setSize(width: Int(size.width), height: Int(size.height))
    }

    public var contentMinSize: CGSize = .zero {
        didSet { native.setMinimumSize(width: Int(contentMinSize.width), height: Int(contentMinSize.height)) }
    }

    open func closeRequested() {
        close()
    }

    public func close() {
        guard !isFinished else { return }
        isFinished = true
        Self.windows.removeAll { $0 === self }
        post(Self.willCloseNotification)
        isVisible = false
        isKeyWindow = false
        contentView = nil
        input.close()
        pressTarget = nil
        gestureTarget = nil
        hovered = []
        links = []
        native.close()
        if !isPopup, !Self.windows.contains(where: { !$0.isPopup }) { Self.lastWindowClosed?() }
    }

    open override var contentView: LoomCoreView? {
        get { super.contentView }
        set {
            guard newValue !== super.contentView else { return }
            withoutActions { super.contentView?.layer?.removeFromSuperlayer() }
            super.contentView = newValue
            guard let newValue, let layer = newValue.layer else { return }
            withoutActions { root.addSublayer(layer) }
            newValue.frame = CGRect(origin: .zero, size: contentSize)
            wake()
        }
    }

    open override var mouseLocationOutsideOfEventStream: CGPoint {
        get { CGPoint(x: native.pointer.x, y: native.pointer.y) }
        set {}
    }

    open override var cursor: LoomCursor {
        didSet { if cursor != oldValue { native.setCursor(cursor.cssName) } }
    }

    static func committed() {
        for window in windows { window.wake() }
    }

    private func wake() {
        needsFrame = true
        if native.isOpen, isVisible { native.ticking = true }
    }

    private func changed(_ change: Change) {
        switch change {
        case .resized:
            let size = contentSize
            let grew = size != frame.size
            let live = grew && !isPopup && isVisible && frames > 0
            if live {
                inLiveResize = true
                resizeDrawn = LoomCACurrentMediaTime()
            }
            frame.size = size
            withoutActions { root.frame = CGRect(origin: .zero, size: size) }
            contentView?.frame = CGRect(origin: .zero, size: size)
            LoomTransaction.flush()
            wake()
            // GTK commits this size at the end of the frame clock's cycle, whose tick is over already: a frame left to the
            // next tick would show the old size's layout in the new window, a step behind at every step of a drag.
            if grew { drawResized(live: live) }
        case .scaled:
            scaleChanged()
            LoomTransaction.flush()
            wake()
        case .focused(let focused):
            isKeyWindow = focused
            if focused { LoomLinuxDisplay.shared.refreshClipboard() } else { dropToolTip() }
        }
    }

    private func scaleChanged() {
        let scale = CGFloat(max(1, native.scale))
        guard scale != backingScaleFactor else { return }
        backingScaleFactor = scale
        withoutActions { root.contentsScale = scale }
    }

    private func drawResized(live: Bool) {
        guard isVisible, native.isMapped else { return }
        let now = LoomCACurrentMediaTime()
        LoomCoreLayer.advanceAnimations(to: now)
        needsFrame = false
        draw()
        if live {
            resizeDrawn = LoomCACurrentMediaTime()
            skipsTickAfterResize = true
        }
    }

    private func tick(_ time: Double) -> Bool {
        let now = LoomCACurrentMediaTime()
        if let drawn = resizeDrawn, now - drawn > Self.resizeRest {
            resizeDrawn = nil
            inLiveResize = false
            LoomTransaction.flush()
        }
        if !links.isEmpty {
            let current = links
            for link in current where link.isValid { link.handler(now, now + 1.0 / 60) }
            links.removeAll { !$0.isValid }
            LoomTransaction.flush()
        }
        LoomCoreLayer.advanceAnimations(to: now)
        let animating = LoomCoreLayer.nextAnimationEvent(after: now) != nil
        // The next step of a drag is laid out in this same cycle and draws everything itself; without one the tick after draws.
        if skipsTickAfterResize {
            skipsTickAfterResize = false
            wasAnimating = wasAnimating || animating
            return true
        }
        let dusty = dustMoves && now - dustDrawn >= 1 / LoomCoreEmitterLayer.dustFrameRate
        if needsFrame || animating || wasAnimating || dusty {
            needsFrame = false
            draw()
        }
        wasAnimating = animating
        return animating || !links.isEmpty || needsFrame || dustMoves || resizeDrawn != nil
    }

    private func draw() {
        LoomCoreEmitterLayer.drewMovingDust = false
        defer {
            dustMoves = LoomCoreEmitterLayer.drewMovingDust
            dustDrawn = LoomCACurrentMediaTime()
        }
        if Self.usesGPU {
            guard let node = composite() else { return }
            native.present(node)
        } else {
            guard let canvas = snapshot() else { return }
            native.present(canvas)
        }
        frames += 1
        if Self.reportsFrames {
            let now = LoomCACurrentMediaTime()
            if frameReport.start == 0 { frameReport = (now, frames) }
            if now - frameReport.start >= 1 {
                FileHandle.standardError.write(Data("loomlinux: \(frames - frameReport.frames) frames in \(String(format: "%.2f", now - frameReport.start)) s, backdrops \(scene.backdropsDrawn - backdropReport.drawn) drawn \(scene.backdropsKept - backdropReport.kept) kept\n".utf8))
                frameReport = (now, frames)
                backdropReport = (scene.backdropsDrawn, scene.backdropsKept)
            }
        }
    }

    /// Whether frames are composited by GTK's GPU renderer from per-layer textures, as Core Animation does, or
    /// drawn whole by the software canvas. Set LOOM_LINUX_RENDERER=software for the latter.
    public static var usesGPU = ProcessInfo.processInfo.environment["LOOM_LINUX_RENDERER"] != "software"

    let scene = LoomLinuxScene()

    func composite() -> Node? {
        scene.build(root, scale: CGFloat(max(1, native.scale)), size: contentSize) { [native] node, area, scale in
            native.texture(of: node, in: area, scale: scale)
        }
    }

    /// The kind of renderer GTK draws this window with once it is shown, such as GskGLRenderer.
    public var renderer: String? { native.renderer }

    /// The frame as the GPU path composites it, drawn offscreen: what `snapshot()` is for the software path.
    public func compositedSnapshot() -> Bitmap? {
        let scale = CGFloat(max(1, native.scale))
        let width = Int((contentSize.width * scale).rounded()), height = Int((contentSize.height * scale).rounded())
        guard width > 0, height > 0, let node = LoomLinuxScene().build(root, scale: scale, size: contentSize, render: { node, area, scale in
            node.texture(of: area, scale: scale)
        }) else { return nil }
        return node.render(width: width, height: height, scale: Double(scale))
    }

    public func snapshot() -> Canvas? {
        let scale = CGFloat(max(1, native.scale))
        let width = Int((contentSize.width * scale).rounded()), height = Int((contentSize.height * scale).rounded())
        guard width > 0, height > 0 else { return nil }
        let context = LoomGraphicsContext(width: width, height: height)
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        root.render(in: context, presented: true)
        return context.makeImage().flatMap(LoomDrawingReplay.canvas(for:))
    }

    private func withoutActions(_ change: () -> Void) {
        LoomTransaction.begin()
        LoomTransaction.setDisableActions(true)
        change()
        LoomTransaction.commit()
    }

    private func event(_ type: LoomInputEvent.EventType, _ x: Double, _ y: Double, _ modifiers: Modifiers) -> LoomInputEvent {
        LoomInputEvent(
            type: type,
            locationInWindow: CGPoint(x: x, y: y),
            timestamp: ProcessInfo.processInfo.systemUptime,
            window: self,
            modifierFlags: LoomInputEvent.ModifierFlags(modifiers)
        )
    }

    private func pointer(_ input: PointerEvent) {
        var buttons = 0
        if input.modifiers.contains(.button1) { buttons |= 1 }
        if input.modifiers.contains(.button3) { buttons |= 2 }
        switch input.kind {
        case .pressed:
            pressedMouseButtons = buttons | (input.button == 1 ? 1 : input.button == 3 ? 2 : 0)
            guard input.button == 1 || input.button == 3 else { return }
            let event = event(input.button == 1 ? .leftMouseDown : .rightMouseDown, input.x, input.y, input.modifiers)
            event.clickCount = max(1, input.clicks)
            sendEvent(event)
        case .released:
            pressedMouseButtons = buttons & ~(input.button == 1 ? 1 : input.button == 3 ? 2 : 0)
            guard input.button == 1 else { return }
            let event = event(.leftMouseUp, input.x, input.y, input.modifiers)
            event.clickCount = max(1, input.clicks)
            sendEvent(event)
        case .moved, .entered:
            pressedMouseButtons = buttons
            sendEvent(event(buttons & 1 != 0 ? .leftMouseDragged : .mouseMoved, input.x, input.y, input.modifiers))
        case .left:
            sendEvent(event(.mouseExited, input.x, input.y, input.modifiers))
        }
    }

    func scroll(_ input: ScrollEvent) {
        scroll(input, at: CGPoint(x: native.pointer.x, y: native.pointer.y))
    }

    func scroll(_ input: ScrollEvent, at point: CGPoint) {
        switch input.kind {
        case .began:
            scrollPhase = false
        case .scrolled:
            let event = event(.scrollWheel, point.x, point.y, input.modifiers)
            event.scrollingDeltaX = -input.dx
            event.scrollingDeltaY = -input.dy
            event.hasPreciseScrollingDeltas = input.precise
            if !input.precise, input.dx == 0, input.modifiers.contains(.shift) {
                event.scrollingDeltaX = -input.dy
                event.scrollingDeltaY = 0
            }
            if input.precise {
                event.phase = scrollPhase ? .changed : .began
                scrollPhase = true
                if event.phase == .began { gestureTarget = contentView?.hitTest(event.locationInWindow) }
            }
            sendEvent(event)
            if !input.precise { gestureTarget = nil }
        case .ended:
            guard scrollPhase else { return }
            scrollPhase = false
            let event = event(.scrollWheel, point.x, point.y, input.modifiers)
            event.phase = .ended
            sendEvent(event)
            gestureTarget = nil
        case .decelerate:
            break
        }
    }

    private func key(_ input: KeyEvent) -> Bool {
        let code = LoomLinuxKeyMap.code(keyval: input.keyval, keycode: input.keycode)
        guard !LoomLinuxKeyMap.isModifier(input.keyval) else { return false }
        let point = native.pointer
        let event = event(input.down ? .keyDown : .keyUp, point.x, point.y, input.modifiers)
        event.keyCode = code
        event.modifierFlags.formUnion(LoomLinuxKeyMap.flags(of: code))
        let named = LoomLinuxKeyMap.characters(of: code)
        event.characters = named ?? input.text
        event.charactersIgnoringModifiers = named ?? LoomLinuxKeyMap.latin(code, input.plain)
        sendEvent(event)
        return true
    }

    open func sendEvent(_ event: LoomInputEvent) {
        guard let event = LoomInputEvent.filter(event) else { return }
        currentEvent = event
        let point = event.locationInWindow
        switch event.type {
        case .leftMouseDown:
            guard let view = contentView?.hitTest(point) else { return }
            if view.acceptsFirstResponder { makeFirstResponder(view) }
            pressTarget = view
            view.mouseDown(with: event)
        case .leftMouseDragged:
            pressTarget?.mouseDragged(with: event)
        case .leftMouseUp:
            let view = pressTarget
            pressTarget = nil
            view?.mouseUp(with: event)
            let moved = LoomInputEvent(type: .mouseMoved, locationInWindow: point, timestamp: event.timestamp, window: self, modifierFlags: event.modifierFlags)
            hover(at: contentView?.bounds.contains(point) == true ? point : nil, with: moved)
        case .rightMouseDown:
            contentView?.hitTest(point)?.rightMouseDown(with: event)
        case .mouseMoved:
            hover(at: point, with: event)
        case .mouseExited:
            hover(at: nil, with: event)
        case .scrollWheel:
            (gestureTarget ?? contentView?.hitTest(point))?.scrollWheel(with: event)
        case .magnify:
            (gestureTarget ?? contentView?.hitTest(point))?.magnify(with: event)
        case .rotate:
            (gestureTarget ?? contentView?.hitTest(point))?.rotate(with: event)
        case .keyDown:
            dropToolTip()
            keyTarget?.keyDown(with: event)
        case .keyUp:
            keyTarget?.keyUp(with: event)
        }
        LoomTransaction.flush()
    }

    private var keyTarget: LoomResponder? {
        firstResponder === self ? contentView : firstResponder
    }

    private func hover(at point: CGPoint?, with event: LoomInputEvent) {
        var under: [LoomCoreView] = []
        let hit = point.flatMap { contentView?.hitTest($0) }
        var view = hit
        while let current = view {
            if current.tracksPointer { under.append(current) }
            view = current.superview
        }
        let left = hovered.filter { old in !under.contains { $0 === old } }
        hovered = under
        for view in left { view.mouseExited(with: event) }
        for view in under { view.mouseMoved(with: event) }
        if let point, hit?.window === self {
            moveToolTip(to: point, over: hit)
        } else {
            dropToolTip()
        }
    }

    func drop(_ input: DropEvent) -> Bool {
        let point = CGPoint(x: input.x, y: input.y)
        let content = LoomDropContent(files: input.files, text: input.text, hasText: input.hasText, hasImage: input.hasImage)
        defer { LoomTransaction.flush() }
        switch input.kind {
        case .entered:
            leaveDrop()
            dropContent = content
            return moveDrop(to: point)
        case .moved:
            if let current = dropContent, current.files.isEmpty, current.text.isEmpty, !input.files.isEmpty || !input.text.isEmpty {
                dropDestination?.dropLeft()
                dropDestination = nil
                dropContent = content
            }
            return moveDrop(to: point)
        case .dropped:
            if dropContent == nil || !input.files.isEmpty || !input.text.isEmpty { dropContent = content }
            guard moveDrop(to: point), let dropContent, let dropDestination else {
                leaveDrop()
                return false
            }
            self.dropContent = nil
            self.dropDestination = nil
            return dropDestination.drop(dropContent, at: point)
        case .left:
            leaveDrop()
            return false
        }
    }

    private func moveDrop(to point: CGPoint) -> Bool {
        guard let dropContent else { return false }
        var view = contentView?.hitTest(point)
        while let current = view, !(current is any LoomDropDestination) { view = current.superview }
        let destination = view as? any LoomDropDestination
        if destination !== dropDestination { dropDestination?.dropLeft() }
        dropDestination = destination
        return destination?.dropMoved(dropContent, at: point) ?? false
    }

    private func leaveDrop() {
        dropContent = nil
        dropDestination?.dropLeft()
        dropDestination = nil
    }

    final class Link: LoomFrameLink {
        let handler: (Double, Double) -> Void
        private(set) var isValid = true

        init(_ handler: @escaping (Double, Double) -> Void) {
            self.handler = handler
        }

        func invalidate() {
            isValid = false
        }
    }
}

extension LoomLinuxWindow: LoomPopup {
    package var popupWindow: LoomCoreWindow { self }

    package func place(_ frame: CGRect, body: CGRect) {
        let base = owner?.frame.origin ?? .zero
        let origin = CGPoint(x: frame.minX - base.x, y: frame.minY - base.y)
        let size = CGSize(width: max(1, frame.width.rounded(.up)), height: max(1, frame.height.rounded(.up)))
        self.frame = CGRect(origin: frame.origin, size: size)
        withoutActions { root.frame = CGRect(origin: .zero, size: size) }
        contentView?.frame = CGRect(origin: .zero, size: size)
        native.place(x: Double(origin.x), y: Double(origin.y), width: Int(size.width), height: Int(size.height))
        wake()
    }

    package func present() {
        guard owner?.isVisible == true, !isVisible else { return }
        show()
    }
}

final class LoomLinuxTextInput: LoomTextInputLink {
    let native: NativeWindow
    weak var window: LoomLinuxWindow?
    private weak var client: (any LoomTextInputClient)?
    private var composition: NSRange?

    init(native: NativeWindow) {
        self.native = native
        native.onCommit = { [weak self] text in self?.commit(text) }
        native.onPreedit = { [weak self] text, cursor in self?.preedit(text, cursor) }
    }

    func focus(_ client: (any LoomTextInputClient)?) {
        guard client !== self.client else { return }
        if self.client != nil { endComposition() }
        self.client = client
        native.textInput = client != nil
        changed()
    }

    func changed() {
        guard let client else { return }
        let bounds = client.inputBounds(NSRange(location: client.inputHead, length: 0))
        native.setCaret(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height)
    }

    func endComposition() {
        guard composition != nil else { return }
        native.resetComposition()
        composition = nil
        client?.composeInput(nil, target: nil)
    }

    func close() {
        client = nil
        composition = nil
        native.textInput = false
    }

    private var selection: NSRange {
        guard let client else { return NSRange() }
        let start = min(client.inputAnchor, client.inputHead), end = max(client.inputAnchor, client.inputHead)
        return NSRange(location: start, length: end - start)
    }

    func commit(_ text: String) {
        guard let client else { return }
        let range = composition ?? selection
        let length = text.utf16.count
        if composition != nil {
            composition = nil
            client.composeInput(nil, target: nil)
        }
        client.replaceInput(range, with: text, selecting: NSRange(location: range.location + length, length: 0))
        LoomTransaction.flush()
    }

    func preedit(_ text: String, _ cursor: Int) {
        guard let client else { return }
        let range = composition ?? selection
        let length = text.utf16.count
        client.replaceInput(range, with: text, selecting: NSRange(location: range.location + cursor, length: 0))
        if length == 0 {
            composition = nil
            client.composeInput(nil, target: nil)
        } else {
            let composed = NSRange(location: range.location, length: length)
            composition = composed
            client.composeInput(composed, target: nil)
        }
        changed()
        LoomTransaction.flush()
    }
}

extension LoomInputEvent.ModifierFlags {
    init(_ modifiers: Modifiers) {
        self = []
        if modifiers.contains(.shift) { insert(.shift) }
        if modifiers.contains(.control) { insert(.command) }
        if modifiers.contains(.alt) { insert(.option) }
        if modifiers.contains(.superKey) { insert(.control) }
        if modifiers.contains(.capsLock) { insert(.capsLock) }
    }
}

extension LoomCursor {
    var cssName: String {
        switch self {
        case .arrow, .disappearingItem: return "default"
        case .contextualMenu: return "context-menu"
        case .dragCopy: return "copy"
        case .dragLink: return "alias"
        case .iBeam: return "text"
        case .iBeamVertical: return "vertical-text"
        case .crosshair: return "crosshair"
        case .resizeNorthWestSouthEast: return "nwse-resize"
        case .resizeNorthEastSouthWest: return "nesw-resize"
        case .resizeLeftRight: return "ew-resize"
        case .resizeLeft: return "w-resize"
        case .resizeRight: return "e-resize"
        case .resizeUpDown: return "ns-resize"
        case .resizeUp: return "n-resize"
        case .resizeDown: return "s-resize"
        case .openHand: return "grab"
        case .closedHand: return "grabbing"
        case .operationNotAllowed: return "not-allowed"
        case .pointingHand: return "pointer"
        }
    }
}

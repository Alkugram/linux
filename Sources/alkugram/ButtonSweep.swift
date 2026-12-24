import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import LoomUILinux

/// Looks for dead buttons: presses everything on screen that has a press action, with the pointer events GTK would send.
/// Demo mode only; `scripts/linux/sweep.sh` runs it over the screens of `scripts/linux/sweep-screens.txt` (docs/buttons.md).
///
///     --sweep dry    presses each element at its centre, near its four edges and with a hand that shakes a little, and
///                    says whether its own action would have run. The actions themselves are held back.
///     --sweep live   presses each one for real and says when nothing on screen changed and nothing was sent.
///                    `--sweep-from <n>` goes on at the n-th; exit code 75 asks for that (the screen could not be put back).
///     --sweep-seen <file>   elements already pressed on other screens, which are left out (and added)
///
/// Findings are lines that start with "sweep:". The history's own drawing (chat.history.list.drawn) takes its presses
/// in Swift (HistoryClicks), so its places are pressed in the live sweep only.
final class ButtonSweep {
    nonisolated(unsafe) private static var diagnostics: LoomDiagnostics?
    nonisolated(unsafe) private static var names: [String: String] = [:]
    private static func key(_ d: Document) -> String { "\(d.title)|\(d.nodes.count)|\(d.actions.count)|\(d.functions.count)|\(d.exprs.count)" }

    /// Before the first view is made: a runtime takes the thread's diagnostics (LoomDiagnostics.withRecording) when it starts.
    static func prepare() {
        guard arguments.contains("--sweep") else { return }
        let own = LoomDiagnostics()
        diagnostics = own
        Thread.current.threadDictionary["LoomDiagnostics.current"] = own
        Screens.onCompile = { names[key($1)] = $0 }
    }

    struct Target {
        let view: LoomView, element: Element, window: LoomLinuxWindow
        /// What is seen of it, in its window.
        let rect: CGRect
        /// All of it, seen or not.
        let frame: CGRect
        let key: String
        let hit: String?
    }

    let app: AppContext
    init(_ app: AppContext) { self.app = app }

    func run(_ mode: String) -> Int32 {
        LoomTransaction.flush()
        return MainActor.assumeIsolated { mode == "live" ? live() : dry() }
    }

    // MARK: What is on screen

    private func document(_ view: LoomView) -> String { Self.names[Self.key(view.runtime.document)] ?? view.runtime.document.title }
    private func isHistory(_ view: LoomView) -> Bool { view.runtime.document.functions.contains("chatHistoryDrawn.presentation") }
    private func hasTabGroup(_ view: LoomView) -> Bool { view.runtime.document.meta["tabGroup"] != nil }

    private func pressable(_ e: Element) -> Bool {
        let s = e.style
        guard !s.disabled else { return false }
        switch e.kind {
        case .toggle: return s.binding != nil || s.onTap != nil || s.onChange != nil
        case .button: return true
        case .slider, .segments, .textField, .searchField: return false
        default: return s.onTap != nil || s.onLongPress != nil
        }
    }
    /// Has the look of something to press.
    private func looksPressable(_ e: Element) -> Bool {
        let s = e.style
        return s.hoverColor != nil || s.pressColor != nil || s.cursor == "pointer" || s.cursor == "pointingHand"
    }

    private func children(_ e: Element) -> [Element] { e.lazyRows.map { $0.compactMap { $0 } } ?? e.children }

    private func views() -> [(LoomView, LoomLinuxWindow)] {
        var found: [(LoomView, LoomLinuxWindow)] = []
        for window in LoomLinuxWindow.windows where window.isVisible || window === app.window {
            func visit(_ view: LoomCoreView) {
                if view.isHidden { return }
                if let loom = view as? LoomView { found.append((loom, window)) }
                view.subviews.forEach(visit)
            }
            window.contentView.map(visit)
        }
        return found
    }

    private func walk(_ view: LoomView, _ window: LoomLinuxWindow, _ body: (Element, CGRect, _ inPressable: Bool) -> Void) {
        let bounds = window.contentView?.bounds ?? .zero
        func visit(_ e: Element, _ clip: CGRect, _ inside: Bool) {
            if e.style.hidden || e.style.opacity <= 0.01 || e.isInactiveAlternative { return }
            var clip = clip, inside = inside
            if !e.kind.isTransparent {
                let own = view.rect(of: e), frame = view.convert(own, to: nil)
                if e.kind.isScroll || e.style.clip { clip = clip.intersection(frame) }
                if clip.isNull || clip.isEmpty { return }
                let seen = frame.intersection(clip)
                if !seen.isNull, seen.width > 1, seen.height > 1 { body(e, seen, inside) }
                if pressable(e) { inside = true }
            }
            for child in children(e) { visit(child, clip, inside) }
        }
        visit(view.runtime.root, bounds.intersection(view.convert(view.bounds, to: nil)), false)
    }

    private func label(_ e: Element) -> String {
        if !e.style.id.isEmpty { return e.style.id }
        var text = ""
        func find(_ x: Element) { if text.isEmpty { text = x.style.text.isEmpty ? x.style.accessibilityLabel : x.style.text }; if text.isEmpty { x.children.forEach(find) } }
        find(e)
        return "\(e.kind)#\(e.node)" + (text.isEmpty ? "" : "“\(text.prefix(30))”")
    }

    private func targets(history: Bool) -> [Target] {
        var found: [Target] = [], counts: [String: Int] = [:]
        func add(_ view: LoomView, _ window: LoomLinuxWindow, _ e: Element, _ rect: CGRect, _ name: String, _ hit: String? = nil) {
            let base = document(view) + "/" + name
            counts[base, default: 0] += 1
            found.append(Target(view: view, element: e, window: window, rect: rect, frame: view.convert(view.rect(of: e), to: nil), key: base + (counts[base]! > 1 ? " (\(counts[base]!))" : ""), hit: hit))
        }
        for (view, window) in views() {
            if isHistory(view) {
                guard history else { continue }
                for row in app.history.rowsWithHits {
                    guard let e = view.element(id: "m\(row)") else { continue }
                    let frame = view.convert(view.absoluteFrame(e), to: nil)
                    for hit in app.history.hits(row: row) {
                        let rect = hit.rect.offsetBy(dx: frame.minX, dy: frame.minY).intersection(app.shell.convert(app.shell.chatFrame, to: nil))
                        if !rect.isNull, rect.width > 1, rect.height > 1 { add(view, window, e, rect, "hit " + hit.target, hit.target) }
                    }
                }
                continue
            }
            walk(view, window) { e, rect, _ in if pressable(e) { add(view, window, e, rect, label(e)) } }
        }
        return found
    }

    // MARK: Events

    private func send(_ type: LoomInputEvent.EventType, _ p: CGPoint, _ window: LoomLinuxWindow) {
        window.sendEvent(LoomInputEvent(type: type, locationInWindow: p, timestamp: ProcessInfo.processInfo.systemUptime, window: window))
    }

    /// Presses at a point without running anything: the actions that would have run.
    private func press(_ p: CGPoint, _ window: LoomLinuxWindow, shaking: Bool = false, right: Bool = false) -> [Int32] {
        send(.mouseMoved, p, window)
        var fired: [Int32] = []
        let debugger = LoomActionDebugger()
        debugger.onPause = { [unowned debugger] action in
            guard let action else { return }
            fired.append(action)
            debugger.reset()
            debugger.step()
        }
        debugger.step()
        Self.diagnostics?.actionDebugger = debugger
        send(right ? .rightMouseDown : .leftMouseDown, p, window)
        let trace = ProcessInfo.processInfo.environment["SWEEP_TRACE"] != nil && shaking
        if trace { print("sweep: trace down fired \(fired) hit \(taker(p, window))") }
        if shaking { send(.leftMouseDragged, CGPoint(x: p.x + 1, y: p.y + 1), window) }
        if trace { print("sweep: trace dragged fired \(fired)") }
        if !right { send(.leftMouseUp, shaking ? CGPoint(x: p.x + 1, y: p.y + 1) : p, window) }
        if trace { print("sweep: trace up fired \(fired) \(window.contentView?.hitTest(p).map { "\(type(of: $0))" } ?? "-")") }
        debugger.onPause = nil
        debugger.reset()
        Self.diagnostics?.actionDebugger = nil
        return fired
    }

    /// What lies at a point: the view that gets the pointer and the topmost pressable or named element in it.
    private func taker(_ p: CGPoint, _ window: LoomLinuxWindow) -> String {
        ShellView.pointerEvents += 1
        defer { ShellView.pointerEvents -= 1 }
        guard let hit = window.contentView?.hitTest(p) else { return "nothing" }
        var view: LoomCoreView? = hit
        while let v = view, !(v is LoomView) { view = v.superview }
        guard let loom = view as? LoomView else { return "\(type(of: hit))" }
        var name = ""
        walk(loom, window) { e, rect, _ in if rect.contains(p), self.pressable(e) || !e.style.id.isEmpty { name = self.label(e) } }
        return (hit === loom ? "" : "\(type(of: hit)) in ") + document(loom) + (name.isEmpty ? "" : "/" + name)
    }

    // MARK: What a press leads to

    private func effects(_ action: Int32, _ view: LoomView) -> (host: Set<String>, emits: Set<String>) {
        let document = view.runtime.document
        var host: Set<String> = [], emits: Set<String> = [], seen: Set<Int32> = []
        func visit(_ index: Int32) {
            guard index >= 0, Int(index) < document.actions.count, seen.insert(index).inserted else { return }
            document.actions[Int(index)].ops.forEach(op)
        }
        func op(_ op: ActionOp) {
            switch op {
            case let .host(function, _): host.insert(document.functions[Int(function)])
            case let .awaitHost(function, _, _, _, resume, _, onError): host.insert(document.functions[Int(function)]); visit(resume); visit(onError)
            case let .emit(name, _): if let handler = document.handlers.first(where: { $0.name == name }) { visit(handler.action) } else { emits.insert(name) }
            case let .animate(_, ops): ops.forEach(self_)
            case let .timer(_, _, _, _, ops): ops.forEach(self_)
            case let .ifElse(_, a, b): a.forEach(self_); b.forEach(self_)
            case let .jump(target): visit(target)
            default: break
            }
        }
        func self_(_ x: ActionOp) { op(x) }
        visit(action)
        return (host, emits)
    }

    // MARK: Dry

    @MainActor private func dry() -> Int32 {
        var pressed = 0, bad = 0, lids: [String: Int] = [:]
        var missing: [String: Set<String>] = [:]
        for (view, _) in views() where missing[document(view)] == nil { missing[document(view)] = Set(view.runtime.libraries?.unimplemented ?? []) }
        let all = targets(history: false)
        for listed in all where listed.view.window != nil && !hasTabGroup(listed.view) {
            var target = listed
            // An earlier press moved it (a page that settles, a row that grew).
            let now = listed.view.convert(listed.view.rect(of: listed.element), to: nil)
            if abs(now.minX - listed.frame.minX) + abs(now.minY - listed.frame.minY) + abs(now.width - listed.frame.width) + abs(now.height - listed.frame.height) > 1 {
                guard let again = targets(history: false).first(where: { $0.element === listed.element }) else { continue }
                target = again
            }
            let e = target.element, r = target.rect, s = e.style
            let own = [s.onTap, s.onChange, s.onLongPress].compactMap { $0 }
            if let tap = s.onTap ?? s.onChange {
                let (host, emits) = effects(tap, target.view)
                let absent = host.intersection(missing[document(target.view)] ?? []).subtracting(Self.unreachable)
                if !absent.isEmpty { bad += 1; print("sweep: no handler \(target.key): \(absent.sorted().joined(separator: " "))") }
                // A disabled row of the settings says so to whoever wants to know.
                if !emits.subtracting(["disabled"]).isEmpty, host.isEmpty, target.view.onEmit == nil { bad += 1; print("sweep: unheard \(target.key): emits \(emits.sorted().joined(separator: " "))") }
            } else if e.kind == .button { bad += 1; print("sweep: no action \(target.key)") }
            guard s.onTap != nil || s.onChange != nil, s.binding == nil, !Self.known(target.key) else { continue }
            pressed += 1
            let inset = min(3, r.width / 4, r.height / 4)
            let points = [("centre", CGPoint(x: r.midX, y: r.midY)), ("left", CGPoint(x: r.minX + inset, y: r.midY)), ("right", CGPoint(x: r.maxX - inset, y: r.midY)),
                          ("top", CGPoint(x: r.midX, y: r.minY + inset)), ("bottom", CGPoint(x: r.midX, y: r.maxY - inset))]
            var lost: [String] = [], centred = false
            for (place, p) in points {
                // What lies under a modal, a menu or the tab capsule is not to be pressed.
                let taken = taker(p, target.window)
                if Self.covers.contains(where: taken.contains), !Self.covers.contains(where: target.key.hasPrefix) { continue }
                if let over = lidOver(target.view, at: p, target.window) { lids[over, default: 0] += 1; continue }
                // The handle between the list and the chat takes 5 points of the rows, as on the Mac (LoomSplitView.hitTest).
                if app.shell.dividerContains(p), !app.shell.isCovered(p) { continue }
                // So does a list's scroller, 12 points at its right (LoomLayerScroll).
                if underScroller(e, target.view, p) { continue }
                // A button of its own on it (a tile in a post).
                if holdsButton(e, target.view, at: p) { continue }
                let fired = press(p, target.window)
                // A wide thing that shrinks under the finger needs a moment to grow back.
                if s.pressScale != 1, r.width > 150 { LoomLinuxDisplay.shared.iterate(for: 0.35) }
                if place == "centre", s.cursor == "pointer", target.window.cursor != .pointingHand { print("sweep: no hand \(target.key): \(target.window.cursor.rawValue)") }
                if own.contains(where: fired.contains) { centred = centred || place == "centre"; continue }
                lost.append("\(place) \(fired.isEmpty ? "nothing" : "another") <\(taken)>")
            }
            if lost.isEmpty, centred, !own.contains(where: press(points[0].1, target.window, shaking: true).contains) { lost.append("shaking hand") }
            if !lost.isEmpty {
                bad += 1
                print("sweep: \(lost.contains { $0.hasPrefix("centre") } ? "covered" : "edge") \(target.key) \(Int(r.width))x\(Int(r.height)) at \(Int(r.minX)),\(Int(r.minY)): \(lost.joined(separator: "; "))")
            }
        }
        // The right button's menus.
        for (view, window) in views() where !isHistory(view) && !hasTabGroup(view) {
            var menus: [(Element, CGRect, Int32)] = []
            walk(view, window) { e, rect, _ in if !e.style.disabled, let menu = e.style.onMenu { menus.append((e, rect, menu)) } }
            for (e, rect, menu) in menus {
                let absent = effects(menu, view).host.intersection(missing[document(view)] ?? [])
                if !absent.isEmpty { bad += 1; print("sweep: no handler right \(document(view))/\(label(e)): \(absent.sorted().joined(separator: " "))") }
                let p = CGPoint(x: rect.midX, y: rect.midY), taken = taker(p, window)
                if lidOver(view, at: p, window) != nil || underScroller(e, view, p) { continue }
                if Self.covers.contains(where: taken.contains) || !taken.contains(document(view)) || press(p, window, right: true).contains(menu) { continue }
                bad += 1
                print("sweep: no menu \(document(view))/\(label(e)) \(Int(rect.width))x\(Int(rect.height)) at \(Int(rect.minX)),\(Int(rect.minY)) <\(taken)>")
            }
        }
        for (view, window) in views() where !isHistory(view) && !hasTabGroup(view) {
            walk(view, window) { e, _, inside in
                guard self.looksPressable(e), !self.pressable(e), !inside, !e.style.disabled else { return }
                var acts = false
                func find(_ x: Element) { if self.pressable(x) { acts = true } else { self.children(x).forEach(find) } }
                find(e)
                let s = e.style
                if !acts, s.onPress == nil, s.onDrag == nil, s.onMenu == nil, s.onDoubleTap == nil { bad += 1; print("sweep: only looks \(self.document(view))/\(self.label(e))") }
            }
        }
        // Not a finding; one that lies over things it should not (something clear) shows here.
        for (name, count) in lids.sorted(by: { $0.key < $1.key }) { print("sweep: over \(name) lies on \(count) points") }
        print("sweep: \(pressed) pressed, \(bad) findings")
        return 0
    }

    /// What may lie over other things that can be pressed.
    private static let covers = ["main.tabbar", "alkugram.settings.bar", "alkugram.modal", "alkugram.app.menu", "alkugram.panel.popover", "alkugram.native.menu"]

    /// Grounds that have their buttons on them, and the voice button, whose press the recorder takes first (RecordingPointer).
    private static func known(_ key: String) -> Bool {
        ["alkugram.modal/modal.", "alkugram.modal/rect#", "alkugram.chat.input/voice", "chatlist.stories-strip/stories-expand", "alkugram.calls.modal/callModal.backdrop"].contains(where: key.hasPrefix) && key != "alkugram.modal/modal.done"
    }
    /// Actions no branch of these buttons reaches here (ButtonHandlersTests.unreachable says why); a story's `ui.done` follows `prepareClose`, which closes.
    private static let unreachable: Set<String> = ["groupCallScreen.cancelShareScreencast", "groupCallScreen.hideSharePicker", "groupCallScreen.shareScreencast", "groupCallScreen.invitePeer", "ui.done"]

    /// The view laid over the whole window that a view stands in.
    private func lid(_ view: LoomCoreView?) -> LoomCoreView? {
        var view = view
        while let v = view { if app.shell.overlays.contains(where: { $0 === v }) { return v }; view = v.superview }
        return nil
    }
    /// What takes a press at a point from another layer than the view's own.
    private func lidOver(_ view: LoomView, at p: CGPoint, _ window: LoomLinuxWindow) -> String? {
        ShellView.pointerEvents += 1
        defer { ShellView.pointerEvents -= 1 }
        guard let hit = window.contentView?.hitTest(p) else { return nil }
        var page: LoomCoreView? = hit
        while let v = page, !(v is LoomView) { page = v.superview }
        // Another layer, or a page that lies over the whole of this one.
        let over = lid(hit)
        let isPage = page.map { $0 !== view && $0.convert($0.bounds, to: nil).insetBy(dx: -1, dy: -1).contains(view.convert(view.bounds, to: nil)) } ?? false
        guard isPage || (window !== app.window && page !== view) || (over != nil && over !== lid(view)) else { return nil }
        return taker(p, window).components(separatedBy: "/")[0]
    }
    private func holdsButton(_ e: Element, _ view: LoomView, at p: CGPoint) -> Bool {
        children(e).contains { child in
            if child.style.hidden { return false }
            let inside = child.kind.isTransparent || view.convert(view.rect(of: child), to: nil).contains(p)
            return inside && ((pressable(child) && (child.style.onTap != nil || child.style.onChange != nil)) || holdsButton(child, view, at: p))
        }
    }
    private func underScroller(_ e: Element, _ view: LoomView, _ p: CGPoint) -> Bool {
        var parent = e.parent
        while let scroll = parent {
            if scroll.kind.isScroll, scroll.maxScrollOffset > 0 || scroll.contentSize.width > scroll.frame.width {
                let frame = view.convert(view.rect(of: scroll), to: nil)
                if p.x >= frame.maxX - 12, p.x <= frame.maxX { return true }
            }
            parent = scroll.parent
        }
        return false
    }

    // MARK: Live

    @MainActor private func live() -> Int32 {
        let display = LoomLinuxDisplay.shared
        let file = app.option("--sweep-seen"), from = app.option("--sweep-from").flatMap(Int.init) ?? 0
        // Other screens are swept at the same time: the file is read before each press and only added to.
        func seen() -> Set<String> { Set((file.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? "").split(separator: "\n").map(String.init)) }
        let base = targets(history: true), keys = base.map(\.key), start = Set(keys)
        /// Rows of one kind: three of them tell enough.
        var kinds: [String: Int] = [:]
        var pressed = 0
        for (index, key) in keys.enumerated() where index >= from {
            let made = base[index]
            let kind = made.hit.map { "hit " + $0.split(separator: ":").prefix(2).filter { Int64($0) == nil }.joined(separator: ":") } ?? (Self.long.contains(document(made.view)) ? key.filter { !$0.isNumber } : "\(document(made.view))#\(made.element.node)")
            kinds[kind, default: 0] += 1
            if kinds[kind]! > (Self.long.contains(document(made.view)) ? 2 : 40) { continue }
            let mark = made.hit == nil ? key : kind + "#\(kinds[kind]!)"
            if seen().contains(mark) { continue }
            guard let target = targets(history: true).first(where: { $0.key == key }) else { continue }
            // Under a modal, a page or the tab capsule: another screen presses it.
            let middle = CGPoint(x: target.rect.midX, y: target.rect.midY), taken = taker(middle, target.window)
            if lidOver(target.view, at: middle, target.window) != nil { continue }
            if Self.covers.contains(where: taken.contains), !Self.covers.contains(where: key.hasPrefix) { continue }
            if let file, let handle = fopen(file, "a") { fputs(mark.replacingOccurrences(of: "\n", with: " ") + "\n", handle); fclose(handle) }
            let p = CGPoint(x: target.rect.midX, y: target.rect.midY)
            send(.mouseMoved, p, target.window)
            display.iterate(for: 0.35)
            let a = picture(); display.iterate(for: 0.2)
            let b = picture()
            let requests = app.demo?.server.requests.count ?? 0, windows = LoomLinuxWindow.windows.count
            print("sweep: press \(index) \(key)")
            fflush(stdout)
            send(.leftMouseDown, p, target.window); send(.leftMouseUp, p, target.window)
            display.iterate(for: 0.6)
            let c = picture()
            pressed += 1
            let changed = changes(a, b, c)
            let sent = (app.demo?.server.requests.count ?? 0) - requests
            if changed == 0, sent == 0, LoomLinuxWindow.windows.count == windows {
                // A panel that was still closing after the press before is no mute button.
                display.iterate(for: 0.4)
                if targets(history: true).contains(where: { $0.key == key }) { print("sweep: mute \(key)") }
            }
            // Back to where it was: Escape closes what opened.
            for _ in 0..<3 where !same(start) {
                app.window.sendEvent(LoomInputEvent(type: .keyDown, locationInWindow: .zero, timestamp: ProcessInfo.processInfo.systemUptime, window: app.window, keyCode: 53, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}"))
                display.iterate(for: 0.5)
            }
            if !same(start) {
                print("sweep: next \(index + 1)")
                return 75
            }
        }
        print("sweep: \(pressed) pressed live")
        return 0
    }
    /// Lists whose rows are all alike.
    private static let long: Set<String> = ["chatlist.list", "chatlist.search", "contacts.list", "entertainment.emojies", "entertainment.gifs", "entertainment.stickers", "stickers.customEmoji",
                                            "app.peer_picker", "peermedia.photos", "peermedia.list", "settings.language", "app.country_picker"]

    /// The same things can be pressed as at the start, a few aside (a badge that went, a row that moved).
    private func same(_ start: Set<String>) -> Bool {
        let now = Set(targets(history: true).map(\.key))
        return now.symmetricDifference(start).count <= max(1, start.count / 25)
    }

    /// The windows' pixels.
    private func picture() -> [UInt8] {
        LoomTransaction.flush()
        return LoomLinuxWindow.windows.flatMap { $0.snapshot()?.pixels() ?? [] }
    }
    /// How many stretches of 32 pixels differ between b and c, those left out that move by themselves (a, b).
    private func changes(_ a: [UInt8], _ b: [UInt8], _ c: [UInt8]) -> Int {
        guard b.count == c.count, a.count == b.count else { return 999 }
        let size = a.count
        return a.withUnsafeBytes { a in b.withUnsafeBytes { b in c.withUnsafeBytes { c in
            guard let a = a.baseAddress, let b = b.baseAddress, let c = c.baseAddress else { return 0 }
            return stride(from: 0, to: size - 127, by: 128).reduce(0) { $0 + (memcmp(b + $1, c + $1, 128) != 0 && memcmp(a + $1, b + $1, 128) == 0 ? 1 : 0) }
        } } }
    }
}

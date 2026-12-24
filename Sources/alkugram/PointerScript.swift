import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUILinux

/// Clicks, drags and keys for checks, sent through the window as GTK's events are, so hit testing, overlays and focus
/// are the real ones. Demo mode only:
///
/// `message:<id>+4,-10` is a point beside a target's middle; `text:<id>:12` the 12th character of a message's text; `double`, `triple`,
/// `shift`, `middle` are those clicks, and `to <target>` drags there.
///
///     --pointer "modal/actionsButton; modal/tile.#1 hover; modal/tile.#1 drag 150 0; input/send right; wait 0.5; type Hello; key return; key shift+left*3; key ctrl+b"
///
/// A target is view/element id: `modal` is the open modal with everything drawn in it, other views are registered with
/// `PointerScript.views`. `name.#2` is the third element whose id starts with `name.`; `@x,y` is a window point, `group@x,y` one of that view; `message:<id>` is a message in the
/// history; `measure [part of an id]` prints every drawn element's place, font and colour (docs/look.md); `hit:<target>` a button or link in it; `<target> scroll 300` turns the wheel there; `menu <item id>` picks from the open menu.
final class PointerScript {
    /// Where the script pointed last: a shot's window has no pointer of its own.
    nonisolated(unsafe) static var last: CGPoint?
    nonisolated(unsafe) static var views: [String: () -> [LoomView]] = [:]
    let app: AppContext
    /// The window of the last target: a call has one of its own.
    private lazy var target: LoomLinuxWindow = app.window
    init(_ app: AppContext) { self.app = app }

    func start(_ script: String) {
        Task { @MainActor in
            for step in script.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) where !step.isEmpty {
                await run(step)
                LoomTransaction.flush()
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
        }
    }

    @MainActor
    private func run(_ step: String) async {
        let words = step.split(separator: " ", maxSplits: 1).map(String.init), rest = words.count > 1 ? words[1] : ""
        switch words[0] {
        case "wait": try? await Task.sleep(nanoseconds: UInt64((Double(rest) ?? 0.5) * 1e9))
        case "measure": measure(rest)
        case "menu":
            // The open menu is a popup window of its own: its item is picked by id.
            let menu = groupCallUI.flatMap { target === $0.window ? $0.menu : nil } ?? app.menu
            for _ in 0..<20 where !menu.isOpen { try? await Task.sleep(nanoseconds: 100_000_000) }
            print("alkugram: --pointer: menu \(menu.items.map(\.id).joined(separator: " "))")
            menu.pick(rest)
        case "type": for character in rest { key(0, String(character)) }
        case "key":
            let keys: [String: (UInt16, String)] = ["return": (36, "\r"), "escape": (53, "\u{1B}"), "backspace": (51, "\u{7F}"), "tab": (48, "\t"), "down": (125, "\u{F701}"), "up": (126, "\u{F700}"),
                                                   "left": (123, "\u{F702}"), "right": (124, "\u{F703}"), "home": (115, "\u{F729}"), "end": (119, "\u{F72B}"), "delete": (117, "\u{F728}")]
            // "ctrl+shift+u": what GTK gives for the key and the modifiers.
            var parts = rest.split(separator: "+").map(String.init), modifiers: LoomInputEvent.ModifierFlags = []
            guard let name = parts.popLast() else { return }
            for part in parts { modifiers.insert(part == "shift" ? .shift : part == "ctrl" ? .command : .option) }
            // "right*5" presses it five times.
            let times = name.split(separator: "*").map(String.init), count = times.count > 1 ? Int(times[1]) ?? 1 : 1
            for _ in 0..<count {
                if let (code, text) = keys[times[0]] { key(code, text, modifiers) } else if times[0].count == 1 { key(0, times[0], modifiers) }
            }
        default:
            var found: CGPoint?
            for _ in 0..<20 {
                found = place(words[0])
                if found != nil { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard let p = found else { print("alkugram: --pointer: no \(words[0])"); return }
            let how = rest.split(separator: " ").map(String.init)
            PointerScript.last = p
            send(.mouseMoved, p)
            switch how.first {
            case "hover": break
            case "right": send(.rightMouseDown, p)
            case "double", "triple":
                for n in 1...(how.first == "double" ? 2 : 3) { send(.leftMouseDown, p, clicks: n); send(.leftMouseUp, p, clicks: n) }
            case "shift": send(.leftMouseDown, p, modifiers: .shift); send(.leftMouseUp, p, modifiers: .shift)
            case "middle": print("alkugram: --pointer: middle click \(TextClipboard.onMiddleClick?(p) == true ? "pasted" : "nowhere")")
            case "to":
                guard how.count > 1, let end = place(how[1]) else { print("alkugram: --pointer: no \(how.dropFirst().first ?? "")"); return }
                let began = ProcessInfo.processInfo.systemUptime
                var slowest = 0.0
                send(.leftMouseDown, p)
                for n in 1...12 {
                    let step = ProcessInfo.processInfo.systemUptime
                    send(.leftMouseDragged, CGPoint(x: p.x + (end.x - p.x) * Double(n) / 12, y: p.y + (end.y - p.y) * Double(n) / 12))
                    slowest = max(slowest, ProcessInfo.processInfo.systemUptime - step)
                    try? await Task.sleep(nanoseconds: 16_000_000)
                }
                if how.count > 2 { try? await Task.sleep(nanoseconds: UInt64((Double(how[2]) ?? 0) * 1e9)) } // held there
                send(.leftMouseUp, end)
                print("alkugram: --pointer: dragged in \(Int((ProcessInfo.processInfo.systemUptime - began) * 1000)) ms, slowest step \(String(format: "%.1f", slowest * 1000)) ms")
            case "hold":
                send(.leftMouseDown, p)
                try? await Task.sleep(nanoseconds: 600_000_000)
                send(.leftMouseUp, p)
            case "scroll": // points down
                target.sendEvent(LoomInputEvent(type: .scrollWheel, locationInWindow: p, timestamp: ProcessInfo.processInfo.systemUptime, window: target,
                                                    scrollingDeltaY: -(how.count > 1 ? Double(how[1]) ?? 0 : 0)))
            case "drag":
                let dx = how.count > 1 ? Double(how[1]) ?? 0 : 0, dy = how.count > 2 ? Double(how[2]) ?? 0 : 0
                send(.leftMouseDown, p)
                for n in 1...8 {
                    send(.leftMouseDragged, CGPoint(x: p.x + dx * Double(n) / 8, y: p.y + dy * Double(n) / 8))
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
                send(.leftMouseUp, CGPoint(x: p.x + dx, y: p.y + dy))
            default: send(.leftMouseDown, p); send(.leftMouseUp, p)
            }
        }
    }

    private func key(_ code: UInt16, _ text: String, _ modifiers: LoomInputEvent.ModifierFlags = []) {
        target.sendEvent(LoomInputEvent(type: .keyDown, locationInWindow: .zero, timestamp: ProcessInfo.processInfo.systemUptime, window: target, modifierFlags: modifiers,
                                            keyCode: code, characters: text, charactersIgnoringModifiers: text))
        LoomTransaction.flush()
    }

    private func send(_ type: LoomInputEvent.EventType, _ p: CGPoint, clicks: Int = 1, modifiers: LoomInputEvent.ModifierFlags = []) {
        let event = LoomInputEvent(type: type, locationInWindow: p, timestamp: ProcessInfo.processInfo.systemUptime, window: target, modifierFlags: modifiers)
        event.clickCount = clicks
        target.sendEvent(event)
        LoomTransaction.flush()
    }

    /// The middle of a target in the window.
    private func place(_ target: String) -> CGPoint? {
        self.target = app.window
        if target.hasPrefix("@") {
            let numbers = target.dropFirst().split(separator: ",").compactMap { Double($0) }
            return numbers.count == 2 ? app.shell.convert(CGPoint(x: numbers[0], y: numbers[1]), to: nil) : nil
        }
        if let plus = target.lastIndex(of: "+"), !target.hasPrefix("hit:") {
            let numbers = target[target.index(after: plus)...].split(separator: ",").compactMap { Double($0) }
            if numbers.count == 2, let middle = place(String(target[..<plus])) { return CGPoint(x: middle.x + numbers[0], y: middle.y + numbers[1]) }
        }
        if target.hasPrefix("text:") {
            let numbers = target.split(separator: ":").compactMap { Int64($0) }
            guard numbers.count == 2, let (key, local) = app.history.textPoint(message: numbers[0], character: Int(numbers[1])), let element = historyView.element(id: "m\(key)") else { return nil }
            let frame = historyView.absoluteFrame(element)
            return historyView.convert(CGPoint(x: frame.minX + local.x, y: frame.minY + local.y), to: nil)
        }
        if target.hasPrefix("message:"), let id = Int64(target.dropFirst(8)) {
            guard let key = app.history.rows(forMessage: id).first, let element = historyView.element(id: "m\(key)") else { return nil }
            let frame = historyView.absoluteFrame(element)
            return historyView.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil)
        }
        // `group@x,y`: a point of a view's own window.
        if let mark = target.firstIndex(of: "@"), let view = PointerScript.views[String(target[..<mark])]?().first {
            let numbers = target[target.index(after: mark)...].split(separator: ",").compactMap { Double($0) }
            guard numbers.count == 2 else { return nil }
            self.target = view.window as? LoomLinuxWindow ?? app.window
            return view.convert(CGPoint(x: numbers[0], y: numbers[1]), to: nil)
        }
        if target.hasPrefix("hit:") {
            // A clickable place in the history by the beginning of its target ("hit:markup:800001:0:1").
            let name = String(target.dropFirst(4))
            for key in app.history.rowsWithHits {
                guard let hit = app.history.hits(row: key).first(where: { $0.target.hasPrefix(name) }), let element = historyView.element(id: "m\(key)") else { continue }
                let frame = historyView.absoluteFrame(element)
                return historyView.convert(CGPoint(x: frame.minX + hit.rect.midX, y: frame.minY + hit.rect.midY), to: nil)
            }
            return nil
        }
        let parts = target.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        var views = PointerScript.views[parts[0]]?() ?? []
        if parts[0] == "modal", let modal = app.modals.top { views += loomViews(in: modal.view) + [modal.chromeView] }
        for view in views {
            guard let element = find(parts[1], in: view) else { continue }
            let frame = view.absoluteFrame(element)
            guard frame.width > 0, frame.height > 0 else { continue }
            self.target = view.window as? LoomLinuxWindow ?? app.window
            return view.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil)
        }
        return nil
    }

    /// Every element on screen that has an id, a text, a picture or a fill: its frame in the window and in the element it lies in.
    @MainActor
    private func measure(_ filter: String) {
        func short(_ n: CGFloat) -> String { String(format: "%g", (Double(n) * 100).rounded() / 100) }
        for view in loomViews(in: app.shell) where !view.isHidden && view.window != nil {
            let origin = view.convert(CGPoint.zero, to: app.shell)
            print("measure view \(short(origin.x)),\(short(origin.y)) \(short(view.bounds.width))x\(short(view.bounds.height))")
            func visit(_ element: Element, _ path: String, _ parent: CGRect) {
                let frame = view.absoluteFrame(element), style = element.style
                let path = style.id.isEmpty ? path : style.id
                if frame.width > 0, frame.height > 0, filter.isEmpty || path.contains(filter), !style.id.isEmpty || !style.text.isEmpty || style.background != nil {
                    let font = style.text.isEmpty ? "" : " font \(style.font.style ?? "") \(style.font.size.map(short) ?? "") \(style.font.weight ?? "") \(style.foreground.map { "\($0)" } ?? "") “\(style.text.prefix(24))”"
                    let fill = style.background.map { " fill \($0) r\(short(style.cornerRadius))" } ?? ""
                    print("  \(path) \(element.kind) \(short(frame.minX + origin.x)),\(short(frame.minY + origin.y)) \(short(frame.width))x\(short(frame.height)) in +\(short(frame.minX - parent.minX)),\(short(frame.minY - parent.minY))\(font)\(fill)")
                }
                for child in element.children { visit(child, path, frame.width > 0 ? frame : parent) }
            }
            visit(view.runtime.root, "", .zero)
        }
    }

    private func loomViews(in view: LoomCoreView) -> [LoomView] {
        ((view as? LoomView).map { [$0] } ?? []) + view.subviews.flatMap(loomViews)
    }

    private func find(_ id: String, in view: LoomView) -> Element? {
        guard let mark = id.range(of: "#"), let index = Int(id[mark.upperBound...]) else { return view.element(id: id) }
        let prefix = String(id[..<mark.lowerBound])
        var found: [Element] = []
        func visit(_ element: Element) {
            if element.style.id.hasPrefix(prefix) { found.append(element) }
            for child in element.children { visit(child) }
        }
        visit(view.runtime.root)
        return found.indices.contains(index) ? found[index] : nil
    }
}

func installPointerScript(_ app: AppContext) {
    guard let script = app.option("--pointer") else { return }
    guard app.demo != nil else { print("alkugram: --pointer is for demo mode only"); return }
    let runner = PointerScript(app)
    app.after(1.8) { runner.start(script) }
}

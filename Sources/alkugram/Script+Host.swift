import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import LoomUILinux

/// Drives the window with real pointer and key events, for checks and shots of flows with several steps:
///   --do "tap:add; type:example.org; key:tab; shot:/app/.build-shots/a.png"  [--do-after <seconds>] [--do-every <seconds>]
/// `tap:<id or text>` presses and releases the pointer in the middle of an element (its id, else a text that contains the
/// words, the topmost first), `pick:<text>` does it in an open menu, `scroll:<points>` turns the wheel over the right column, `right:<…>` with the right button, `at:<x>:<y>` at a point of the window, `type:<text>` and
/// `key:<name>` go to the focused field, `ctrl:<letter>` presses it with Ctrl, `clear` empties it, `size:<w>:<h>` resizes the window, `wait:<seconds>`, `shot:<file>`, `state:<name>` (prints what is open), `film:<prefix>:<pictures>:<seconds>`, `mark:<file>` makes an empty file (what scripts/linux/screen-film.py waits for), `cpu:<label>` and `moving:<label>` tell what the window costs and what moves in it, `sweep:<x>:<y>:<dx>` and `lift` are two fingers sideways, `quit`. An element that is not there is
/// reported ("alkugram: do: no …"). What is typed is not printed.
func installScript(_ app: AppContext) {
    guard let script = app.option("--do") else { return }
    let every = app.option("--do-every").flatMap(Double.init) ?? 0.6
    app.after(app.option("--do-after").flatMap(Double.init) ?? (app.demo == nil ? 5 : 2.5)) {
        await runScript(script, every: every, in: app.window) { snapshotWithMenus()?.png }
    }
}

@MainActor
func runScript(_ script: String, every: Double, in window: LoomLinuxWindow, shot: () -> [UInt8]?) async {
    for step in script.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) where !step.isEmpty {
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        if parts[0] == "film" { film(parts.count > 1 ? parts[1] : "") }
        while parts[0] == "quit", filming > 0 { try? await Task.sleep(nanoseconds: 100_000_000) }
        perform(parts[0], parts.count > 1 ? parts[1] : "", window, shot)
        LoomTransaction.flush()
        let pause = parts[0] == "wait" ? Double(parts.last ?? "") ?? every : every
        try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
    }
}

nonisolated(unsafe) private var filming = 0
nonisolated(unsafe) private var swept = CGPoint.zero
nonisolated(unsafe) private var cpuMark: (used: Double, at: Double)?

/// film:<file prefix>:<pictures>:<seconds between them>: the window while the next steps run, as <prefix>-<number>-<milliseconds>.png,
/// written once all are taken. A picture of a large window takes long to draw: `--scale 1`, and see the milliseconds.
@MainActor
private func film(_ argument: String) {
    let parts = argument.split(separator: ":").map(String.init)
    guard parts.count >= 2, let count = Int(parts[1]) else { return }
    let pause = parts.count > 2 ? Double(parts[2]) ?? 0.03 : 0.03
    filming += 1
    Task { @MainActor in
        let start = ProcessInfo.processInfo.systemUptime
        var pictures: [(Int, () -> [UInt8])] = []
        for index in 0..<count {
            let due = start + Double(index) * pause - ProcessInfo.processInfo.systemUptime
            try? await Task.sleep(nanoseconds: UInt64(max(0.002, due) * 1_000_000_000))
            let time = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            if let canvas = canvasWithMenus(quiet: true) { pictures.append((time, { canvas.png() })) }
        }
        for (index, picture) in pictures.enumerated() {
            try? Data(picture.1()).write(to: URL(fileURLWithPath: String(format: "%@-%03d-%05d.png", parts[0], index, picture.0)))
        }
        filming -= 1
    }
}

/// Where `drag` or `hold` keeps the button down.
nonisolated(unsafe) private var dragged: CGPoint?

private func perform(_ name: String, _ argument: String, _ window: LoomLinuxWindow, _ shot: () -> [UInt8]?) {
    func send(_ type: LoomInputEvent.EventType, _ point: CGPoint, clicks: Int = 1) {
        window.sendEvent(LoomInputEvent(type: type, locationInWindow: point, timestamp: ProcessInfo.processInfo.systemUptime, window: window, clickCount: clicks))
    }
    func key(_ code: UInt16, _ text: String, _ modifiers: LoomInputEvent.ModifierFlags = []) {
        window.sendEvent(LoomInputEvent(type: .keyDown, locationInWindow: .zero, timestamp: ProcessInfo.processInfo.systemUptime, window: window,
                                        modifierFlags: modifiers, keyCode: code, characters: text, charactersIgnoringModifiers: text))
    }
    func press(_ point: CGPoint, right: Bool = false) {
        send(.mouseMoved, point)
        send(right ? .rightMouseDown : .leftMouseDown, point)
        if !right { send(.leftMouseUp, point) }
    }
    switch name {
    case "tap", "right":
        guard let content = window.contentView, let point = place(of: argument, in: content) else { print("alkugram: do: no \"\(argument)\""); return }
        press(point, right: name == "right")
    case "pick":
        // A menu is a window of its own.
        for case let popup as LoomLinuxWindow in (nativeMenus.windows + extraMenuWindows()).reversed() {
            guard let content = popup.contentView, let point = place(of: argument, in: content) else { continue }
            for type in [LoomInputEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
                popup.sendEvent(LoomInputEvent(type: type, locationInWindow: point, timestamp: ProcessInfo.processInfo.systemUptime, window: popup))
            }
            return
        }
        print("alkugram: do: no \"\(argument)\" in a menu")
    case "at":
        let xy = argument.split(separator: ":").compactMap { Double($0) }
        if xy.count == 2 { press(CGPoint(x: xy[0], y: xy[1])) }
    case "double":
        // double:<x>:<y>, or the element as tap: finds it.
        let xy = argument.split(separator: ":").compactMap { Double($0) }
        guard let point = xy.count == 2 ? CGPoint(x: xy[0], y: xy[1]) : window.contentView.flatMap({ place(of: argument, in: $0) }) else { print("alkugram: do: no \"\(argument)\""); return }
        press(point)
        send(.leftMouseDown, point, clicks: 2)
        send(.leftMouseUp, point, clicks: 2)
    case "drag", "throw":
        // `throw` lets go while it still moves. drag:<x>:<y>:<dx>:<dy> or drag:<element>:<dx>:<dy>: pressed, moved in steps, held for a moment (the next step
        // sees it), let go by `drop`.
        let parts = argument.split(separator: ":").map(String.init), numbers = parts.compactMap { Double($0) }
        guard parts.count >= 3, let dx = Double(parts[parts.count - 2]), let dy = Double(parts[parts.count - 1]) else { return }
        guard let from = numbers.count == 4 && parts.count == 4 ? CGPoint(x: numbers[0], y: numbers[1])
            : window.contentView.flatMap({ place(of: parts.dropLast(2).joined(separator: ":"), in: $0) }) else { print("alkugram: do: no \"\(argument)\""); return }
        send(.mouseMoved, from); send(.leftMouseDown, from)
        for step in 1...12 {
            send(.leftMouseDragged, CGPoint(x: from.x + dx * Double(step) / 12, y: from.y + dy * Double(step) / 12))
            LoomLinuxDisplay.shared.iterate(for: 0.03)
        }
        dragged = CGPoint(x: from.x + dx, y: from.y + dy)
        if name == "throw" { perform("drop", "", window, shot) }
    case "move":
        // move:<dx>:<dy>, after `hold` or `drag`: on from there, still pressed.
        let numbers = argument.split(separator: ":").compactMap { Double($0) }
        guard let from = dragged, numbers.count == 2 else { return }
        for step in 1...12 {
            send(.leftMouseDragged, CGPoint(x: from.x + numbers[0] * Double(step) / 12, y: from.y + numbers[1] * Double(step) / 12))
            LoomLinuxDisplay.shared.iterate(for: 0.03)
        }
        dragged = CGPoint(x: from.x + numbers[0], y: from.y + numbers[1])
    case "drop":
        if let point = dragged { send(.leftMouseUp, point) }
        dragged = nil
    case "hold":
        guard let content = window.contentView, let point = place(of: argument, in: content) else { print("alkugram: do: no \"\(argument)\""); return }
        send(.mouseMoved, point); send(.leftMouseDown, point)
        dragged = point
    case "hover":
        guard let content = window.contentView, let point = place(of: argument, in: content) else { print("alkugram: do: no \"\(argument)\""); return }
        send(.mouseMoved, point)
    case "scroll":
        // Down by so many points, over the middle of the right column.
        let point = CGPoint(x: window.contentView?.bounds.width ?? 0, y: window.contentView?.bounds.height ?? 0)
        window.sendEvent(LoomInputEvent(type: .scrollWheel, locationInWindow: CGPoint(x: point.x * 0.7, y: point.y / 2), timestamp: ProcessInfo.processInfo.systemUptime,
                                        window: window, scrollingDeltaY: -CGFloat(Double(argument) ?? 0)))
    case "wheel", "pull":
        // wheel:<x>:<y>:<notches>, down is positive; pull:<x>:<y>:<points>: two fingers of a touchpad drag the page down by so
        // many points (up when negative) and are held; `release` lifts them.
        let numbers = argument.split(separator: ":").compactMap { Double($0) }
        guard numbers.count == 3 else { return }
        let steps = name == "wheel" ? 1 : 8
        for step in 0..<steps {
            window.sendEvent(LoomInputEvent(type: .scrollWheel, locationInWindow: CGPoint(x: numbers[0], y: numbers[1]), timestamp: ProcessInfo.processInfo.systemUptime, window: window,
                                            phase: name == "wheel" ? [] : step == 0 ? .began : .changed, scrollingDeltaY: CGFloat(name == "wheel" ? -numbers[2] : numbers[2] / 8),
                                            hasPreciseScrollingDeltas: name == "pull"))
            LoomLinuxDisplay.shared.iterate(for: 0.016)
        }
    case "release":
        window.sendEvent(LoomInputEvent(type: .scrollWheel, locationInWindow: CGPoint(x: window.contentView?.bounds.midX ?? 0, y: 200), timestamp: ProcessInfo.processInfo.systemUptime, window: window, phase: .ended))
    case "sweep", "lift":
        // sweep:<x>:<y>:<dx>: two fingers sideways in steps; `lift` takes them off.
        let numbers = argument.split(separator: ":").compactMap { Double($0) }
        if numbers.count == 3 { swept = CGPoint(x: numbers[0], y: numbers[1]) }
        func scroll(_ dx: Double, _ phase: LoomInputEvent.Phase) {
            window.sendEvent(LoomInputEvent(type: .scrollWheel, locationInWindow: swept, timestamp: ProcessInfo.processInfo.systemUptime, window: window, phase: phase, scrollingDeltaX: CGFloat(dx)))
            LoomTransaction.flush()
            LoomLinuxDisplay.shared.iterate(for: 0.016)
        }
        if name == "lift" { scroll(0, .ended); return }
        guard numbers.count == 3 else { return }
        for step in 0..<15 { scroll(numbers[2] / 15, step == 0 ? .began : .changed) }
    case "type": for character in argument { key(0, String(character)) }
    case "clear": key(0, "a", .command); key(51, "\u{7f}")
    case "key", "ctrl", "ctrlshift":
        let codes: [String: (UInt16, String)] = ["tab": (48, "\t"), "return": (36, "\r"), "escape": (53, "\u{1b}"), "delete": (51, "\u{7f}"),
                                                 "left": (123, ""), "right": (124, ""), "down": (125, ""), "up": (126, "")]
        let (code, text) = codes[argument] ?? (0, argument)
        key(code, text, name == "key" ? [] : name == "ctrl" ? .control : [.control, .shift])
    case "shot":
        guard let png = shot() else { return }
        try? Data(png).write(to: URL(fileURLWithPath: argument))
        print("alkugram: do: \(argument)")
    case "wait", "film": break
    case "moving":
        // What moves now: the layers with animations and what the media clock ticks.
        var found: [String: Int] = [:]
        func visit(_ layer: LoomCALayer, _ path: String) {
            if layer.isHidden { return }
            let name = path + "/" + (layer.name ?? String(describing: type(of: layer)))
            for key in layer.animationKeys() ?? [] { found["\(name) \(key)", default: 0] += 1 }
            for child in layer.sublayers ?? [] { visit(child, String(name.suffix(120))) }
        }
        if let layer = window.contentView?.layer { visit(layer, "") }
        print("alkugram: do: moving \(argument)\n  " + found.sorted { $0.key < $1.key }.map { "\($0.value)x \($0.key)" }.joined(separator: "\n  "))
        print("  clock: \(MediaClock.shared.tickerNames.joined(separator: ", "))")
    case "cpu":
        // The processor time used since the last `cpu`, in percent of one core.
        let used = Double(clock()) / Double(CLOCKS_PER_SEC), now = ProcessInfo.processInfo.systemUptime
        if let last = cpuMark { print("alkugram: do: cpu \(argument) \(String(format: "%.2f", (used - last.used) / (now - last.at) * 100))%") }
        cpuMark = (used, now)
    case "link": linkOpener?.open(argument) // as from another program
    case "profile": // profile:<id>[:<file>]: opens it, with a picture before anything else runs
        let parts = argument.split(separator: ":").map(String.init)
        if let id = parts.first.flatMap(Int64.init) { openProfile(id) }
        LoomTransaction.flush()
        if parts.count > 1 { perform("moving", "", window, shot); perform("shot", parts[1], window, shot) }
    case "size":
        // size:<width>:<height>: the window as if its edge had been dragged.
        let numbers = argument.split(separator: ":").compactMap { Double($0) }
        if numbers.count == 2 { window.setContentSize(CGSize(width: numbers[0], height: numbers[1])) }
    case "close": window.closeRequested()
    case "confetti": argument == "stars" ? Confetti.playStars?() : Confetti.play?()
    case "state": print("alkugram: do: \(argument): \(navigationState())")
    case "tray": fakeTray?.items.last.map { fakeTray?.click($0) }
    case "traymenu":
        // traymenu:<title>: picks a row of the tray icon's menu (--fake-tray).
        guard let tray = fakeTray, let item = tray.items.last else { print("alkugram: do: no tray icon"); return }
        tray.menu(item) { rows in
            print("alkugram: do: tray menu \(rows.map(\.title))")
            if let row = rows.first(where: { $0.title.contains(argument) }), !argument.isEmpty { tray.pick(item, row.id) }
        }
    case "ids":
        // The ids on screen that contain the argument.
        guard let content = window.contentView else { return }
        var ids: [String] = []
        func visit(_ view: LoomCoreView) {
            if view.isHidden { return }
            func collect(_ element: Element) {
                if !element.style.id.isEmpty, argument == "*" || element.style.id.contains(argument) { ids.append(element.style.id) }
                element.children.forEach(collect)
            }
            if let loom = view as? LoomView { collect(loom.runtime.root) }
            view.subviews.forEach(visit)
        }
        visit(content)
        print("alkugram: do: ids \(ids.joined(separator: " "))")
    case "mark": FileManager.default.createFile(atPath: argument, contents: nil)
    case "quit": fflush(stdout); _exit(0)
    default: print("alkugram: do: \(name)?")
    }
}

/// What the window shows, for checks of the navigation: the tab, the list, the chat, what lies over it, and the profiles
/// open under one another (`peer/tab`).
private func navigationState() -> String {
    let cover = shell.detail == nil ? (shell.infoWidth > 0 ? "profile" : "none") : shell.detail === profileColumn ? "profile over settings" : settingsDetail.stack.last?.name ?? "page"
    let stack = profile.stack.map(\.peer).map(String.init).joined(separator: ">")
    return "tab=\(tabBar.selectedKey) list=\(chatList.list) layout=\(shell.state) chat=\(pane.chatId ?? 0) cover=\(cover) profiles=[\(stack)] shown=\(profile.tab) back=\(pane.panels.showsBack) field=\(inputView.focusedFieldId ?? "") \(window.firstResponder.map { "\(type(of: $0))" } ?? "nil") pages=\(navigator.state.pages)".replacingOccurrences(of: "AlkuLoom.PaneNavigation.Page.", with: "")
}

/// Things that are no elements and move, by name ("orbitgift": the gift in front of a profile's photo): where they are now.
nonisolated(unsafe) var scriptPlaces: [String: () -> CGPoint?] = [:]

/// The middle of the topmost visible element with this id, else with this text, in the window.
private func place(of name: String, in root: LoomCoreView) -> CGPoint? {
    if let place = scriptPlaces[name] { return place() }
    var views: [LoomView] = []
    func visit(_ view: LoomCoreView) {
        if view.isHidden { return }
        if let loom = view as? LoomView { views.append(loom) }
        view.subviews.forEach(visit)
    }
    visit(root)
    func element(_ view: LoomView, _ matches: (Element) -> Bool) -> Element? {
        var found: Element?
        func visit(_ element: Element) {
            if matches(element), !view.rect(of: element).isEmpty { found = element }
            element.children.forEach(visit)
        }
        visit(view.runtime.root)
        return found
    }
    // "#id" is an id only, "#prefix*3" the fourth element whose id starts so.
    if name.hasPrefix("#") {
        let parts = name.dropFirst().split(separator: "*", maxSplits: 1).map(String.init)
        for view in views.reversed() {
            var found: [Element] = []
            func visit(_ element: Element) {
                let id = element.style.id
                if parts.count == 2 ? id.hasPrefix(parts[0]) : id == parts[0], !view.rect(of: element).isEmpty { found.append(element) }
                element.children.forEach(visit)
            }
            visit(view.runtime.root)
            guard let element = parts.count == 2 ? Int(parts[1]).flatMap({ found.indices.contains($0) ? found[$0] : nil }) : found.last else { continue }
            let rect = view.rect(of: element)
            return view.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
        }
        return nil
    }
    let tests: [(Element) -> Bool] = [{ $0.style.id == name }, { $0.style.text == name }, { $0.style.text.contains(name) || $0.style.accessibilityLabel == name }]
    for matches in tests {
        for view in views.reversed() {
            guard let element = element(view, matches) else { continue }
            let rect = view.rect(of: element), point = view.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
            if root.bounds.contains(point) { return point }
        }
    }
    return nil
}

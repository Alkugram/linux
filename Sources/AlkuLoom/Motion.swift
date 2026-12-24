import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// What moves by itself in every screen, as the Mac's screen hosts set it (LoomEmbeddedScreen.swift:107, LoomScreenController.swift:931):
/// what comes, goes or changes places in a document does so in 0.2 seconds, or in what its `meta structuralAnimation` says.
///
/// The Mac hands a screen its content before it is first drawn. Ours comes in pieces over the first turns of the main loop,
/// so a screen starts to move only after `settling`; nothing moves while the window changes its size, or with animations off.
public enum Motion {
    static let settling = 0.4, afterResize = 0.2

    private final class Entry {
        weak var view: LoomView?
        let duration: Double
        var settled = false
        init(_ view: LoomView, _ duration: Double) { self.view = view; self.duration = duration }
    }
    nonisolated(unsafe) private static var entries: [ObjectIdentifier: Entry] = [:]
    nonisolated(unsafe) private static var held = 0
    nonisolated(unsafe) private static var holds = 0
    nonisolated(unsafe) private static var observer: NSObjectProtocol?

    /// Everything takes this many times as long: for looking at a motion picture by picture (`--slow`).
    public static var slowness = 1.0
    public static func after(_ seconds: Double, _ body: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + seconds * slowness, execute: body) }
    /// Slows a window's layers by `slowness`; what the timers of this file and the slides end waits as long.
    public static func slow(_ layer: LoomCALayer, by factor: Double) {
        guard factor > 1 else { return }
        slowness = factor
        let now = LoomCACurrentMediaTime()
        (layer.beginTime, layer.timeOffset, layer.speed) = (now, now, Float(1 / factor))
    }

    /// Whether anything may move: "Interface Animations" in Power Saving and the desktop's own setting.
    public static var allowed: Bool { !PlatformAccessibilitySettings.reduceMotion }

    /// Every LoomView made from now on (a plugin factory is asked about each).
    public static func install() {
        guard observer == nil else { return }
        observer = PlatformAccessibilitySettings.notificationCenter.addObserver(forName: PlatformAccessibilitySettings.displayOptionsDidChangeNotification, object: nil, queue: nil) { _ in refresh() }
        LoomPlugins.register { view, document in
            adopt(view, duration: document.meta["structuralAnimation"]?.asDouble ?? 0.2)
            return nil
        }
    }

    static func adopt(_ view: LoomView, duration: Double) {
        if entries.count > 64 { entries = entries.filter { $0.value.view != nil } }
        let entry = Entry(view, duration)
        entries[ObjectIdentifier(view)] = entry
        view.structuralAnimation = 0
        guard duration > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + settling) { entry.settled = true; apply(entry) }
    }

    /// Changes in `view` land at once until `seconds` have passed (another folder, another chat).
    public static func settle(_ view: LoomView, for seconds: Double) {
        guard let entry = entries[ObjectIdentifier(view)], entry.view === view, entry.duration > 0 else { return }
        entry.settled = false
        apply(entry)
        let next = Entry(view, entry.duration)
        entries[ObjectIdentifier(view)] = next
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { next.settled = true; apply(next) }
    }

    /// The window has another size: everything follows its edges at once.
    public static func hold() {
        held += 1
        if holds == 0 { holds = 1; refresh() }
        let mine = held
        DispatchQueue.main.asyncAfter(deadline: .now() + afterResize) {
            guard mine == held else { return }
            holds = 0
            refresh()
        }
    }
    public static var isHeld: Bool { holds > 0 }

    private static func apply(_ entry: Entry) {
        guard let view = entry.view, entries[ObjectIdentifier(view)] === entry else { return }
        let moves = entry.settled && holds == 0 && allowed
        view.structuralAnimation = moves ? entry.duration : 0
        // A document whose own animations have to stop as well says so with a state `anim`.
        if view.runtime.value(of: "anim") == .bool(!moves) { view.runtime.set("anim", .bool(moves)) }
    }
    private static func refresh() { for entry in entries.values { apply(entry) } }
}

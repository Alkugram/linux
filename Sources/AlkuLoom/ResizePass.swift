import Foundation
import LoomPlatform
import LoomUI
import LoomUICore

/// One new size, one frame. A width reaches the screen in steps: the shell places the panes, their models make rows and
/// records for it, the documents take those. Each step used to wait for the main queue, and long texts for a queue of
/// their own, so that a window's right side followed its edge some frames late. AppKit has all of it done in the layout
/// that draws the size (ChatLoomHistoryModel.frameDidChange lays the visible rows out at once); a pass does the same:
/// what its change leads to is run before it returns, whatever put it off.
public enum ResizePass {
    public private(set) static var isRunning = false
    private static var owners: Set<ObjectIdentifier> = []
    private static var work: [() -> Void] = []
    /// ALKUGRAM_TRACE_RESIZE=1 prints how long each pass took.
    private static let traces = ProcessInfo.processInfo.environment["ALKUGRAM_TRACE_RESIZE"] != nil
    /// Rounds a pass takes at most: a document's height that changes a pane that changes a document again.
    static let rounds = 5

    public static func timed(_ what: @autoclosure () -> String, _ body: () -> Void) {
        guard traces else { return body() }
        let start = ProcessInfo.processInfo.systemUptime
        body()
        let took = (ProcessInfo.processInfo.systemUptime - start) * 1000
        if took > 1 { FileHandle.standardError.write(Data(String(format: "  %@ %.2f ms\n", what(), took).utf8)) }
    }

    /// While a pass runs, leaves it `body` to do, once for each owner; false outside of one, where the caller waits as it
    /// always does.
    public static func takes(_ owner: AnyObject, _ body: @escaping () -> Void) -> Bool {
        guard isRunning else { return false }
        if owners.insert(ObjectIdentifier(owner)).inserted { work.append(body) }
        return true
    }

    /// Does what was left to the pass so far.
    public static func settleModels() {
        guard isRunning else { return }
        while !work.isEmpty {
            let now = work
            work = []
            owners = []
            for body in now { timed("rows", body) }
        }
    }

    /// Runs `change`, then everything it led to in the documents under `root`. A change within a pass belongs to it.
    /// `window`: the window itself has another size, so what a narrower or wider line made anew does not fade in either.
    /// `quiet`: what the documents show instead of what stood there takes its place at once, neither fades over the other.
    public static func run(in root: LoomCoreView, window: Bool = false, quiet: Bool = false, _ change: () -> Void) {
        guard !isRunning else { return change() }
        isRunning = true
        let start = ProcessInfo.processInfo.systemUptime
        defer {
            isRunning = false
            if traces { FileHandle.standardError.write(Data(String(format: "resize pass %.0fx%.0f %.2f ms\n", root.bounds.width, root.bounds.height, (ProcessInfo.processInfo.systemUptime - start) * 1000).utf8)) }
        }
        let before = running(in: root)
        change()
        var first = true
        for _ in 0..<rounds {
            settleModels()
            var changed = false
            eachShown(root) { view in
                guard first ? view.hasPendingUpdate : view.runtime.hasPendingChanges else { return }
                timed("document \(Int(view.frame.width))x\(Int(view.frame.height))") { view.updateNow(quietAppears: quiet) }
                changed = true
            }
            first = false
            guard changed || !work.isEmpty else { break }
        }
        settleModels()
        still(root, keeping: before, appearances: window || quiet, leavings: quiet)
    }

    /// What a layer's animations are kept under that move or stretch it from where it was: an element with `.animation()` in its
    /// document gets them for every new place, that of a resize too. (Leaving, and what the hosts add, have keys of their own.)
    static func moves(_ key: String) -> Bool {
        ["position", "bounds", "path", "shadowPath"].contains(key) || key.hasPrefix("loom.residual")
    }

    /// The same for what fades or grows in because it was not there before.
    static func appears(_ key: String) -> Bool { key == "appear" || key == "appearOpacity" }

    /// And for what fades out: its layer is clear without the animation, whose end takes it away.
    static func leaves(_ key: String) -> Bool { key == "retire" }

    private static func eachMove(_ layer: LoomCALayer, _ body: (LoomCALayer, String, LoomCAAnimation) -> Void) {
        for key in layer.animationKeys() ?? [] where moves(key) || appears(key) || leaves(key) {
            if let animation = layer.animation(forKey: key) { body(layer, key, animation) }
        }
        for child in layer.sublayers ?? [] { eachMove(child, body) }
        if let mask = layer.mask { eachMove(mask, body) }
    }

    private static func running(in root: LoomCoreView) -> [ObjectIdentifier: LoomCAAnimation] {
        var found: [ObjectIdentifier: LoomCAAnimation] = [:]
        if let layer = root.layer { eachMove(layer) { found[ObjectIdentifier($2)] = $2 } }
        return found
    }

    /// Ends the moves this pass started: what a window's edge carries along is not on its way anywhere. One that ran before
    /// goes on.
    private static func still(_ root: LoomCoreView, keeping before: [ObjectIdentifier: LoomCAAnimation], appearances: Bool, leavings: Bool) {
        guard let layer = root.layer else { return }
        var started: [(LoomCALayer, String)] = []
        eachMove(layer) { if before[ObjectIdentifier($2)] == nil { started.append(($0, $1)) } }
        for (layer, key) in started where moves(key) || appears(key) && appearances || leaves(key) && leavings { layer.removeAnimation(forKey: key) }
    }

    /// The documents on screen under `view`: a hidden one is brought up to date when it is shown, as before.
    static func eachShown(_ view: LoomCoreView, _ body: (LoomView) -> Void) {
        guard !view.isHidden else { return }
        if let view = view as? LoomView, view.bounds.width > 0, view.bounds.height > 0 { body(view) }
        for child in view.subviews { eachShown(child, body) }
    }
}

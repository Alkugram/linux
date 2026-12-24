import AlkuLoom
import Foundation
import LoomPlatform
import LoomUI

/// Press and hold on a sticker, an emoji or a GIF of the panels, the reaction picker and a set's window, or on a sticker in the
/// history.
func installMediaPeek(_ app: AppContext, history: LoomView, clicks: HistoryClicks) {
    let peek = MediaPeek.shared, view = makeView("alkugram.peek"), layer = FloatingHost(view) { CGRect(origin: .zero, size: $0) }
    peek.install(view)
    var pointer = CGPoint.zero
    app.shell.overlays += [layer] // over the modals too
    func source(_ root: LoomCoreView, _ point: CGPoint) -> LoomView? {
        // The deepest view with a media cell there; the last subview is the topmost.
        for child in root.subviews.reversed() where !child.isHidden && child !== layer && child.convert(child.bounds, to: nil).contains(point) {
            if let found = source(child, point) { return found }
        }
        if let loom = root as? LoomView, MediaPeek.cell(loom, at: loom.convert(point, from: nil)) != nil { return loom }
        return nil
    }
    peek.onPeek = {
        guard let found = source(app.shell, pointer) else { return }
        // The modals come to the front when the first one opens.
        layer.removeFromSuperview()
        app.shell.addSubview(layer)
        layer.frame = app.shell.bounds
        layer.relayout()
        peek.show(found, at: pointer, in: app.shell.bounds.size)
    }
    peek.accepts = { [weak history] view, point in
        guard view === history else { return true }
        return clicks.hit(in: view, at: point)?.target.hasPrefix("stickerset:") == true
    }
    clicks.onHold = { view, point, target in
        guard target.hasPrefix("stickerset:") else { return false }
        pointer = view.convert(point, to: nil)
        peek.onPeek?()
        return peek.isOpen
    }
    let before = app.window.onDivider
    app.window.onDivider = { event in
        switch event.type {
        case .leftMouseDown: pointer = event.locationInWindow; peek.close()
        case .leftMouseDragged: pointer = event.locationInWindow; peek.move(pointer, in: app.shell.bounds.size)
        case .leftMouseUp: peek.close()
        default: break
        }
        return before?(event) ?? false
    }
}

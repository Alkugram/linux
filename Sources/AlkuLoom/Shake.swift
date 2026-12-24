import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// The Mac's shake of something that is not right (Loom's LoomView.addShake): 3 points to each side, four times in
/// 0.04-second steps.
public enum Shake {
    static func add(to layer: LoomCALayer) {
        let a: CGFloat = 3
        let animation = LoomCABasicAnimation(keyPath: "position")
        animation.duration = 0.04
        animation.repeatCount = 4
        animation.autoreverses = true
        animation.isRemovedOnCompletion = true
        animation.fromValue = CGPoint(x: layer.position.x - a, y: layer.position.y)
        animation.toValue = CGPoint(x: layer.position.x + a, y: layer.position.y)
        layer.add(animation, forKey: "position")
    }

    /// A form's `ui.shake(id)`: the field (or row) shakes, turning red for a moment, a field gets the focus with its
    /// text selected, and the display beeps (LoomInputControl.shake; the red is ours). `silent`: the shake alone.
    @discardableResult
    public static func field(_ view: LoomView, _ id: String, red: RGBA, silent: Bool = false) -> Bool {
        guard let element = view.element(id: id) else { return false }
        if silent { return whole(view, id) }
        let focused = view.focusField(id: id)
        view.shakeWhole(id: id)
        if focused, let field = view.textInputResponder(id: id) {
            field.keyDown(with: LoomInputEvent(type: .keyDown, locationInWindow: .zero, timestamp: ProcessInfo.processInfo.systemUptime,
                                               window: view.window, modifierFlags: .control, characters: "a", charactersIgnoringModifiers: "a"))
        }
        var tinted: Element? = element
        while let e = tinted, !(e.renderObject is LoomCALayer) { tinted = e.parent }
        guard let layer = tinted?.renderObject as? LoomCALayer else { return true }
        let flash = LoomCABasicAnimation(keyPath: "backgroundColor")
        flash.duration = 0.6
        flash.isRemovedOnCompletion = true
        flash.timingFunction = LoomCAMediaTimingFunction(name: .easeIn)
        flash.fromValue = RGBA(red.r, red.g, red.b, 0.35).loom
        flash.toValue = layer.backgroundColor ?? RGBA(red.r, red.g, red.b, 0).loom
        layer.add(flash, forKey: "alkugram.shake.red")
        return true
    }

    /// Shakes a whole view, for something that is open already (addShake(beep:)).
    public static func view(_ view: LoomCoreView) {
        view.wantsLayer = true
        if let layer = view.layer { add(to: layer) }
    }

    /// Shakes the layers of the element `id`. Returns false when it is not on screen.
    @discardableResult
    public static func whole(_ view: LoomView, _ id: String) -> Bool {
        guard let element = view.element(id: id) else { return false }
        var found = false
        func shake(_ e: Element) {
            if let layer = e.renderObject as? LoomCALayer { add(to: layer); found = true } else { e.children.forEach(shake) }
        }
        shake(element)
        return found
    }
}

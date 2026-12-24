import Foundation
import LoomPlatform
import LoomUI
import LoomUICore

/// The Mac's layer animations (LoomNative's CAAnimationUtils), over whatever a view's document does itself.
extension Motion {
    enum Curve { case easeOut, spring }

    /// `makeSpringAnimation` ("spring": mass 3, stiffness 1000, damping 500, half a second of it played in `seconds`), or easeOut.
    static func animation(_ path: String, from: Double, to: Double, seconds: Double, _ curve: Curve = .easeOut, additive: Bool = false) -> LoomCABasicAnimation {
        let animation: LoomCABasicAnimation
        switch curve {
        case .easeOut:
            animation = LoomCABasicAnimation(keyPath: path)
            animation.duration = seconds
            animation.timingFunction = LoomCAMediaTimingFunction(name: .easeOut)
        case .spring:
            let spring = LoomCASpringAnimation(keyPath: path)
            (spring.mass, spring.stiffness, spring.damping, spring.initialVelocity) = (3, 1000, 500, 0)
            spring.duration = 0.5
            spring.speed = Float(0.5 / seconds)
            animation = spring
        }
        animation.fromValue = NSNumber(value: from)
        animation.toValue = NSNumber(value: to)
        animation.isAdditive = additive
        return animation
    }

    static func fade(_ layer: LoomCALayer?, from: Double, to: Double = 1, seconds: Double, _ curve: Curve = .easeOut) {
        guard let layer, allowed else { return }
        layer.add(animation("opacity", from: from, to: to, seconds: seconds, curve), forKey: "motion.opacity")
    }

    /// From `x`, `y` points beside its place into it.
    static func move(_ layer: LoomCALayer?, x: CGFloat = 0, y: CGFloat = 0, seconds: Double, _ curve: Curve = .easeOut) {
        guard let layer, allowed else { return }
        if x != 0 { layer.add(animation("position.x", from: Double(x), to: 0, seconds: seconds, curve, additive: true), forKey: "motion.x") }
        if y != 0 { layer.add(animation("position.y", from: Double(y), to: 0, seconds: seconds, curve, additive: true), forKey: "motion.y") }
    }

    /// Modal.show with `bottomToCenter`: the card springs up by 100 points in 0.2 seconds and into sight in 0.25, the window darkens in 0.15.
    public static func openCard(_ view: LoomView, card: String, with more: [LoomCALayer?] = [], dims: [String]) {
        guard allowed, view.window != nil else { return }
        view.updateNow()
        for layer in [view.layer(of: card)] + more {
            fade(layer, from: 0.1, seconds: 0.25, .spring)
            move(layer, y: 100, seconds: 0.2, .spring)
        }
        for id in dims { fade(view.layer(of: id), from: 0, seconds: 0.15) }
    }
    /// Modal.close: all of it fades in 0.25.
    public static func closeCard(_ views: [LoomCoreView], in host: LoomCoreView) { fadeAway(views, in: host, seconds: 0.25) }

    /// What `views` show stays as a picture over `host` and fades away while they are gone already.
    static func fadeAway(_ views: [LoomCoreView], in host: LoomCoreView, seconds: Double, _ curve: Curve = .easeOut) {
        guard allowed, host.window != nil else { return }
        for view in views where !view.isHidden {
            guard let picture = PictureView(of: view) else { continue }
            picture.frame = host.convert(view.bounds, from: view)
            host.addSubview(picture)
            picture.layer?.opacity = 0
            fade(picture.layer, from: 1, to: 0, seconds: seconds, curve)
            after(seconds) { [weak picture] in picture?.removeFromSuperview(); LoomTransaction.flush() }
        }
    }
}

extension LoomView {
    /// The layer an element is drawn in.
    func layer(of id: String) -> LoomCALayer? { element(id: id)?.renderObject as? LoomCALayer }
}

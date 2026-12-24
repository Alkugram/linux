import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// A reaction the user puts flies from the strip or the picker into its chip and plays its effect there (ChatDrawnReactionLanding).
/// The flight: parabollicReactionAnimation, 0.2 seconds (0.5 a large one), twice as large halfway. A click on a chip: the effect alone.
public final class ReactionLanding {
    private let history: ChatHistoryLibrary, view: LoomView, effects: MessageEffects, emoji: CustomEmoji
    private let host: LoomCoreView
    /// The server's answer is waited for this long.
    static let patience = 4.0, look = 0.03

    public init(history: ChatHistoryLibrary, view: LoomView, effects: MessageEffects, emoji: CustomEmoji, over host: LoomCoreView) {
        (self.history, self.view, self.effects, self.emoji, self.host) = (history, view, effects, emoji, host)
    }

    /// The icon of a reaction of the user's, in the history's view; nil: not in sight.
    public static func icon(_ key: String, message: Int64, in history: ChatHistoryLibrary, _ view: LoomView) -> CGRect? {
        guard let icon = history.reactionIcon(key, message: message), let row = view.element(id: "m\(icon.row)") else { return nil }
        let place = view.rect(of: row)
        return icon.frame.offsetBy(dx: place.minX, dy: place.minY)
    }

    /// `source`: where it was picked, in `host`.
    public func put(_ key: String, big: Bool, on message: HistoryMessage, from source: CGPoint?) {
        wait(key, big, message, source, until: ProcessInfo.processInfo.systemUptime + Self.patience)
    }

    private func wait(_ key: String, _ big: Bool, _ message: HistoryMessage, _ source: CGPoint?, until end: Double) {
        guard history.chatId == message.chatId, ProcessInfo.processInfo.systemUptime < end else { return }
        guard let icon = Self.icon(key, message: message.id, in: history, view) else {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.look) { [weak self] in self?.wait(key, big, message, source, until: end) }
            return
        }
        guard let source, Motion.allowed, fly(key, big, message, from: source, to: host.convert(icon, from: view)) else { return land(key, big, message) }
        LoomTransaction.flush()
    }

    private func fly(_ key: String, _ big: Bool, _ message: HistoryMessage, from source: CGPoint, to target: CGRect) -> Bool {
        guard let place = history.reactionIcon(key, message: message.id), let root = view.layer, let layer = iconLayer(place), let here = Self.icon(key, message: message.id, in: history, view) else { return false }
        HistoryMotion.settle(layer) // a chip that has just come is still clear
        guard let picture = HistoryMotion.picture(.init(layers: [layer], frame: here), root) else { return false }
        let seconds = big ? 0.5 : 0.2, flying = PictureHost(frame: target)
        flying.wantsLayer = true
        picture.frame = CGRect(origin: .zero, size: target.size)
        picture.opacity = 1
        flying.layer?.addSublayer(picture)
        host.addSubview(flying)
        // The chip has none yet when this is its first.
        if place.alone {
            let hide = Motion.animation("opacity", from: 0, to: 0, seconds: seconds)
            layer.add(hide, forKey: "reaction.conceal")
        }
        let path = Self.path(from: source, to: CGPoint(x: target.midX, y: target.midY)), end = path[path.count - 1]
        for (name, values) in [("position.x", path.map { $0.x - end.x }), ("position.y", path.map { $0.y - end.y })] {
            let animation = LoomCAKeyframeAnimation(keyPath: name)
            animation.values = values.map { NSNumber(value: Double($0)) }
            animation.duration = seconds
            animation.isAdditive = true
            flying.layer?.add(animation, forKey: "reaction." + name)
        }
        let scale = LoomCAKeyframeAnimation(keyPath: "transform.scale")
        scale.values = [1, 2, 1].map { NSNumber(value: $0) }
        scale.duration = seconds
        flying.layer?.add(scale, forKey: "reaction.scale")
        Motion.after(seconds) { [weak self, weak flying] in
            flying?.removeFromSuperview()
            self?.land(key, big, message)
            LoomTransaction.flush()
        }
        return true
    }

    /// Ids of a row's elements repeat in every row with the same reaction.
    private func iconLayer(_ place: (row: Int, id: String, frame: CGRect, alone: Bool)) -> LoomCALayer? {
        view.element(id: "m\(place.row)").flatMap { view.element(id: "reaction-icon-" + place.id, within: $0) }?.renderObject as? LoomCALayer
    }

    /// generateParabollicMotionKeyframes, y downwards: the middle lies 50 points beyond the start, away from the target.
    static func path(from: CGPoint, to: CGPoint, steps: Int = 10) -> [CGPoint] {
        let middle = from.y + (to.y < from.y ? 50 : -50), straight = abs(from.y - to.y) < 5 && abs(from.x - to.x) < 5
        return (0 ... steps).map { step in
            let t = CGFloat(step) / CGFloat(steps)
            let x = from.x + (to.x - from.x) * t
            if straight { return CGPoint(x: x, y: from.y + (to.y - from.y) * t) }
            return CGPoint(x: x, y: from.y * (2 * t - 1) * (t - 1) + middle * 4 * t * (1 - t) + to.y * t * (2 * t - 1))
        }
    }

    private func land(_ key: String, _ big: Bool, _ message: HistoryMessage) {
        guard PowerSaving.allows("emoji_effects") else { return }
        for (part, center) in big ? [("effect_animation", false), ("activate_animation", true)] : [("around_animation", false), ("center_animation", true)] {
            play(key, part, big, center, message, tries: 20)
        }
    }

    /// Its file may still have to come.
    private func play(_ key: String, _ part: String, _ big: Bool, _ center: Bool, _ message: HistoryMessage, tries: Int) {
        guard history.loadsFromServer else {
            if !center, let clip = ChatHistoryLibrary.demoClip("sticker.tgs") { effects.start(message, path: clip, reaction: key, big: big, center: false) }
            return
        }
        if let path = emoji.reactionFile(key, part).flatMap({ history.animationPath($0) }) { return effects.start(message, path: path, reaction: key, big: big, center: center) }
        guard tries > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.play(key, part, big, center, message, tries: tries - 1) }
    }
}

extension MessageEffects {
    public func reactionPlace(_ effect: Playing, icon: CGRect, room: CGFloat) -> CGRect { Self.reactionFrame(icon, big: effect.big, center: effect.center, room: room) }
}

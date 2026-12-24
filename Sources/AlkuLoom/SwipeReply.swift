import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// Two fingers that sweep a message to the left reply to it (ChatController+WindowHandlers.swift "chat-reply-swipe", ChatLoomDrawnReveal):
/// the row follows them, slower the further it goes, an arrow comes in beside it, and past 100 points the message is answered on letting go.
public final class SwipeReply {
    static let threshold: CGFloat = 100, inset: CGFloat = 4, side: CGFloat = 33
    static let success = 0.35, back = 0.2, leave = 0.3
    private static let key = "history.swipe"

    private let motion: HistoryMotion, history: ChatHistoryLibrary, arrow: LoomView
    private let reply: (Int64) -> Void
    private var row: Int?, way: CGFloat = 0, delta: CGFloat = 0, frame = CGRect.zero
    private var reached: Double?, turn = 0
    /// A sweep that began up or down stays the list's until the fingers leave.
    private var refused = false

    public init(_ motion: HistoryMotion, history: ChatHistoryLibrary, arrow: LoomView, reply: @escaping (Int64) -> Void) {
        (self.motion, self.history, self.arrow, self.reply) = (motion, history, arrow, reply)
        arrow.isHidden = true
    }

    /// min(300, width) · log2(|delta| + 1) · log2(min(300, width)) / 100, never more than the fingers went.
    static func damped(_ way: CGFloat, width: CGFloat) -> CGFloat {
        let room = min(300, width)
        return min(room * log2(abs(way) + 1) * log2(room) / 100, abs(way))
    }

    /// A two-finger scroll over the history; true: it is ours. `row`: the message under the pointer that may be answered.
    public func scroll(_ event: LoomInputEvent, row find: () -> Int?) -> Bool {
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            defer { refused = false }
            guard row != nil else { return false }
            end(answers: event.phase.contains(.ended) && delta <= -Self.threshold)
            return true
        }
        guard event.hasPreciseScrollingDeltas else { return false }
        if row == nil {
            if event.phase.contains(.began) { refused = false }
            guard !refused else { return false }
            let (x, y) = (event.scrollingDeltaX, event.scrollingDeltaY)
            guard x < 0, abs(x) > abs(y), let found = find(), let target = motion.target(key: found) else { refused = x != 0 || y != 0; return false }
            (row, way, delta, frame, reached) = (found, 0, 0, target.frame, nil)
            turn += 1
        }
        way = min(0, way + event.scrollingDeltaX)
        move()
        return true
    }

    private func move() {
        guard let row, let target = motion.target(key: row) else { return }
        frame = target.frame
        delta = -Self.damped(way, width: frame.width)
        for layer in target.layers {
            let hold = Motion.animation("position.x", from: Double(delta), to: Double(delta), seconds: 3600, additive: true)
            layer.add(hold, forKey: Self.key)
        }
        if delta <= -Self.threshold, reached == nil { reached = LoomCACurrentMediaTime(); tick(turn) }
        draw(leaving: false)
    }

    private func end(answers: Bool) {
        guard let row else { return }
        for layer in motion.target(key: row)?.layers ?? [] {
            layer.removeAnimation(forKey: Self.key)
            Motion.move(layer, x: delta, seconds: Self.back)
        }
        if answers, let id = history.messageId(forRow: row) { reply(id) }
        draw(leaving: true)
        self.row = nil
        let mine = turn
        Motion.after(Self.leave) { [weak self] in
            guard let self, mine == self.turn else { return }
            self.arrow.isHidden = true
            self.arrow.runtime.set("r", .null)
            LoomTransaction.flush()
        }
    }

    /// The ring that spreads as the threshold is passed.
    private func tick(_ mine: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in
            guard let self, mine == self.turn, self.row != nil, let reached = self.reached else { return }
            self.draw(leaving: false)
            LoomTransaction.flush()
            if LoomCACurrentMediaTime() - reached < Self.success { self.tick(mine) }
        }
    }

    private func draw(leaving: Bool) {
        let progress = min(1, max(0, -delta / Self.threshold)), ok = reached != nil
        let ahead = min(1, progress * 1.2)
        let time = reached.map { LoomCACurrentMediaTime() - $0 }
        let spread = Self.spread(at: time ?? Self.success)
        var fields: [String: Value] = [
            "x": .num(Double(frame.maxX + (leaving ? 0 : delta) + Self.inset)), "y": .num(Double(floor(frame.midY - Self.side / 2))),
            "sf": .string(history.swipeColors.half.hex), "c": .string(history.swipeColors.fill.hex),
            "i": .string("icon.chatShare@" + history.swipeColors.icon.hex),
            "sp": .num(Double(progress)), "p": .num(Double(progress)), "fp": .num(Double(ok ? progress : ahead)), "co": .num(ok ? Double(progress) : 1),
            "s": .num(leaving ? 0.2 : ok ? (spread.scale ?? Double(progress)) : 0.65 + Double(ahead) * 0.35),
            "o": .num(leaving ? 0 : 1), "ok": .bool(ok), "out": .bool(leaving), "ra": .null, "rao": .num(0), "fa": .null,
        ]
        if ok {
            if let ring = spread.ring { fields["ra"] = .string(Self.annulus(ring.outer, ring.inner)); fields["rao"] = .num(ring.alpha) }
            fields["fa"] = .string(Self.annulus(spread.fill.outer, spread.fill.inner))
        }
        arrow.isHidden = false
        arrow.runtime.set("r", .record(LoomRecord(fields)))
    }

    /// ChatLoomDrawnRowMotion.success: a ring from 16.5 to 35 in 0.3 seconds, the circle's line filling it, a swell of a tenth in 0.35.
    static func spread(at t: Double) -> (ring: (outer: Double, inner: Double, alpha: Double)?, fill: (outer: Double, inner: Double), scale: Double?) {
        let line = min(1, max(0, t / 0.3))
        var ring: (outer: Double, inner: Double, alpha: Double)?
        if t < 0.3 {
            let radius = 16.5 + 18.5 * Self.spring(t * 0.5 / 0.3), width = 2 * (1 - line)
            ring = (radius + width / 2, max(0, radius - width / 2), 1 - Self.ease(0, line))
        }
        let radius = 16.5 - 9 * line, width = 2 + 16 * line
        let scale = t < 0.2 ? 1 + 0.1 * Self.ease(0.42, t / 0.2) : t < success ? 1.1 - 0.1 * Self.ease(0.42, (t - 0.2) / 0.15) : nil
        return (ring, (radius + width / 2, max(0, radius - width / 2)), scale)
    }
    /// cubic-bezier(x1, 0, 0.58, 1): easeOut with 0, easeInEaseOut with 0.42.
    private static func ease(_ x1: Double, _ t: Double) -> Double {
        var low = 0.0, high = 1.0
        for _ in 0 ..< 24 {
            let u = (low + high) / 2
            if 3 * x1 * u * (1 - u) * (1 - u) + 3 * 0.58 * u * u * (1 - u) + u * u * u < t { low = u } else { high = u }
        }
        return 3 * low * low * (1 - low) + low * low * low
    }
    /// ChatLoomDrawnRowMotion.springValue with mass 3, stiffness 1000, damping 500.
    static func spring(_ t: Double) -> Double {
        let omega = (1000.0 / 3).squareRoot(), zeta = 500 / (2 * 3000.0.squareRoot()), root = omega * (zeta * zeta - 1).squareRoot()
        let r1 = -zeta * omega + root, r2 = -zeta * omega - root
        return 1 - (r2 / (r2 - r1) * exp(r1 * t) - r1 / (r2 - r1) * exp(r2 * t))
    }

    static func annulus(_ outer: Double, _ inner: Double) -> String {
        func n(_ v: Double) -> String { String(format: "%.3f", v) }
        func circle(_ r: Double) -> String {
            let k = r * 0.5522847498, c = 36.5
            return "M\(n(c)) \(n(c - r)) C\(n(c + k)) \(n(c - r)) \(n(c + r)) \(n(c - k)) \(n(c + r)) \(n(c)) C\(n(c + r)) \(n(c + k)) \(n(c + k)) \(n(c + r)) \(n(c)) \(n(c + r)) "
                + "C\(n(c - k)) \(n(c + r)) \(n(c - r)) \(n(c + k)) \(n(c - r)) \(n(c)) C\(n(c - r)) \(n(c - k)) \(n(c - k)) \(n(c - r)) \(n(c)) \(n(c - r)) Z"
        }
        return "M0 0 L0 0 M73 73 L73 73 " + circle(outer) + (inner > 0 ? " " + circle(inner) : "")
    }
}

extension ChatHistoryLibrary {
    var swipeColors: (fill: RGBA, half: RGBA, icon: RGBA) {
        let (fill, icon) = palette.bubbled ? (serviceFill, serviceText) : (palette["grayBackground"], palette["grayIcon"])
        var half = fill
        half.a = 0.6 // withAlphaComponent
        return (fill, half, icon)
    }
}

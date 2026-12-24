import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// A profile whose owner wears a collectible comes in with a small show (PeerInfoProfileHeader.runGiftStatusIntroIfNeeded):
/// the emoji fly out from behind the photo, the gifts after them, and the collectible's name stands over its badge until the
/// next click or turn of the wheel, five seconds at most (PeerInfoPageHeaderTooltip).
final class ProfileIntro {
    static let coverDelay = 0.2, coverTime = 0.4, tooltipDelay = 0.5, tooltipTime = 5.0
    private var token = 0
    private(set) var didRun = false
    private var stop: (() -> Void)?
    private var monitor: Any?
    private let show: (Bool) -> Void

    /// `show`: the name comes or goes.
    init(show: @escaping (Bool) -> Void) { self.show = show }

    /// `spread` is told how far the emoji are out, 0…1.
    func run(in view: LoomView, moves: Bool, spread: @escaping (Double) -> Void) {
        didRun = true
        token += 1
        let token = self.token, began = MediaClock.now()
        if moves {
            spread(0)
            stop = view.loomFrames(maxFps: 60) { [weak self] _ in
                let t = (MediaClock.now() - began - Self.coverDelay) / Self.coverTime
                spread(Self.spring(t))
                if t >= 1 { self?.stop?(); self?.stop = nil }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.tooltipDelay) { [weak self, weak view] in
            guard let self, self.token == token, let view, view.window != nil, !view.isHiddenOrHasHiddenAncestor else { return }
            self.show(true)
            self.monitor = LoomInputEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
                self?.hide()
                return event
            }
            LoomTransaction.flush()
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.tooltipTime) { [weak self] in if self?.token == token { self?.hide(); LoomTransaction.flush() } }
        }
    }

    func hide() {
        guard let monitor else { return }
        LoomInputEvent.removeMonitor(monitor)
        self.monitor = nil
        show(false)
    }

    /// Another profile.
    func reset() {
        token += 1
        stop?(); stop = nil
        hide()
        didRun = false
    }

    /// Telegram's spring as a curve, as the Mac's documents have it.
    static func spring(_ t: Double) -> Double {
        guard t > 0, t < 1 else { return min(1, max(0, t)) }
        var low = 0.0, high = 1.0
        func bezier(_ s: Double, _ a: Double, _ b: Double) -> Double { 3 * (1 - s) * (1 - s) * s * a + 3 * (1 - s) * s * s * b + s * s * s }
        for _ in 0..<20 { let mid = (low + high) / 2; if bezier(mid, 0.38, 0.125) < t { low = mid } else { high = mid } }
        return bezier((low + high) / 2, 0.7, 1)
    }
}

/// The balloon with the collectible's name (PeerInfoTooltipLoomLibrary).
enum ProfileBalloon {
    static func size(text: CGSize) -> CGSize { CGSize(width: text.width + 22, height: text.height + 6 + 7) }
    static func left(size: CGSize, anchor: CGRect, width: CGFloat) -> CGFloat { min(max(10, anchor.midX - size.width / 2), width - size.width - 10).rounded(.down) }

    /// The outline: a rounded bar with an arrow down at `arrow`. `line`, `curve` and `move` take it.
    private static func walk(_ size: CGSize, _ arrow: CGFloat, move: (Double, Double) -> Void, line: (Double, Double) -> Void, curve: (Double, Double, Double, Double, Double, Double) -> Void) {
        let w = Double(size.width), h = Double(size.height) - 7, r = min(10, h / 2), k = r * 0.4477
        let tip = min(max(Double(arrow), r + 9), w - r - 9)
        move(r, 0)
        line(w - r, 0); curve(w - k, 0, w, k, w, r)
        line(w, h - r); curve(w, h - k, w - k, h, w - r, h)
        line(tip + 9, h)
        line(tip + 1.4, h + 6.2)
        // The quadratic curve to (tip - 1.4) by way of (tip, h + 7.4).
        curve(tip + 1.4 / 3, h + 7, tip - 1.4 / 3, h + 7, tip - 1.4, h + 6.2)
        line(tip - 9, h)
        line(r, h); curve(k, h, 0, h - k, 0, h - r)
        line(0, r); curve(0, k, k, 0, r, 0)
    }

    static func svg(_ size: CGSize, arrow: CGFloat) -> String {
        func n(_ v: Double...) -> String { v.map { String(format: "%.3f", $0) }.joined(separator: " ") }
        let w = Double(size.width), h = Double(size.height)
        var out = "M0 0 L0 0 M\(n(w, h)) L\(n(w, h))"
        walk(size, arrow, move: { out += " M\(n($0, $1))" }, line: { out += " L\(n($0, $1))" }, curve: { out += " C\(n($0, $1, $2, $3, $4, $5))" })
        return out + " Z"
    }

    /// The edge the light runs along: `name` is "<width>x<height>x<arrow>".
    static func edge(_ name: String, scale: Double) -> LoomCGImage? {
        let n = name.split(separator: "x").compactMap { Double($0) }
        guard n.count == 3 else { return nil }
        let w = Int((n[0] * scale).rounded(.up)), h = Int((n[1] * scale).rounded(.up))
        guard w > 0, h > 0, let canvas = Canvas(width: w, height: h) else { return nil }
        let path = PathBuilder(), s = scale
        walk(CGSize(width: n[0], height: n[1]), CGFloat(n[2]), move: { path.moveTo($0 * s, $1 * s) }, line: { path.lineTo($0 * s, $1 * s) },
             curve: { path.cubicTo($0 * s, $1 * s, $2 * s, $3 * s, $4 * s, $5 * s) })
        path.close()
        canvas.pushClip(path, false)
        canvas.strokePath(path, RGBA.black.canvas, Canvas.StrokeStyle(width: 3 * s, cap: .butt, join: .miter, miter: 10, dashes: [], phase: 0), .identity)
        canvas.popClip()
        return LoomCGImage.bgra(canvas.pixels(), width: w, height: h)
    }

    /// giftTooltipColor over actionColor.
    static func color(inner: RGBA, outer: RGBA, isDark: Bool) -> RGBA {
        let base = outer.mixed(with: inner, 0.1), blend = isDark ? 0.0 : 1
        func overlay(_ c: Double) -> Double {
            let v = c < 0.5 ? 2 * c * blend : 1 - 2 * (1 - c) * (1 - blend)
            return c + (min(1, max(0, v)) - c) * 0.25
        }
        let action = RGBA(overlay(base.r), overlay(base.g), overlay(base.b))
        let (h, s, v) = SettingsControls.hsb(inner)
        let boosted = SettingsControls.channels(h, min(1, s * 2.2), min(1, v * 1.5))
        return RGBA(boosted.0, boosted.1, boosted.2).mixed(with: .white, 0.6).mixed(with: action, 0.5)
    }
}

extension ProfileLibrary {
    /// The name of the collectible worn as status.
    var wornGift: String? {
        guard !(kind == .saved && current?.fromChat == true), let worn = (userId != nil ? userRaw : chat?.raw)?.object("emoji_status")?.object("type"),
              worn.type == "emojiStatusTypeUpgradedGift", let title = worn.string("gift_title"), !title.isEmpty else { return nil }
        return title
    }

    /// `headerTooltip` of peer.info.page.loom: over the badge after the name.
    func balloon() -> Value {
        guard let title = wornGift, let look, let mark = badge() else { return .null }
        let text = texts.shape("profile.balloon", [TextPiece(title, LoomShapedFont.systemFont(ofSize: 11, weight: .semibold), .white)], maxWidth: 300)
        let size = ProfileBalloon.size(text: text.size), badge = Self.badgeSize(mark), name = shapedName(size: 18).size
        let before = verifierImage.isEmpty ? 0 : 22.0
        let start = (width / 2 - (Double(name.width) + badge.width + 5 + before) / 2).rounded(.down)
        let anchor = CGRect(x: start + before + Double(name.width) + 5, y: nameCenter - badge.height / 2 - 1, width: badge.width, height: badge.height)
        let left = ProfileBalloon.left(size: size, anchor: anchor, width: CGFloat(width)), arrow = anchor.midX - left
        let inner = look.first, outer = look.edge
        return .record([
            "w": .num(Double(size.width)), "h": .num(Double(size.height)), "path": .string(ProfileBalloon.svg(size, arrow: arrow)),
            "fill": .string(ProfileBalloon.color(inner: inner, outer: outer, isDark: appPalette().isDark).hex), "mask": .string("peerActions:balloon:\(Double(size.width))x\(Double(size.height))x\(Double(arrow))"),
            "text": .record(["spans": text.spans, "size": .num(11), "weight": .string("semibold"), "x": .num(11), "y": .num(3), "w": .num(Double(text.size.width)), "h": .num(Double(text.size.height)), "label": .string(title)]),
            "localX": .num(Double(left)), "containerX": .num(0), "containerY": .num(0), "anchorTop": .num(Double(anchor.minY)), "anchorBottom": .num(Double(anchor.maxY)),
            "flipped": .bool(true), "scale": .num(1), "arrowX": .num(Double(arrow)),
        ])
    }
}

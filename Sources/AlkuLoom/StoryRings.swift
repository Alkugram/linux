import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// The ring of an avatar whose owner has stories, as Telegram for macOS draws it (AvatarStoryIndicatorComponent): one
/// arc a story, 3 points apart, from the top clockwise, the seen ones first (1 point, grey) and the unseen ones after
/// (2 points, a vertical gradient: green to blue, light to dark green for close friends, pink to red for a live story;
/// the accent and grey on the monochrome themes).
public enum StoryRings {
    /// The window's palette (it changes with the theme).
    public static var palette: () -> Palette? = { nil }

    /// The hosted layer of a `Media("chatlist-ring:…")` or `Media("story-strip-ring:…")` element.
    public static func hostedLayer(_ element: Element) -> LoomHostedLayer? {
        StoryRingSpec(element.style.image) == nil ? nil : StoryRingHostedLayer()
    }

    /// The `StoryRing` fields of our own documents' records (chat header, profile): nil without stories.
    public static func record(_ ring: StoryRingState?, rounded: Bool = false) -> Value {
        guard let ring, let palette = palette() else { return .null }
        let colors = Colors(palette)
        func list(_ colors: [RGBA]) -> Value { .list(colors.map { .string($0.hex) }) }
        return .record([
            "count": .int(ring.total), "unseen": .int(ring.unseen), "active": .bool(ring.unseen > 0 || ring.live), "close": .bool(ring.closeFriends),
            "live": .bool(ring.live), "rounded": .bool(rounded), "colors": list(colors.basic), "closeColors": list(colors.close),
            "liveColors": list(colors.live), "seen": list(colors.seen),
        ])
    }

    struct Colors: Equatable {
        var basic: [RGBA], close: [RGBA], live: [RGBA], seen: [RGBA]

        init(_ palette: Palette) {
            let accent = palette["accent"], gray = palette["darkGrayText"]
            if palette.isMonochrome {
                basic = [accent, gray]
                close = [gray, accent]
                live = [accent, accent]
            } else {
                basic = [RGBA(hex: 0x34C76F), RGBA(hex: 0x3DA1FD)]
                close = [RGBA(hex: 0x7CD636), RGBA(hex: 0x26B470)]
                live = [RGBA(hex: 0xFF3777), RGBA(hex: 0xFF2D55)]
            }
            let dim = palette.isDark ? palette["grayText"].withAlpha(0.5) : RGBA(hex: 0xD8D8E1)
            seen = [dim, dim]
        }
    }
}

/// What a ring's image name says.
struct StoryRingSpec: Equatable {
    var state: StoryRingState
    var rounded = false
    var strip = false
    /// Your own story on its way: how much of the ring is drawn; and one that failed (red).
    var upload: Double?
    var failed = false

    init?(_ name: String) {
        let parts = name.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.first == "chatlist-ring", parts.count >= 4, let total = Int(parts[1]), let unseen = Int(parts[2]), total > 0 {
            state = StoryRingState(total: total, unseen: unseen, closeFriends: parts[3].hasPrefix("1"), live: parts[3].contains("l"))
            rounded = parts[3].contains("f")
        } else if parts.first == "story-strip-ring", parts.count >= 6, let total = Int(parts[3]), let unseen = Int(parts[4]), let flags = Int(parts[5]) {
            state = StoryRingState(total: total, unseen: unseen, closeFriends: flags & 2 != 0, live: flags & 4 != 0)
            strip = true
            failed = flags & 8 != 0
            if parts.count > 6, let share = Double(parts[6]) { upload = share / 100 }
        } else {
            return nil
        }
    }
}

final class StoryRingHostedLayer: LoomHostedLayer {
    private let ring = StoryRingLayer()
    var layer: LoomCALayer { ring }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        guard let spec = StoryRingSpec(element.style.image), let palette = StoryRings.palette() else { return }
        // The strip's segments part as it opens (the document hands its progress in `value`).
        let spacing = spec.strip ? max(0, min(1, CGFloat(element.style.value))) : 1
        ring.show(StoryRingLayer.Drawing(spec: spec, spacing: spacing, colors: StoryRings.Colors(palette), size: size, scale: scale))
    }
}

final class StoryRingLayer: LoomCALayer {
    struct Drawing: Equatable {
        var spec: StoryRingSpec
        var spacing: CGFloat
        var colors: StoryRings.Colors
        var size: CGSize
        var scale: CGFloat
    }

    private var drawing: Drawing?

    override init() {
        super.init()
        needsDisplayOnBoundsChange = true
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { nil }

    override func action(forKey event: String) -> LoomCAAction? { NSNull() }

    func show(_ next: Drawing) {
        contentsScale = next.scale
        guard next != drawing else { return }
        drawing = next
        setNeedsDisplay()
        turn(next.spec.upload != nil && !next.spec.failed && Motion.allowed)
    }

    /// While a story of one's own is sent its ring turns once in 2 seconds (AvatarStoryIndicatorComponent.swift:86).
    private func turn(_ turns: Bool) {
        guard turns != (animation(forKey: "rotation") != nil) else { return }
        guard turns else { return removeAnimation(forKey: "rotation") }
        let rotation = LoomCABasicAnimation(keyPath: "transform.rotation.z")
        rotation.fromValue = NSNumber(value: 0)
        rotation.toValue = NSNumber(value: 2 * Double.pi)
        rotation.duration = 2
        rotation.repeatCount = .infinity
        add(rotation, forKey: "rotation")
    }

    override func draw(in ctx: LoomCGContext) {
        guard let drawing else { return }
        if !contentsAreFlipped() {
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
        }
        let state = drawing.spec.state
        let size = bounds.size
        let active = state.unseen > 0 || state.live
        let width: CGFloat = active ? 2 : 1
        let colors = (state.live ? drawing.colors.live : state.closeFriends ? drawing.colors.close : drawing.colors.basic).map(\.loom)
        let seen = drawing.colors.seen.map(\.loom)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)

        func fill(_ path: LoomCGPath, _ colors: [LoomCGColor]) {
            guard let gradient = LoomCGGradient(colorsSpace: LoomCGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return }
            ctx.saveGState()
            ctx.addPath(path)
            ctx.replacePathWithStrokedPath()
            ctx.clip()
            ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            ctx.restoreGState()
        }

        if drawing.spec.failed || drawing.spec.upload != nil {
            ctx.setLineWidth(2)
            let center = CGPoint(x: size.width / 2, y: size.height / 2), radius = (size.width - 2) / 2
            let whole = LoomCGPath(ellipseIn: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1), transform: nil)
            guard let share = drawing.spec.upload, !drawing.spec.failed else { fill(whole, [RGBA(hex: 0xEB5545).loom, RGBA(hex: 0xEB5545).loom]); return }
            fill(whole, seen)
            let arc = LoomCGMutablePath()
            arc.move(to: CGPoint(x: center.x, y: center.y - radius))
            arc.addArc(center: center, radius: radius, startAngle: -.pi / 2, endAngle: -.pi / 2 + 2 * .pi * CGFloat(min(0.999, max(0.03, share))), clockwise: false)
            fill(arc, drawing.colors.basic.map(\.loom))
            return
        }
        let gap = 3 * drawing.spacing
        let radius = (size.width - width) / 2
        let segment = (2 * .pi * radius - gap * CGFloat(state.total)) / CGFloat(max(1, state.total))
        if !state.live, !drawing.spec.rounded, state.total > 1, state.total < 50, gap >= 2, radius > 0, segment >= 1 {
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let space = gap / radius, sweep = segment / radius
            func arcs(_ range: Range<Int>) -> LoomCGPath {
                let path = LoomCGMutablePath()
                for index in range {
                    let start = CGFloat(index) * (space + sweep) - .pi / 2 + space / 2
                    path.move(to: CGPoint(x: center.x + cos(start) * radius, y: center.y + sin(start) * radius))
                    path.addArc(center: center, radius: radius, startAngle: start, endAngle: start + sweep, clockwise: false)
                }
                return path
            }
            let split = state.total - state.unseen
            if split > 0 { fill(arcs(0 ..< split), seen) }
            if state.unseen > 0 { fill(arcs(split ..< state.total), colors) }
            if state.unseen > 0, split > 0, drawing.spacing < 1 {
                fill(arcs(0 ..< split), colors.map { $0.copy(alpha: 1 - drawing.spacing) ?? $0 })
            }
            return
        }
        let rect = CGRect(origin: .zero, size: size).insetBy(dx: width / 2, dy: width / 2)
        let outline = drawing.spec.rounded
            ? LoomCGPath(roundedRect: rect, cornerWidth: floor(size.width * 0.33), cornerHeight: floor(size.width * 0.33), transform: nil)
            : LoomCGPath(ellipseIn: rect, transform: nil)
        fill(outline, active ? colors : seen)
    }
}

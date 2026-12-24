import AlkuTheme
import Foundation
import LoomPlatform
import LoomUICore

/// EdgeEffectView at the chat's top and bottom: messages going under the header and the composer fade into a shade of the
/// wallpaper's average colour (`Wallpaper.edgeColor` at 0.6), and those at the top blur as well. Under all the glass.
public final class ChatEdges: LoomCoreView {
    private let blur = LoomCALayer(), blurMask = LoomCAGradientLayer()
    private let top = LoomCAGradientLayer(), bottom = LoomCAGradientLayer(), bottomMask = LoomCAGradientLayer()

    public override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        for part in [blur, top, bottom] {
            part.anchorPoint = .zero
            layer?.addSublayer(part)
        }
        blur.mask = blurMask
        bottom.mask = bottomMask
        for part in [blurMask, bottomMask] { part.anchorPoint = .zero }
        for part in [bottomMask] { (part.startPoint, part.endPoint) = (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5)) }
    }
    public required init?(coder: NSCoder) { nil }

    public override func hitTest(_ point: CGPoint) -> LoomCoreView? { nil }

    public var color = RGBA(0, 0, 0) { didSet { if color != oldValue { place() } } }

    /// Where the messages start under the header, and the composer's top; the window is `window` wide from `x` left of here.
    public func update(top: CGFloat, input: CGFloat, x: CGFloat, window: CGFloat) {
        guard (top, input, x, window) != edges else { return }
        edges = (top, input, x, window)
        place()
    }
    private var edges: (top: CGFloat, input: CGFloat, x: CGFloat, window: CGFloat) = (0, 0, 0, 0)

    public override func setFrameSize(_ size: CGSize) {
        super.setFrameSize(size)
        place()
    }

    /// Smootherstep from 1 to 0.
    static func fade(_ t: Double) -> Double { 1 - t * t * t * (t * (t * 6 - 15) + 10) }

    private func place() {
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        defer { LoomCATransaction.commit() }
        func shade(_ alpha: Double) -> LoomCGColor { LoomCGColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: alpha) }
        /// Full for `solid` points of `height`, then fading out over the rest.
        func fill(_ layer: LoomCAGradientLayer, solid: CGFloat, height: CGFloat, from first: Bool, _ value: (Double) -> LoomCGColor) {
            let steps = 16, start = Double(solid / max(1, height))
            var stops = [(0.0, value(1))]
            for i in 0...steps {
                let t = Double(i) / Double(steps)
                stops.append((start + (1 - start) * t, value(Self.fade(t))))
            }
            if !first { stops = stops.reversed().map { (1 - $0.0, $0.1) } }
            layer.colors = stops.map(\.1)
            layer.locations = stops.map { NSNumber(value: $0.0) }
        }
        let shadeEnd = edges.top + 24, shadeFade = min(60, shadeEnd + 100)
        top.frame = CGRect(x: 0, y: 0, width: size.width, height: shadeEnd)
        fill(top, solid: max(0, shadeEnd - shadeFade), height: shadeEnd, from: true) { shade(0.6 * $0) }

        let blurEnd = edges.top + 10
        blur.isHidden = !MacGlass.blurs
        blur.frame = CGRect(x: 0, y: 0, width: size.width, height: blurEnd)
        blurMask.frame = CGRect(x: 0, y: 0, width: size.width, height: blurEnd)
        blur.backgroundFilters = MacGlass.blurs ? [LoomBackdropFilter(radius: 3)] : []
        fill(blurMask, solid: max(0, blurEnd - 80), height: blurEnd, from: true) { LoomCGColor(srgbRed: 0, green: 0, blue: 0, alpha: $0) }

        let y = max(0, edges.input - 24), height = max(1, size.height - y)
        bottom.frame = CGRect(x: 0, y: y, width: size.width, height: height)
        fill(bottom, solid: max(0, height - 60), height: height, from: false) { shade(0.6 * $0) }
        // It tapers off over 60 points at either side of the window.
        bottomMask.frame = CGRect(x: -edges.x, y: 0, width: max(1, edges.window), height: height)
        let side = Double(min(0.5, 60 / max(1, edges.window))), steps = 8
        var stops: [(Double, Double)] = []
        for i in 0...steps { let t = Double(i) / Double(steps); stops.append((side * t, 1 - Self.fade(t))) }
        stops += stops.reversed().map { (1 - $0.0, $0.1) }
        bottomMask.colors = stops.map { LoomCGColor(srgbRed: 0, green: 0, blue: 0, alpha: $0.1) }
        bottomMask.locations = stops.map { NSNumber(value: $0.0) }
    }
}

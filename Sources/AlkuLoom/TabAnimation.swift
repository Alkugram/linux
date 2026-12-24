import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// A tab's picture in main.tabbar.loom (`mainTab.lottie:<key>`): the Mac's TabAnimatedItem animation in the tab's colour. It rests on
/// its last frame and plays once when the tab is picked (MainTabLottieLayer).
final class TabAnimationLayer: LoomHostedLayer {
    static let prefix = "mainTab.lottie:"
    static func path(_ key: String) -> String? { AuthAnimationLayer.path("tab_" + key) }

    let layer = LoomCALayer()
    private let path: String
    private var source: FrameSource?
    private var tint: RGBA?
    private var size = CGSize.zero, scale: CGFloat = 1
    private(set) var shown = -1
    private var started: CFTimeInterval?

    init(path: String) {
        self.path = path
        layer.contentsGravity = .resizeAspect
    }

    deinit { MediaClock.shared.remove(self) }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        let c = theme.color(element.style.foreground, default: "text")
        let tint = c.components.flatMap { $0.count >= 3 ? RGBA(Double($0[0]), Double($0[1]), Double($0[2]), Double(c.alpha)) : nil }
        guard tint?.hex != self.tint?.hex || size != self.size || scale != self.scale else { return }
        (self.tint, self.size, self.scale) = (tint, size, scale)
        layer.contentsScale = scale
        render(started == nil ? .max : max(0, shown))
    }

    func play() {
        guard PowerSaving.allows("animations") else { return }
        started = MediaClock.now()
        MediaClock.shared.add(self, quiet: true) { [weak self] now in self?.tick(now) }
    }

    private func tick(_ now: CFTimeInterval) {
        guard let started, let source, size.width > 0 else { return }
        let last = source.frames - 1, frame = min(last, Int((now - started) * source.fps))
        if frame != shown {
            render(frame)
            MediaClock.shared.changed()
        }
        if frame == last {
            self.started = nil
            MediaClock.shared.remove(self)
        }
    }

    private func render(_ frame: Int) {
        if source == nil { source = FrameSource(path: path) }
        guard let source, size.width > 0 else { return }
        shown = min(frame, source.frames - 1)
        let (w, h) = source.pixelSize(for: size, scale: scale, fill: false)
        var pixels = source.render(frame: shown, width: w, height: h)
        if let tint { pixels = StickerPixels.repaint(pixels, tint) }
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        layer.contents = LoomCGImage.bgra(pixels, width: w, height: h)
        LoomCATransaction.commit()
    }
}

/// The shadow around a glass popover, left out behind it: glass shows what is under it, so a whole shadow would darken it.
public enum PopoverShadow {
    /// How far the picture reaches past the popover.
    public static let reach = 12

    /// `popoverShadow:<width>:<height>`: 4 points of blur at 0.3 around a card of radius 18.
    public static func image(_ name: String, scale: Double) -> LoomCGImage? {
        let parts = name.split(separator: ":").compactMap { Double($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0, parts[0] < 4000, parts[1] < 4000 else { return nil }
        let w = Int(((parts[0] + Double(2 * reach)) * scale).rounded()), h = Int(((parts[1] + Double(2 * reach)) * scale).rounded())
        return LoomCGImage.bgra(pixels(width: w, height: h, scale: scale), width: w, height: h)
    }

    static func pixels(width w: Int, height h: Int, scale: Double) -> [UInt8] {
        let radius = 18.0, sigma = 4.0, opacity = 0.3
        let halfX = Double(w) / scale / 2, halfY = Double(h) / scale / 2, cardX = halfX - Double(reach), cardY = halfY - Double(reach)
        var made = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                // The distance to the card's edge, less than nothing inside it.
                let dx = abs((Double(x) + 0.5) / scale - halfX) - cardX + radius, dy = abs((Double(y) + 0.5) / scale - halfY) - cardY + radius
                let far = (max(dx, 0) * max(dx, 0) + max(dy, 0) * max(dy, 0)).squareRoot() + min(max(dx, dy), 0) - radius
                let edge = min(1, max(0, far * scale + 0.5))
                guard edge > 0 else { continue }
                made[(y * w + x) * 4 + 3] = UInt8((255 * opacity * edge * 0.5 * erfc(far / sigma / 2.0.squareRoot())).rounded())
            }
        }
        return made
    }
}

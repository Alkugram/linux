import AlkuTheme
import Foundation
import LoomPlatform
import LoomUI
import LoomUICore

/// The Mac's Liquid Glass (LiquidGlassView over NSGlassEffectView), for every `.glass()` in the documents: what is
/// behind it blurred, under a grey that lifts dark backgrounds and dims light ones, a hairline edge and the
/// document's tint. Loom's own Linux glass leaves dark backgrounds as dark as they were, so that a capsule over the
/// chat list could not be seen. The greys are measured on Telegram for macOS 27: dark glass over #1b1b1b is #2f2f2f
/// and, tinted with the background at 0.4, over a white wallpaper #747474.
public final class MacGlass: LoomHostedGlass {
    /// The app's theme is dark; read when a glass is laid out again.
    public static var isDark = false

    /// Off in Power Saving: a flat panel, nothing behind it is blurred.
    public static var blurs = true

    private final class GlassView: LoomCoreView {
        override func hitTest(_ point: CGPoint) -> LoomCoreView? { nil }
    }
    private let glass = GlassView(frame: .zero)
    private let fill = LoomCALayer(), tint = LoomCALayer()
    public var view: LoomPlatformView { glass }

    public init(_ spec: LoomGlassSpec) {
        glass.autoresizesSubviews = false
        for part in [fill, tint] {
            part.anchorPoint = .zero
            glass.layer?.addSublayer(part)
        }
        apply(spec, size: .zero)
    }

    public func update(_ spec: LoomGlassSpec, size: CGSize, transition: LoomGlassTransition?) {
        // The glass has no size of its own for the pointer: Loom's view around it would take the clicks meant for
        // the document's elements over it.
        glass.superview?.setFrameSize(.zero)
        // Under everything else of its element, whichever of them Loom puts in first.
        glass.superview?.layer?.zPosition = -1
        apply(spec, size: size)
    }

    /// The grey over the blurred background: `value` at `alpha`.
    static func grey(dark: Bool) -> (value: Double, alpha: Double) { dark ? (0.30, 0.40) : (1, 0.62) }

    /// The folder column (LeftSidebarView): glass over the window's wallpaper, tinted with the background at 0.65. So large a
    /// glass is darker in the dark than a capsule: on the Mac #3b3b3b in Monochrome Dark over a light wallpaper and #1e2934
    /// in Night Accent over its plain colour.
    static func column(over under: RGBA, background: RGBA, dark: Bool) -> RGBA {
        let grey = dark ? (value: 0.22, alpha: 0.67) : grey(dark: false)
        func mix(_ under: Double, _ tint: Double) -> Double { tint * 0.65 + (under * (1 - grey.alpha) + grey.value * grey.alpha) * 0.35 }
        return RGBA(mix(under.r, background.r), mix(under.g, background.g), mix(under.b, background.b))
    }

    private func apply(_ spec: LoomGlassSpec, size: CGSize) {
        guard let layer = glass.layer else { return }
        let dark = spec.appearance.map { $0 == "dark" } ?? Self.isDark
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        glass.frame = CGRect(origin: .zero, size: size)
        let radius = max(0, min(spec.radius, min(size.width, size.height) / 2))
        layer.cornerRadius = radius
        layer.masksToBounds = true
        layer.backgroundFilters = Self.blurs ? [LoomBackdropFilter(radius: 8, saturation: dark ? 1.15 : 1.3)] : []
        let grey = Self.blurs ? Self.grey(dark: dark) : (value: dark ? 0.16 : 1, alpha: 0.94)
        for part in [fill, tint] {
            part.frame = CGRect(origin: .zero, size: size)
            part.cornerRadius = radius
        }
        fill.backgroundColor = LoomCGColor(srgbRed: grey.value, green: grey.value, blue: grey.value, alpha: grey.alpha)
        // NSGlassEffectView in an active window lays its tint over the glass by the tint's own alpha.
        tint.backgroundColor = spec.tint
        layer.borderWidth = spec.border ? 0.5 : 0
        layer.borderColor = dark ? LoomCGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.16) : LoomCGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.10)
        LoomCATransaction.commit()
    }
}

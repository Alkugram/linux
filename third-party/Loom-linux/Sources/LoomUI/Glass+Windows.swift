#if LOOM_OWN_LAYERS
import Foundation
import LoomPlatform
import LoomCore
import LoomGeometry

extension LoomGlassTemplates {
    static let side: CGFloat = 64

    static func clone(_ key: LoomGlassKey) -> [LoomCALayer]? {
        let template = CGRect(x: 0, y: 0, width: side, height: side)
        let body = LoomGlassLayer()
        body.frame = template
        body.cornerRadius = side / 2
        body.masksToBounds = true
        body.backgroundFilters = LoomSurfaceValues.backdropFilters(blur: 6, saturation: key.dark ? 1.15 : 1.3)
        body.backgroundColor = key.dark ? LoomTheme.rgb(0, 0.15) : LoomTheme.rgb(0xFFFFFF, 0.34)
        body.borderWidth = 0.5
        body.borderColor = key.dark ? LoomTheme.rgb(0xFFFFFF, 0.12) : LoomTheme.rgb(0, 0.12)
        if let tint = tint(key) {
            let layer = LoomGlassLayer()
            layer.frame = template
            layer.cornerRadius = side / 2
            layer.backgroundColor = tint
            body.addSublayer(layer)
        }
        return [body]
    }

    /// NSGlassEffectView in an active window lays its tint over the glass about as strongly as the tint's alpha,
    /// greys included.
    static func tint(_ key: LoomGlassKey) -> LoomCGColor? {
        guard key.tinted, key.tint.count == 4, key.tint[3] > 0 else { return nil }
        return LoomCGColor(srgbRed: key.tint[0], green: key.tint[1], blue: key.tint[2], alpha: min(key.tint[3], 1))
    }
}

extension LoomGlassHostView {
    static func make() -> LoomGlassHostView {
        let host = LoomGlassHostView(frame: .zero)
        host.layer?.masksToBounds = false
        host.autoresizesSubviews = false
        return host
    }
}
#endif

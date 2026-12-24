#if canImport(CoreText) || LOOM_OWN_LAYERS
import Foundation
import LoomGeometry

extension LoomTextFont {
    package var lineHeight: CGFloat { floor(ascent + descent) }
    package var spacing: CGFloat { floor(lineHeight * 0.12) }
}
#endif

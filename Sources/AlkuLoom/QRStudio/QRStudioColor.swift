import AlkuTheme
import Foundation

/// The QR studio's colours (QrStudioColor, QrStudioPalette): a code's ink is a backdrop's colour made dark enough to read on
/// white, in OKLab, with as much of its colour as fits.
extension RGBA {
    static func mix(_ x: RGBA, _ y: RGBA, _ t: Double) -> RGBA { RGBA(x.r + (y.r - x.r) * t, x.g + (y.g - x.g) * t, x.b + (y.b - x.b) * t) }

    private static func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    var luminance: Double { 0.2126 * Self.linear(r) + 0.7152 * Self.linear(g) + 0.0722 * Self.linear(b) }

    var oklab: SIMD3<Double> {
        let lr = Self.linear(r), lg = Self.linear(g), lb = Self.linear(b)
        let l = cbrt(0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb)
        let m = cbrt(0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb)
        let s = cbrt(0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb)
        return SIMD3(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s, 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s, 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    private static func linearRGB(_ c: SIMD3<Double>) -> SIMD3<Double> {
        let l = pow(c.x + 0.3963377774 * c.y + 0.2158037573 * c.z, 3), m = pow(c.x - 0.1055613458 * c.y - 0.0638541728 * c.z, 3), s = pow(c.x - 0.0894841775 * c.y - 1.2914855480 * c.z, 3)
        return SIMD3(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s, -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s, -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    }

    init(oklab c: SIMD3<Double>) {
        func gamma(_ c: Double) -> Double {
            let x = min(max(c, 0), 1)
            return x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055
        }
        let rgb = Self.linearRGB(c)
        self.init(gamma(rgb.x), gamma(rgb.y), gamma(rgb.z))
    }

    /// The most colour sRGB has at a lightness and hue.
    private static func maxChroma(_ lightness: Double, _ hue: Double) -> Double {
        var low = 0.0, high = 0.45
        for _ in 0..<20 {
            let middle = (low + high) / 2, c = linearRGB(SIMD3(lightness, middle * cos(hue), middle * sin(hue))), e = 1e-4
            if c.min() >= -e, c.max() <= 1 + e { low = middle } else { high = middle }
        }
        return low
    }

    /// The same colour, dark enough for a code.
    var qrInk: RGBA {
        let lab = oklab, chroma = (lab.y * lab.y + lab.z * lab.z).squareRoot(), hue = atan2(lab.z, lab.y)
        let relative = min(1, chroma / max(Self.maxChroma(lab.x, hue), 1e-6)), target = min(0.2, max(0.06, luminance))
        func at(_ lightness: Double) -> RGBA {
            let c = relative * Self.maxChroma(lightness, hue)
            return RGBA(oklab: SIMD3(lightness, c * cos(hue), c * sin(hue)))
        }
        var low = 0.15, high = max(lab.x, 0.3)
        for _ in 0..<26 {
            let middle = (low + high) / 2
            if at(middle).luminance > target { high = middle } else { low = middle }
        }
        return at((low + high) / 2)
    }

    static func qrInk(center: RGBA, edge: RGBA) -> RGBA {
        let a = center.oklab, b = edge.oklab
        return RGBA(oklab: a + (b - a) * 0.72).qrInk
    }
}

/// A backdrop's nine colours in a soft 3 × 3 mesh, and the ink that goes with them.
struct QRPalette: Equatable {
    var id: Int
    var colors: [RGBA]
    var ink: RGBA

    init(backdrop id: Int, center: UInt32, edge: UInt32, pattern: UInt32, text: UInt32) {
        let center = RGBA(hex: center), edge = RGBA(hex: edge), pattern = RGBA(hex: pattern), mix = RGBA.mix
        let corner = mix(center, edge, 0.85), side = mix(center, edge, 0.5), low = mix(edge, pattern, 0.12)
        self.id = id
        colors = [corner, mix(center, edge, 0.35), corner, side, mix(center, RGBA(hex: text), 0.1), side, low, mix(center, edge, 0.62), low]
        ink = id == 0 ? RGBA(0.02, 0.02, 0.025) : .qrInk(center: center, edge: edge)
    }

    /// The black one, before the server's have come.
    static let fallback = QRPalette(backdrop: 0, center: 0x363738, edge: 0x0e0f0f, pattern: 0x6c6868, text: 0x8c8f91)

    /// The mesh in BGRA; `round` leaves a circle.
    func mesh(width: Int, height: Int, round: Bool = false) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: width * height * 4)
        func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }
        for y in 0..<height {
            for x in 0..<width {
                let u = Double(x) / Double(max(1, width - 1)) * 2, v = Double(y) / Double(max(1, height - 1)) * 2
                let c = min(Int(u), 1), r = min(Int(v), 1), fu = smooth(u - Double(c)), fv = smooth(v - Double(r))
                let color = RGBA.mix(.mix(colors[r * 3 + c], colors[r * 3 + c + 1], fu), .mix(colors[r * 3 + 3 + c], colors[r * 3 + 4 + c], fu), fv)
                let radius = Double(width) / 2, alpha = round ? min(max(radius - hypot(Double(x) + 0.5 - radius, Double(y) + 0.5 - radius), 0), 1) : 1, i = (y * width + x) * 4
                (out[i], out[i + 1], out[i + 2], out[i + 3]) = (UInt8(color.b * alpha * 255), UInt8(color.g * alpha * 255), UInt8(color.r * alpha * 255), UInt8(alpha * 255))
            }
        }
        return out
    }
}

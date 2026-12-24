#if LOOM_OWN_LAYERS
import Foundation
import LoomGeometry

extension LoomCoreEmitterLayer {
    /// Set when dust that moves has been drawn: the host then keeps drawing frames.
    package static var drewMovingDust = false
    package static let dustFrameRate = 30.0

    package struct Dust {
        package let bgra: [UInt8]
        package let width: Int
        package let height: Int
    }

    /// The layer's point particles at a moment, as a picture of its bounds: spoilers' dust. Each particle's place,
    /// path and life follow from its number alone, so a moment always looks the same and nothing is kept between
    /// frames. Attractors and particles with pictures of their own are not drawn.
    package func dust(at media: Double, scale: CGFloat) -> Dust? {
        guard let cell = emitterCells?.first(where: { $0.value(forKey: "particleType") as? String == "point" }),
              let color = cell.color?.components, color.count >= 3, cell.birthRate > 0, cell.lifetime > 0, birthRate > 0 else { return nil }
        let width = Int((bounds.width * scale).rounded(.up)), height = Int((bounds.height * scale).rounded(.up))
        guard width > 0, height > 0, width * height <= 1 << 24 else { return nil }
        let now = convertTime(media, from: nil)
        if convertTime(media + 1, from: nil) != now { Self.drewMovingDust = true }
        let area: CGRect
        if let rects = value(forKey: "emitterRects") as? [Any], let rect = rects.first.flatMap(LoomPresented.rect) {
            area = rect
        } else {
            area = CGRect(x: emitterPosition.x - emitterSize.width / 2, y: emitterPosition.y - emitterSize.height / 2, width: emitterSize.width, height: emitterSize.height)
        }
        guard area.width > 0, area.height > 0 else { return nil }

        let behaviors = (value(forKey: "emitterBehaviors") as? [LoomCoreEmitterBehavior]) ?? []
        func curve(_ path: String) -> Curve? { behaviors.first { $0.value(forKey: "keyPath") as? String == path }.flatMap(Curve.init) }
        let alphaCurve = curve("color.alpha"), scaleCurve = curve("scale")
        let rate = Double(cell.birthRate * birthRate), life = Double(cell.lifetime * lifetime)
        let baseAlpha = Double(cell.color?.alpha ?? 1), alphaRange = Double(cell.alphaRange), reach = Double(cell.velocityRange) / 2
        let picture = cell.contents as? LoomCoreImage
        let side = Double(CGFloat(picture?.width ?? 4) / cell.contentsScale)
        let last = Int((now * rate).rounded(.down)), first = Int(((now - life) * rate).rounded(.down)) + 1
        guard last >= first, last - first < 200_000 else { return nil }
        var pixels = [Float](repeating: 0, count: width * height)
        for number in first...last {
            var random = Random(seed: UInt64(seed), number: number)
            let age = now - Double(number) / rate
            let x = Double(area.minX) + random.next() * Double(area.width), y = Double(area.minY) + random.next() * Double(area.height)
            let angle = random.next() * 2 * .pi, speed = (random.next() * 2 - 1) * reach
            var alpha = baseAlpha + (random.next() - 0.5) * alphaRange
            if let alphaCurve { alpha = alphaCurve.apply(to: alpha, at: age / life) }
            guard alpha > 0 else { continue }
            var size = Double(cell.scale)
            if let scaleCurve { size = scaleCurve.apply(to: size, at: age / life) }
            let half = side * size * Double(scale) / 2
            let cx = (x + cos(angle) * speed * age) * Double(scale), cy = (y + sin(angle) * speed * age) * Double(scale)
            let left = max(0, Int((cx - half).rounded(.down))), right = min(width - 1, Int((cx + half).rounded(.down)))
            let top = max(0, Int((cy - half).rounded(.down))), bottom = min(height - 1, Int((cy + half).rounded(.down)))
            guard left <= right, top <= bottom else { continue }
            for row in top...bottom {
                let tall = min(cy + half, Double(row + 1)) - max(cy - half, Double(row))
                for column in left...right {
                    let wide = min(cx + half, Double(column + 1)) - max(cx - half, Double(column))
                    let i = row * width + column
                    pixels[i] += (1 - pixels[i]) * Float(min(alpha, 1) * max(0, tall) * max(0, wide))
                }
            }
        }
        var bgra = [UInt8](repeating: 0, count: width * height * 4)
        let r = Float(color[0]) * 255, g = Float(color[1]) * 255, b = Float(color[2]) * 255
        for i in pixels.indices where pixels[i] > 0 {
            bgra[i * 4] = UInt8(b * pixels[i])
            bgra[i * 4 + 1] = UInt8(g * pixels[i])
            bgra[i * 4 + 2] = UInt8(r * pixels[i])
            bgra[i * 4 + 3] = UInt8(255 * pixels[i])
        }
        return Dust(bgra: bgra, width: width, height: height)
    }

    /// A value over a particle's life, as CAEmitterBehavior's "valueOverLife" gives it.
    private struct Curve {
        let values: [Double]
        let locations: [Double]?
        let additive: Bool

        init?(_ behavior: LoomCoreEmitterBehavior) {
            guard let values = behavior.value(forKey: "values") as? [Double], !values.isEmpty else { return nil }
            self.values = values
            locations = (behavior.value(forKey: "locations") as? [Double]).flatMap { $0.count == values.count ? $0 : nil }
            additive = behavior.value(forKey: "additive") as? Bool ?? false
        }

        func apply(to base: Double, at t: Double) -> Double { additive ? base + value(t) : value(t) }

        private func value(_ t: Double) -> Double {
            func place(_ i: Int) -> Double { locations?[i] ?? (values.count > 1 ? Double(i) / Double(values.count - 1) : 0) }
            guard let next = values.indices.first(where: { place($0) > t }) else { return values[values.count - 1] }
            guard next > 0 else { return values[0] }
            let from = place(next - 1), share = (t - from) / (place(next) - from)
            return values[next - 1] + (values[next] - values[next - 1]) * share
        }
    }

    private struct Random {
        private var state: UInt64

        init(seed: UInt64, number: Int) { state = seed &* 0x9E3779B97F4A7C15 ^ UInt64(bitPattern: Int64(number)) &* 0xD1B54A32D192ED03 }

        mutating func next() -> Double {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
    }
}
#endif

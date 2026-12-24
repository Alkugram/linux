import Foundation
import LoomCore
import LoomUICore

/// The Mac's News motions as keyframes: NewsPostCompactMotion, NewsFeedbackMotion and NewsInterestMotion.
enum NewsMotion {
    /// A spring from 0 to 1, sampled as CASpringAnimation with this response and bounce runs.
    struct Track {
        var progress: [Double] = [], times: [Double] = [], duration: Double

        init(response: Double, bounce: Double) {
            let omega = 2 * Double.pi / response, zeta = 1 - bounce
            // settlingDuration: the rest of the way is under a thousandth.
            duration = zeta < 1 ? log(1000) / (zeta * omega) : 9.23 / omega
            let steps = min(63, max(1, Int((duration * 60).rounded())))
            for i in 0...steps {
                let t = duration * Double(i) / Double(steps), rest: Double
                if zeta < 1 {
                    let damped = omega * (1 - zeta * zeta).squareRoot()
                    rest = exp(-zeta * omega * t) * (cos(damped * t) + zeta * omega / damped * sin(damped * t))
                } else { rest = exp(-omega * t) * (1 + omega * t) }
                progress.append(i == steps ? 1 : 1 - rest)
                times.append(Double(i) / Double(steps))
            }
        }

        func value(_ tracks: [String: (Double, Double)]) -> Value {
            var record: [String: Value] = ["times": .list(times.map(Value.double)), "duration": .double(duration)]
            for (name, range) in tracks { record[name] = .list(progress.map { .double(range.0 + (range.1 - range.0) * $0) }) }
            return .record(LoomRecord(record))
        }
    }

    static let fadeOut = 0.16, freshDuration = 5.6

    static let post: Value = {
        let calm = Track(response: 0.45, bounce: 0), fast = Track(response: 0.315, bounce: 0)
        return .record([
            "appear": calm.value(["opacity": (0, 1), "y": (12, 0)]), "appearDelay": .double(0.08), "fade": .double(fadeOut),
            "fresh": .record(["lens": calm.value(["scale": (1.3, 1)]), "lensOpacity": fast.value(["opacity": (0, 1)]), "duration": .double(freshDuration),
                              "times": .list([0, 0.35 / freshDuration, 3.75 / freshDuration, 1].map(Value.double)), "opacity": .list([0, 1, 1, 0].map(Value.double))]),
        ])
    }()

    static let feedback: Value = {
        let swap = Track(response: 0.4, bounce: 0)
        return .record([
            "appear": Track(response: 0.5, bounce: 0.3).value(["opacity": (0, 1), "scale": (0.94, 1)]), "out": swap.value(["opacity": (1, 0)]),
            "in": swap.value(["opacity": (0, 1), "scale": (0.92, 1)]), "pop": Track(response: 0.5, bounce: 0.35).value(["scale": (0.7, 1)]), "appearDelay": .double(0.08), "fade": .double(fadeOut),
        ])
    }()

    // MARK: Interests

    private static let steps = 40
    private static func list(_ values: [Double]) -> Value { .list(values.map(Value.double)) }

    private enum Key { case linear(Double, Double), ease(Double, Double), spring(Double, Double, Double) }
    private static func sample(from start: Double, _ keys: [Key], settle: Double) -> [Double] {
        var values = [start], current = start
        for (index, key) in keys.enumerated() {
            let from = current, last = index == keys.count - 1
            switch key {
            case let .linear(to, time), let .ease(to, time):
                let count = max(1, Int((time * 60).rounded()))
                for i in 1...count {
                    var t = Double(i) / Double(count)
                    if case .ease = key { t = 1 - pow(1 - t, 3) }
                    values.append(from + (to - from) * t)
                }
                current = to
            case let .spring(to, response, ratio):
                let omega = 2 * Double.pi / response, damped = omega * (1 - ratio * ratio).squareRoot()
                for i in 1...max(1, Int(((last ? max(response, settle) : response) * 60).rounded())) {
                    let t = Double(i) / 60
                    values.append(to + (from - to) * exp(-ratio * omega * t) * (cos(damped * t) + ratio * omega / damped * sin(damped * t)))
                }
                current = last ? to : values[values.count - 1]
            }
        }
        values[values.count - 1] = current
        return values
    }

    static let interests: Value = {
        func pop(_ on: Bool) -> Value {
            let values = sample(from: 1, [.ease(on ? 1.08 : 0.94, 0.12), .spring(1, 0.45, 0.5)], settle: 0.7)
            return .record(["scale": list(values), "duration": .double(Double(values.count - 1) / 60)])
        }
        func emoji(_ on: Bool) -> Value {
            var scale = sample(from: 1, [.ease(on ? 1.28 : 0.85, 0.14), .spring(1, 0.5, 0.5)], settle: 0.7)
            guard on else { return .record(["scale": list(scale), "rotation": .list([]), "duration": .double(Double(scale.count - 1) / 60)]) }
            var angle = sample(from: 0, [.linear(-12, 0.1), .ease(8, 0.14), .spring(0, 0.4, 0.7)], settle: 0.6)
            let count = max(scale.count, angle.count)
            scale += Array(repeating: scale.last!, count: count - scale.count)
            angle += Array(repeating: angle.last!, count: count - angle.count)
            return .record(["scale": list(scale), "rotation": list(angle), "duration": .double(Double(count - 1) / 60)])
        }
        let p = (0...steps).map { Double($0) / Double(steps) }
        return .record([
            "popOn": pop(true), "popOff": pop(false), "emojiOn": emoji(true), "emojiOff": emoji(false), "inkOn": .double(0.42), "inkOff": .double(0.32), "burst": .double(0.66),
            "rippleHeight": list(p.map { 28 + 14 * (1 - pow(1 - $0, 2)) }), "rippleOpacity": list(p.map { $0 == 0 || $0 == 1 ? 0 : 0.45 * pow(1 - $0, 2) }),
        ])
    }()

    /// The accent's circle that fills a chip from where it was clicked.
    static func ink(_ size: CGSize, _ origin: CGPoint?) -> Value {
        let p = origin ?? CGPoint(x: size.width / 2, y: size.height / 2), dx = max(p.x, size.width - p.x), dy = max(p.y, size.height - p.y)
        let r = ceil((dx * dx + dy * dy).squareRoot() + 2)
        return .record(["d": .num(r * 2), "x": .num(p.x - r), "y": .num(p.y - r)])
    }

    static func shine(_ size: CGSize) -> Value {
        let w = Double(size.width), h = Double(size.height), nx = 0.5 * w * w, ny = h * h, k = (0.25 * w * w + h * h) / (nx * nx + ny * ny)
        return .record(["start": list([-0.25, 0]), "end": list([-0.25 + nx * k, ny * k]), "x": list([-w, 2 * w])])
    }

    static func ripple(_ width: CGFloat) -> Value { list((0...steps).map { Double(width) + 14 * (1 - pow(1 - Double($0) / Double(steps), 2)) }) }

    static func sparks() -> Value {
        .list((0..<5).map { index in
            let angle = (-165 + Double(index) * 37.5 + .random(in: -9...9)) * .pi / 180, distance = Double.random(in: 24...36), spin = Double.random(in: -40...40)
            var x: [Double] = [], y: [Double] = [], turn: [Double] = [], scale: [Double] = [], opacity: [Double] = []
            for step in 0...steps {
                let p = Double(step) / Double(steps), move = 1 - pow(1 - p, 3)
                x.append(cos(angle) * distance * move)
                y.append(sin(angle) * distance * move + 8 * p * p)
                turn.append(spin * move)
                scale.append(p < 0.22 ? 0.35 + 0.65 * (p / 0.22) : 1 - 0.45 * ((p - 0.22) / 0.78))
                opacity.append(p < 0.06 ? 0 : p < 0.2 ? (p - 0.06) / 0.14 : p > 0.5 ? max(0, 1 - (p - 0.5) / 0.5) : 1)
            }
            return .record(["i": .int(index), "size": .double(.random(in: 9...12)), "x": list(x), "y": list(y), "rotation": list(turn), "scale": list(scale), "opacity": list(opacity)])
        })
    }
}

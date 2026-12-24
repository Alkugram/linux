import Foundation
import AlkuTheme
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore

/// Confetti over the window (PlayConfetti): seventy pieces fall from above, forty shoot in from each side, slow down in the
/// air for a second and fall.
public struct Confetti {
    public struct Piece {
        public var x, y, width, height: Double
        public var color: UInt32
        public var angle = 0.0
        /// A star in place of a circle.
        public var isStar = false
        var mass, vx, vy, spin: Double
    }
    static let colors: [UInt32] = [0x56CE6B, 0xCD89D0, 0x1E9AFF, 0xFF8724]

    /// Shows it; set by the host.
    public static var play: (() -> Void)?
    /// The same with stars for circles: what is paid for with Stars.
    public static var playStars: (() -> Void)?

    public let size: CGSize
    public private(set) var pieces: [Piece] = []
    private var time = 0.0

    public init(_ size: CGSize, stars: Bool = false) {
        self.size = size
        let w = Double(size.width), h = Double(size.height)
        // Eight looks: a circle of each colour, then a stick of each.
        func piece(_ index: Int, x: Double, y: Double, mass: Double, vx: Double, vy: Double) -> Piece {
            let look = index % 8, scale = Double.random(in: 0.8..<1.6), circle = look < 4, side = stars ? 12.0 : 8
            return Piece(x: x, y: y, width: (circle ? side : 2) * scale, height: (circle ? side : 6) * scale, color: Self.colors[look % 4], isStar: stars && circle, mass: mass, vx: vx, vy: vy, spin: .random(in: 1..<6))
        }
        for index in 0..<70 {
            pieces.append(piece(index, x: .random(in: 0...max(1, w)), y: .random(in: -max(1, h)...0), mass: .random(in: 40..<50), vx: 0, vy: .random(in: 3..<5)))
        }
        let base = h * 0.85, spread = h / 12, angle = Double.pi / 2 + atan(base / max(1, w * 0.8))
        for side in [1.0, -1.0] {
            for index in 0..<40 {
                let speed = Double.random(in: 1.1..<1.6) * 1200, turn = Double.random(in: angle - 0.2..<angle + 0.2)
                pieces.append(piece(index, x: (side > 0 ? -5 : w + 5) - side * .random(in: 0..<100), y: base + .random(in: -spread...spread), mass: .random(in: 100..<110),
                                    vx: side * speed * sin(turn), vy: speed * cos(turn)))
            }
        }
    }

    /// Moves everything on; false once all have fallen out.
    public mutating func step(_ dt: Double) -> Bool {
        let start = 0.27, length = 0.9, frames = dt * 60
        var slow = 0.0
        if time >= start, time <= start + length {
            let into = time - start
            slow = into < 0.15 ? into / 0.15 : into >= length - 0.5 ? 1 - (into - (length - 0.5)) / 0.5 : 1
        }
        let local = dt * (1 - 0.7 * slow), damping = pow(1 - 0.06 * slow, frames)
        time += dt
        let gusts = (0..<20).map { _ in Double.random(in: -9..<9) * frames.squareRoot() }
        var above = false
        for index in pieces.indices {
            var piece = pieces[index]
            piece.x += piece.vx * local
            piece.y += piece.vy * local
            piece.angle += piece.spin * local
            piece.vy += 9.8 * piece.mass * local
            piece.vx += gusts[index % gusts.count]
            if piece.y > 0 { piece.vx *= damping; piece.vy *= damping }
            pieces[index] = piece
            if piece.y < Double(size.height) + 30 { above = true }
        }
        return above
    }
}

/// The confetti's layer over the window; takes no clicks.
public final class ConfettiView: LoomCoreView {
    private var runs: [(confetti: Confetti, layers: [LoomCALayer])] = []
    private var last: CFTimeInterval = 0

    public override func hitTest(_ point: CGPoint) -> LoomCoreView? { nil }

    private static func star(_ color: RGBA) -> LoomCGImage? {
        let side = 48, c = Double(side) / 2, path = PathBuilder()
        for i in 0..<10 {
            let r = i % 2 == 0 ? c * 0.96 : c * 0.46, angle = Double(i) * .pi / 5 - .pi / 2
            i == 0 ? path.moveTo(c + r * cos(angle), c + r * sin(angle)) : path.lineTo(c + r * cos(angle), c + r * sin(angle))
        }
        path.close()
        guard let canvas = Canvas(width: side, height: side) else { return nil }
        canvas.fillPath(path, false, color.canvas)
        return LoomCGImage.bgra(canvas.pixels(), width: side, height: side)
    }

    public func play(stars: Bool = false) {
        let confetti = Confetti(bounds.size, stars: stars)
        let images = stars ? Dictionary(uniqueKeysWithValues: Confetti.colors.map { ($0, Self.star(RGBA(hex: $0))) }) : [:]
        let layers = confetti.pieces.map { piece -> LoomCALayer in
            let made = LoomCALayer()
            made.bounds = CGRect(x: 0, y: 0, width: piece.width, height: piece.height)
            let c = piece.color
            if piece.isStar { made.contents = images[c] ?? nil; layer?.addSublayer(made); return made }
            made.cornerRadius = piece.width / 2
            made.backgroundColor = LoomCGColor(srgbRed: CGFloat(c >> 16 & 255) / 255, green: CGFloat(c >> 8 & 255) / 255, blue: CGFloat(c & 255) / 255, alpha: 1)
            layer?.addSublayer(made)
            return made
        }
        runs.append((confetti, layers))
        isHidden = false
        last = MediaClock.now()
        MediaClock.shared.add(self) { [weak self] now in self?.tick(now) }
    }

    private func tick(_ now: CFTimeInterval) {
        let dt = min(0.1, max(0, now - last))
        last = now
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        for index in runs.indices.reversed() {
            let going = runs[index].confetti.step(dt)
            for (piece, layer) in zip(runs[index].confetti.pieces, runs[index].layers) {
                layer.position = CGPoint(x: piece.x, y: piece.y)
                layer.transform = CATransform3DMakeRotation(piece.angle, 0, 0, 1)
            }
            guard !going else { continue }
            for layer in runs[index].layers { layer.removeFromSuperlayer() }
            runs.remove(at: index)
        }
        LoomCATransaction.commit()
        if runs.isEmpty { MediaClock.shared.remove(self); isHidden = true }
    }
}

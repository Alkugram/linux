import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// The Mac's moving dust over what a spoiler hides (Loom's Spoilers.swift: SpoilerDust for words, LoomMediaDustLayer for pictures),
/// as a function of time: a speck of 1.1 points is born, goes its way and fades, and its place in the crowd is taken by the next.
struct SpoilerSpecks {
    /// Words: 0.35 specks a square point, each lives a second and goes up to 20 points a second. Pictures: 0.16, eight seconds, twinkling
    /// once a second; there two slow pulls wander over the picture.
    let isText: Bool, size: CGSize, count: Int, life: Double

    init(isText: Bool, size: CGSize) {
        self.isText = isText
        self.size = size
        life = isText ? 1 : 8
        let room = isText ? CGSize(width: max(0, size.width - 4), height: max(0, size.height - 4)) : size
        count = min(isText ? 6_000 : 24_000, Int(room.width * room.height * (isText ? 0.35 : 0.16)))
    }

    private static func random(_ seed: UInt64) -> Double {
        var z = seed &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }

    /// What is added to a speck's sight over a second of its life: 0, 0, 1, 0, -1.
    static func glow(_ t: Double) -> Double {
        let values = [0.0, 0, 1, 0, -1], at = max(0, min(1, t)) * 4, i = min(3, Int(at))
        return values[i] + (values[i + 1] - values[i]) * (at - Double(i))
    }

    /// Speck `index` at `time`: its place in points and its sight.
    func speck(_ index: Int, at time: Double) -> (x: Double, y: Double, alpha: Double) {
        let own = Self.random(UInt64(index)), turn = time / life + own, born = floor(turn), age = turn - born
        let seed = (UInt64(index) << 24) ^ (UInt64(bitPattern: Int64(born)) &* 0x1_0001)
        let r1 = Self.random(seed &+ 1), r2 = Self.random(seed &+ 2), r3 = Self.random(seed &+ 3), r4 = Self.random(seed &+ 4), r5 = Self.random(seed &+ 5)
        if isText {
            let speed = (r3 * 2 - 1) * 20 * age, way = r4 * 2 * .pi
            return (2 + r1 * (size.width - 4) + cos(way) * speed, 2 + r2 * (size.height - 4) + sin(way) * speed, 1 + (r5 - 0.5) + Self.glow(age))
        }
        let w = Double(size.width), h = Double(size.height)
        var x = r1 * w, y = r2 * h
        for (pull, share) in [(0.0, 0.2), (1.0, 0.1)] {
            let around = time * 2 * .pi / 16 + pull * 2.4, cx = w * (0.5 + (0.5 - share) * cos(around)), cy = h * (0.5 + (0.5 - share) * sin(around * 1.3))
            let dx = x - cx, dy = y - cy, far = max(1, (dx * dx + dy * dy).squareRoot())
            guard far < 55 else { continue }
            // Pushed out of the pull's reach, softly at its edge.
            let push = (1 - far / 55) * 20 * min(1, age * 8)
            x += dx / far * push
            y += dy / far * push
        }
        let second = age * 8
        return (x, y, (r5 - 0.5 + Self.glow(second - floor(second))) * min(1, age * 20))
    }

    /// BGRA, premultiplied, `scale` pixels a point.
    func draw(at time: Double, color: (r: Double, g: Double, b: Double, a: Double), scale: Double) -> (pixels: [UInt8], width: Int, height: Int) {
        let width = max(1, Int((size.width * scale).rounded())), height = max(1, Int((size.height * scale).rounded()))
        var out = [UInt8](repeating: 0, count: width * height * 4)
        let side = max(1, Int((1.1 * scale).rounded())), tone = [color.b, color.g, color.r, 1]
        out.withUnsafeMutableBufferPointer { out in
            for index in 0..<count {
                let speck = speck(index, at: time), alpha = min(1, speck.alpha) * color.a
                guard alpha > 0.02 else { continue }
                let left = Int(speck.x * scale), top = Int(speck.y * scale)
                guard left >= 0, top >= 0, left + side <= width, top + side <= height else { continue }
                for y in top..<(top + side) {
                    for x in left..<(left + side) {
                        let at = (y * width + x) * 4
                        for channel in 0..<4 { out[at + channel] = UInt8(min(255, tone[channel] * alpha * 255 + Double(out[at + channel]) * (1 - alpha))) }
                    }
                }
            }
        }
        return (out, width, height)
    }
}

/// The dust in a text ("spoiler:text:<colour>", at a hidden word's place) or over a picture ("spoiler:media", in a `Media` slot). It moves
/// while Loom says that it is seen; without animations it stands still.
final class SpoilerDustLayer: LoomHostedLayer, LoomInlineMedia {
    static let prefix = "spoiler:", media = "spoiler:media"
    static func text(_ color: RGBA) -> String { "spoiler:text:" + color.hex }
    private static let queue = DispatchQueue(label: "alkugram.spoilers", qos: .userInitiated)

    let layer = LoomCALayer()
    private let isText: Bool, color: (r: Double, g: Double, b: Double, a: Double)
    private var specks: SpoilerSpecks?
    private var scale = Double(StickerLayer.deviceScale), busy = false, playable = false, last = 0.0

    init(_ name: String, size: CGSize = .zero) {
        isText = name != Self.media
        let own = isText ? RGBA(String(name.dropFirst("spoiler:text:".count))) : nil
        color = own.map { (Double($0.r), Double($0.g), Double($0.b), Double($0.a)) } ?? (1, 1, 1, 1)
        layer.contentsGravity = .resize
        fit(size, scale)
    }
    deinit { MediaClock.shared.remove(self) }

    var playsMedia: Bool { true }
    func hosted(in view: LoomPlatformView?) {}
    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) { fit(size, Double(scale)) }

    private func fit(_ size: CGSize, _ scale: Double) {
        guard size.width >= 1, size.height >= 1, specks?.size != size || scale != self.scale else { return }
        self.scale = scale
        let specks = SpoilerSpecks(isText: isText, size: size)
        self.specks = specks
        show(specks.draw(at: MediaClock.now(), color: color, scale: scale))
    }

    private func show(_ made: (pixels: [UInt8], width: Int, height: Int)) {
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        layer.contents = LoomCGImage.bgra(made.pixels, width: made.width, height: made.height)
        LoomCATransaction.commit()
    }

    func setPlayable(_ playable: Bool) {
        guard playable != self.playable else { return }
        self.playable = playable
        guard playable, Motion.allowed else { return MediaClock.shared.remove(self) }
        MediaClock.shared.add(self, quiet: true) { [weak self] now in self?.tick(now) }
    }

    /// Thirty pictures a second.
    private func tick(_ now: Double) {
        guard Motion.allowed else { return MediaClock.shared.remove(self) }
        guard !busy, now - last > 0.03, let specks else { return }
        busy = true
        last = now
        let (color, scale) = (color, scale)
        Self.queue.async { [weak self] in
            let made = specks.draw(at: now / Motion.slowness, color: color, scale: scale)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                guard self.playable, self.specks?.size == specks.size else { return }
                self.show(made)
                MediaClock.shared.changed()
            }
        }
    }
}

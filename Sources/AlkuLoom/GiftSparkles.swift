import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore

/// Little stars in the price of a gift (StarsButtonEffectLayer): twenty a second are born in a circle around it, drift and
/// fade within a second and a half. A round of four seconds is drawn once and shared by all prices of one size.
final class GiftPriceSparkles: LoomHostedLayer {
    let layer = LoomCALayer()
    private let picture = LoomCALayer()
    private var film: Film?
    private var playable = false

    final class Film {
        static let rate = 20.0, length = 4.0
        private static var all: [String: Film] = [:]
        let size: CGSize, scale: CGFloat
        private var pictures: [Int: LoomCGImage] = [:]
        struct Spark { var x, y, vx, vy, side, born: Double }
        let sparks: [Spark]

        static func of(_ size: CGSize, _ scale: CGFloat) -> Film {
            let key = "\(size) \(scale)"
            if let film = all[key] { return film }
            if all.count > 16 { all = [:] }
            let film = Film(size, scale)
            all[key] = film
            return film
        }

        init(_ size: CGSize, _ scale: CGFloat) {
            (self.size, self.scale) = (size, scale)
            let radius = Double(size.width) * 0.7
            sparks = (0..<Int(20 * Self.length)).map { i in
                let angle = Double.random(in: 0..<2 * .pi), far = radius * Double.random(in: 0...1).squareRoot(), way = Double.random(in: 0..<2 * .pi), speed = Double.random(in: 7...13)
                return Spark(x: size.width / 2 + far * cos(angle), y: size.height / 2 + far * sin(angle), vx: speed * cos(way), vy: speed * sin(way), side: 22 * Double.random(in: 0.02...0.18), born: Double(i) / 20)
            }
        }

        /// Clear, full for a third of the life, clear again.
        static func alpha(_ life: Double) -> Double { life < 0 || life > 1 ? 0 : min(1, min(life, 1 - life) * 3) }

        func picture(_ index: Int) -> LoomCGImage? {
            if let ready = pictures[index] { return ready }
            let time = Double(index) / Self.rate, w = Int((size.width * scale).rounded()), h = Int((size.height * scale).rounded()), s = Double(scale)
            guard w > 0, h > 0, let canvas = Canvas(width: w, height: h) else { return nil }
            for spark in sparks {
                let age = (time - spark.born + Self.length).truncatingRemainder(dividingBy: Self.length), alpha = Self.alpha(age / 1.5)
                let x = spark.x + spark.vx * age, y = spark.y + spark.vy * age
                guard alpha > 0, x > -3, y > -3, x < size.width + 3, y < size.height + 3 else { continue }
                canvas.fillPath(GiftArt.spark(x * s, y * s, spark.side / 2 * s), false, RGBA(hex: 0xffbe27).withAlpha(alpha).canvas)
            }
            pictures[index] = LoomCGImage.bgra(canvas.pixels(), width: w, height: h)
            return pictures[index]
        }
    }

    init() { layer.addSublayer(picture) }
    deinit { MediaClock.shared.remove(self) }

    var playsMedia: Bool { true }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -5, dy: -5)
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        picture.frame = bounds
        picture.contentsScale = scale
        LoomCATransaction.commit()
        film = Film.of(bounds.size, scale)
    }

    func setPlayable(_ playable: Bool) {
        guard playable != self.playable else { return }
        self.playable = playable
        guard playable, PowerSaving.allows("animations") else { return MediaClock.shared.remove(self) }
        var shown = -1, last = 0.0
        MediaClock.shared.add(self, quiet: true) { [weak self] now in
            guard let self, let film = self.film else { return }
            let index = Int(now * Film.rate) % Int(Film.rate * Film.length)
            guard index != shown, now - last >= MediaClock.shared.markInterval * 0.99 else { return }
            (shown, last) = (index, now)
            LoomCATransaction.begin()
            LoomCATransaction.setDisableActions(true)
            self.picture.contents = film.picture(index)
            LoomCATransaction.commit()
            MediaClock.shared.changed()
        }
    }
}

/// The nine stars that swell and fade on the button of a gift's preview (GiftButtonTwinkleLayer).
final class GiftButtonTwinkles: LoomHostedLayer {
    let layer = LoomCALayer()
    private var stars: [LoomCALayer] = []
    private var rounds: [Int] = []
    private var size = CGSize.zero, playable = false
    static let star = CGSize(width: 6, height: 8)

    init() {
        layer.masksToBounds = true
        let picture = Canvas(width: 24, height: 32).flatMap { canvas -> LoomCGImage? in
            canvas.fillPath(GiftArt.spark(12, 16, 12), false, RGBA.white.canvas)
            return LoomCGImage.bgra(canvas.pixels(), width: 24, height: 32)
        }
        for _ in 0..<9 {
            let star = LoomCALayer()
            star.contents = picture
            star.contentsGravity = .resizeAspect
            star.bounds = CGRect(origin: .zero, size: Self.star)
            star.opacity = 0
            layer.addSublayer(star)
            stars.append(star)
            rounds.append(0)
        }
    }

    var playsMedia: Bool { true }
    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) { self.size = size }

    func setPlayable(_ playable: Bool) {
        guard playable != self.playable else { return }
        self.playable = playable
        for i in stars.indices {
            rounds[i] += 1
            stars[i].removeAllAnimations()
            if playable { twinkle(i, rounds[i]) }
        }
    }

    private func twinkle(_ i: Int, _ round: Int) {
        guard playable, rounds[i] == round else { return }
        guard MediaClock.shared.isUnseen?() != true else { return DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.twinkle(i, round) } }
        let star = stars[i], grows = Double.random(in: 0.4..<0.65), fades = Double.random(in: 0.3..<0.35), top = Double.random(in: 0.8..<1)
        let bounds = size.width > 0 && size.height > 0 ? size : CGSize(width: 72, height: 34)
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        star.position = CGPoint(x: .random(in: 0..<bounds.width), y: .random(in: 0..<bounds.height))
        LoomCATransaction.commit()
        let growth = LoomCABasicAnimation(keyPath: "transform.scale")
        growth.fromValue = NSNumber(value: 0.001)
        growth.toValue = NSNumber(value: top)
        growth.duration = grows
        growth.timingFunction = LoomCAMediaTimingFunction(name: .easeInEaseOut)
        growth.fillMode = .forwards
        growth.isRemovedOnCompletion = false
        let light = LoomKeyframeAnimation(keyPath: "opacity")
        light.values = [1, 1, 0].map { NSNumber(value: $0) }
        light.keyTimes = [0, grows / (grows + fades), 1].map { NSNumber(value: $0) }
        light.duration = grows + fades
        star.add(growth, forKey: "transform")
        star.add(light, forKey: "opacity")
        DispatchQueue.main.asyncAfter(deadline: .now() + grows + fades) { [weak self] in self?.twinkle(i, round) }
    }
}

import AlkuTheme
import CAlkuOrbit
import Foundation
import LoomPlatform
import LoomUICore
import TDClient

/// The numbers of the Mac's ProfileGiftGlass, and its pictures: the drop under and over the gift's sticker, made by the
/// CPU (CAlkuOrbit) away from the main thread. The Mac's lens, which bends the page behind the drop, has no
/// counterpart: this renderer has no displacement.
enum GiftGlass {
    static let queue = DispatchQueue(label: "alkugram.orbit", qos: .userInitiated)

    static func liquidPull(_ pull: CGSize, radius: CGFloat, orbitRadius: CGFloat) -> CGSize {
        let distance = hypot(pull.width, pull.height)
        guard distance > 0.01 else { return .zero }
        let factor = radius * 0.55 * tanh(distance / max(1, orbitRadius * 0.55)) / distance
        return CGSize(width: pull.width * factor, height: pull.height * factor)
    }

    static func topClearance(radius: CGFloat, moment: ProfileOrbitMoment) -> CGFloat {
        let pull = liquidPull(moment.pull, radius: radius, orbitRadius: moment.radius)
        let dent = hypot(moment.squash.width, moment.squash.height)
        return radius * (1.2 + 0.18 * dent) + 1.7 * abs(pull.height) + 4
    }

    static func halfSide(radius: CGFloat, pull: CGSize) -> CGFloat {
        ((radius * 1.22 + 1.2 * hypot(pull.width, pull.height) + 24) / 8).rounded(.up) * 8
    }

    static func parameters(radius: CGFloat, halfSide: CGFloat, scale: CGFloat, time: Double, moment: ProfileOrbitMoment, pull: CGSize, tint: RGBA) -> ao_drop {
        let grow = min(max(moment.grow, 0), 1)
        var drop = ao_drop()
        drop.center = (Float(halfSide), Float(halfSide))
        drop.radius = Float(radius)
        drop.scale = Float(scale)
        drop.time = Float(time.truncatingRemainder(dividingBy: 3_600))
        drop.flow = Float((time * 0.9).truncatingRemainder(dividingBy: 3_600))
        drop.wobble = Float(1.05 * (1 - 0.45 * grow) * moment.liquid)
        drop.dim = Float(0.08 * min(max(-Double(moment.z) / 100, 0), 1))
        drop.pull = (Float(pull.width), Float(pull.height))
        drop.squash = (Float(moment.squash.width), Float(moment.squash.height))
        drop.tint = (Float(tint.r), Float(tint.g), Float(tint.b))
        drop.fill = Float(1 + min(max(moment.grow, 0), 1.2))
        drop.glow = Float(min(moment.glow, 1.4))
        return drop
    }

    static func render(_ drop: ao_drop, stars: [Float], symbol: [UInt8]?, side: Int) -> (body: LoomCGImage?, front: LoomCGImage?) {
        var drop = drop
        var body = [UInt8](repeating: 0, count: side * side * 4), front = body
        if let symbol {
            ao_drop_render(&drop, stars, Int32(stars.count), symbol, Int32(side), Int32(side), &body, &front)
        } else {
            ao_drop_render(&drop, stars, Int32(stars.count), nil, Int32(side), Int32(side), &body, &front)
        }
        return (LoomCGImage.bgra(body, width: side, height: side), LoomCGImage.bgra(front, width: side, height: side))
    }

    static func rim(radius: CGFloat, scale: CGFloat, side: Int, lights: [Float]) -> LoomCGImage? {
        var out = [UInt8](repeating: 0, count: side * side * 4)
        ao_rim_render(Float(radius), Float(scale), Int32(side), lights, Int32(lights.count), &out)
        return LoomCGImage.bgra(out, width: side, height: side)
    }
}

/// One gift on the orbits: its glass, its sticker between the two halves of it, its snow globe (the Mac's GiftIconLayer).
final class GiftDrop {
    let layer = LoomCALayer()
    let id: String
    var received: TDObject
    let color: RGBA
    var orbitPosition = CGPoint.zero
    private(set) var radius: CGFloat = 0
    private let body = LoomCALayer(), sticker = LoomCALayer(), front = LoomCALayer()
    private let globe: ProfileGiftSparkles
    private let model: GiftDropSticker
    private var symbol: [UInt8]?
    /// The picture is made again every frame while the drop is held, thrown or dancing; at rest its slow haze and stars are
    /// drawn `restRate` times a second, and the layer carries it along between.
    static let restRate = 10.0
    private var busy = false, rendered: CGFloat = 0, renderedSide: CGFloat = 0, due = 0.0, stale = true

    /// `file`: a sticker's file on the disk, downloaded first if need be.
    init?(received: TDObject, id: String, scale: CGFloat, file: @escaping (TDObject?, @escaping () -> Void) -> String?, changed: @escaping () -> Void) {
        guard let gift = received.object("gift")?.object("gift"), let sticker = gift.object("model")?.object("sticker") else { return nil }
        self.id = id
        self.received = received
        color = GiftArt.Look(gift)?.center ?? .white
        globe = ProfileGiftSparkles(count: 16, seed: UInt64(bitPattern: gift.int("id") ?? 0))
        model = GiftDropSticker(layer: self.sticker, pixels: Int((64 * scale).rounded()), changed: changed)
        layer.allowsGroupOpacity = true
        layer.opacity = 0
        for part in [body, self.sticker, front] { layer.addSublayer(part) }
        self.sticker.contentsGravity = .resizeAspect
        let model = model
        func load() { if let path = file(sticker.object("sticker"), { load() }) { model.load(path) } }
        load()
        if let pattern = gift.object("symbol")?.object("sticker") { loadSymbol(pattern, file, changed) }
    }

    private func loadSymbol(_ sticker: TDObject, _ file: @escaping (TDObject?, @escaping () -> Void) -> String?, _ changed: @escaping () -> Void) {
        guard let path = file(sticker.object("sticker"), { [weak self] in self?.loadSymbol(sticker, file, changed) }) else { return }
        GiftGlass.queue.async { [weak self] in
            guard let pixels = GiftDropSticker.square(path, 64) else { return }
            var atlas = [UInt8](repeating: 0, count: 118 * 64)
            ao_symbol_atlas(pixels, 64, &atlas)
            DispatchQueue.main.async {
                self?.symbol = atlas
                self?.stale = true
                changed()
            }
        }
    }

    func hide() {
        layer.opacity = 0
        model.stop()
    }

    var isPlaying: Bool { model.isPlaying }

    /// `lively`: the drop's shape changes, so its picture has to follow at once.
    func update(_ moment: ProfileOrbitMoment, radius: CGFloat, scale: CGFloat, opacity: CGFloat, dt: Double, now: Double, reduceMotion: Bool, dances: Bool, changed: @escaping () -> Void) {
        self.radius = radius
        layer.opacity = Float(opacity)
        model.play(moment.isPlaying && !reduceMotion, now: now)
        layer.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        let time = reduceMotion ? 0 : now, grow = min(max(moment.grow, 0), 1)
        if !reduceMotion { globe.step(dt: dt, center: layer.position, radius: radius, grow: grow) }
        let pull = GiftGlass.liquidPull(moment.pull, radius: radius, orbitRadius: moment.radius)
        let size = radius * 0.95 * (1 + 0.2 * grow)
        let driftX = reduceMotion ? 0 : radius * 0.07 * sin(time * 0.43), driftY = reduceMotion ? 0 : radius * (0.06 * sin(time * 0.61 + 1) + 0.03 * sin(time * 1.1))
        sticker.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        sticker.position = CGPoint(x: radius + pull.width * 0.45 + driftX, y: radius + pull.height * 0.45 + driftY)
        sticker.setAffineTransform(CGAffineTransform(rotationAngle: 5 * .pi / 180 * sin(time * 0.5)))

        let lively = moment.held || dances || abs(moment.grow) > 0.02 || hypot(pull.width, pull.height) > radius * 0.12 || hypot(moment.squash.width, moment.squash.height) > 0.01 || moment.pop != 0
            || abs(moment.presence - 1) > 0.02
        if !busy, stale || (!reduceMotion && now >= due) || lively || abs(rendered / max(radius, 0.1) - 1) > 0.04 {
            draw(moment, radius: radius, scale: scale, pull: pull, stars: globe.packed(radius: radius, time: time, grow: grow, beat: moment.beat), time: time, changed: changed)
            due = now + 1 / Self.restRate
        }
        place()
    }

    /// The last picture, as large as the drop is now.
    private func place() {
        guard rendered > 0 else { return }
        let side = renderedSide * radius / rendered, frame = CGRect(x: radius - side, y: radius - side, width: side * 2, height: side * 2)
        body.frame = frame
        front.frame = frame
    }

    private func draw(_ moment: ProfileOrbitMoment, radius: CGFloat, scale: CGFloat, pull: CGSize, stars: [Float], time: Double, changed: @escaping () -> Void) {
        busy = true
        stale = false
        let half = GiftGlass.halfSide(radius: radius, pull: pull), side = Int((half * 2 * scale).rounded())
        let drop = GiftGlass.parameters(radius: radius, halfSide: half, scale: scale, time: time, moment: moment, pull: pull, tint: color), symbol = symbol
        GiftGlass.queue.async { [weak self] in
            let made = GiftGlass.render(drop, stars: stars, symbol: symbol, side: side)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                LoomTransaction.begin()
                LoomTransaction.setDisableActions(true)
                self.body.contents = made.body
                self.front.contents = made.front
                self.rendered = radius
                self.renderedSide = half
                self.place()
                LoomTransaction.commit()
                changed()
            }
        }
    }
}

/// The gift's sticker in its drop: still, on its first picture; held, it plays, and let go it plays to its end (the Mac's
/// GiftIconLayer.updateStickerPlayback). Until its file is here there is nothing: never the emoji it stands for.
final class GiftDropSticker {
    private let layer: LoomCALayer, pixels: Int
    private let changed: () -> Void
    private var path: String?
    private var first: LoomCGImage?
    private(set) var isPlaying = false
    private var started = 0.0, shown = 0, busy = false, fps = 0.0, frames = 0
    /// Only on `GiftGlass.queue`.
    private final class Reader { var source: FrameSource? }
    private let reader = Reader()

    init(layer: LoomCALayer, pixels: Int, changed: @escaping () -> Void) {
        self.layer = layer
        self.pixels = pixels
        self.changed = changed
    }

    /// A sticker file's first picture, fitted into a square.
    static func square(_ path: String, _ side: Int) -> [UInt8]? {
        if let data = FileManager.default.contents(atPath: path), let (pixels, w, h) = StickerPixels.decode([UInt8](data)) {
            let (small, sw, sh) = StickerPixels.fit(pixels, w, h, into: (side, side))
            return centred(small, sw, sh, side)
        }
        guard let source = FrameSource(path: path) else { return nil }
        if source.isLottie { return source.render(frame: 0, width: side, height: side) }
        let (w, h) = source.pixelSize(for: CGSize(width: side, height: side), scale: 1, fill: false)
        return source.next(width: w, height: h).map { centred($0.pixels, w, h, side) }
    }

    private static func centred(_ pixels: [UInt8], _ w: Int, _ h: Int, _ side: Int) -> [UInt8] {
        guard w != side || h != side, w <= side, h <= side else { return pixels }
        var out = [UInt8](repeating: 0, count: side * side * 4)
        let left = (side - w) / 2, top = (side - h) / 2
        for y in 0..<h { out.replaceSubrange(((y + top) * side + left) * 4..<((y + top) * side + left + w) * 4, with: pixels[y * w * 4..<(y + 1) * w * 4]) }
        return out
    }

    func load(_ path: String) {
        guard self.path == nil else { return }
        self.path = path
        let side = pixels
        GiftGlass.queue.async { [weak self, reader] in
            guard let picture = Self.square(path, side).flatMap({ LoomCGImage.bgra($0, width: side, height: side) }) else { return }
            if let source = FrameSource(path: path), source.isLottie, source.frames > 1 { reader.source = source }
            let fps = reader.source?.fps ?? 0, frames = reader.source?.frames ?? 0
            DispatchQueue.main.async {
                guard let self else { return }
                self.first = picture
                self.fps = fps
                self.frames = frames
                self.show(picture)
                // It comes in as the Mac's does after its placeholder.
                let fade = LoomBasicAnimation(keyPath: "opacity")
                fade.fromValue = 0
                fade.toValue = 1
                fade.duration = 0.2
                self.layer.add(fade, forKey: "opacity")
                self.changed()
            }
        }
    }

    private func show(_ picture: LoomCGImage) {
        LoomTransaction.begin()
        LoomTransaction.setDisableActions(true)
        layer.contents = picture
        LoomTransaction.commit()
    }

    func play(_ held: Bool, now: Double) {
        guard frames > 1 else { return }
        if held, !isPlaying {
            isPlaying = true
            started = now
        }
        guard isPlaying else { return }
        var index = Int((now - started) * fps)
        if index >= frames {
            if held { started = now; index = 0 } else { stop(); return }
        }
        guard index != shown, !busy else { return }
        busy = true
        let side = pixels
        GiftGlass.queue.async { [weak self, reader] in
            let picture = reader.source.flatMap { LoomCGImage.bgra($0.render(frame: index, width: side, height: side), width: side, height: side) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                guard self.isPlaying, let picture else { return }
                self.shown = index
                self.show(picture)
            }
        }
    }

    func stop() {
        guard isPlaying else { return }
        isPlaying = false
        shown = 0
        if let first { show(first) }
    }
}

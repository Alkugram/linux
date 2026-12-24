import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// Frames of one of the Mac's bundled Lottie files, drawn in one colour (LottieColor with an empty key path).
final class TintedLottie {
    private static var sources: [String: FrameSource] = [:]
    let source: FrameSource
    var frames: Int { source.frames }

    init?(_ name: String, _ type: String) {
        if let known = Self.sources[name] { source = known; return }
        guard let path = Bundle.module.url(forResource: name, withExtension: type, subdirectory: "Mac/Animations")?.path, let made = FrameSource(path: path) else { return nil }
        Self.sources[name] = made
        source = made
    }

    func image(frame: Int, side: CGFloat, scale: CGFloat, color: RGBA) -> LoomCGImage? {
        let size = source.pixelSize(for: CGSize(width: side, height: side), scale: scale, fill: false)
        guard size.0 > 0, size.1 > 0 else { return nil }
        var pixels = source.render(frame: max(0, min(frames - 1, frame)), width: size.0, height: size.1)
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] > 0 {
            let a = Double(pixels[i + 3]) * color.a
            pixels[i] = UInt8(color.b * a); pixels[i + 1] = UInt8(color.g * a); pixels[i + 2] = UInt8(color.r * a); pixels[i + 3] = UInt8(a)
        }
        return LoomCGImage.bgra(pixels, width: size.0, height: size.1)
    }
}

/// `Media("recording:lock:idle")` and `Media("recording:lock:locking")`: the lock that waits, and the one that closes as
/// the pointer goes up (ChatRecorderLockAnimations: LockWait.json, Lock.json).
final class RecordingLockLayer: LoomHostedLayer {
    let layer = LoomCALayer()
    private let idle: Bool
    private unowned let ui: RecordingUI
    private var size = CGSize.zero, scale: CGFloat = 2, shown = -1

    init(idle: Bool, ui: RecordingUI) {
        self.idle = idle
        self.ui = ui
        layer.contentsGravity = .resizeAspect
        MediaClock.shared.add(self) { [weak self] in self?.tick($0) }
    }

    deinit { MediaClock.shared.remove(self) }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        if size != self.size || scale != self.scale { shown = -1 }
        self.size = size
        self.scale = scale
        layer.contentsScale = scale
        tick(MediaClock.now())
    }

    private func tick(_ now: CFTimeInterval) {
        guard size.width > 0, idle == (ui.lockness <= 0), let lottie = TintedLottie(idle ? "LockWait" : "Lock", "json") else { return }
        let frame = idle ? Int(now * 30) * 2 % lottie.frames : max(1, min(29, Int(ui.lockness * 30)))
        guard frame != shown else { return }
        shown = frame
        layer.setPicture(lottie.image(frame: frame, side: size.width, scale: scale, color: ui.palette()["text"]))
    }
}

extension LoomCALayer {
    func setPicture(_ image: LoomCGImage?) {
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        contents = image
        LoomCATransaction.commit()
    }
}

/// The circle around the button (ChatRecordingBlobView): a disc and two waves that swell with the voice, in the accent
/// colour, or in red where letting go cancels. The Mac's liquid glass is drawn with its plain alphas.
final class RecordingBlobLayer: LoomHostedLayer {
    let shape = BlobShape()
    var layer: LoomCALayer { shape }
    private unowned let ui: RecordingUI
    private var last: CFTimeInterval = 0

    init(ui: RecordingUI) {
        self.ui = ui
        shape.story = ui.plain
        MediaClock.shared.add(self) { [weak self] in self?.tick($0) }
    }

    deinit { MediaClock.shared.remove(self) }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        shape.contentsScale = scale
        shape.setNeedsDisplay()
    }

    private func tick(_ now: CFTimeInterval) {
        guard now - last > 1.0 / 40 else { return }
        let step = last == 0 ? 0 : min(0.1, now - last)
        last = now
        shape.advance(step, level: ui.controller.level / 4, color: ui.blobColor)
    }

    final class BlobShape: LoomCALayer {
        private var outer = BlobMotion(), middle = BlobMotion()
        private var level = 0.0, color = RGBA(hex: 0)
        /// The story viewer's VoiceBlobView: waves of 0.7…0.8 and 0.8…0.9 of the side, under a circle of the document's.
        var story = false

        override init() { super.init(); needsDisplayOnBoundsChange = true }
        override init(layer: Any) { super.init(layer: layer) }
        required init?(coder: NSCoder) { nil }
        override func action(forKey event: String) -> LoomCAAction? { NSNull() }

        func advance(_ step: Double, level: Double, color: RGBA) {
            self.level = self.level * 0.9 + level * 0.1 + (level > self.level ? (level - self.level) * 0.3 : 0)
            self.color = color
            outer.advance(step, level: self.level)
            middle.advance(step, level: self.level)
            setNeedsDisplay()
        }

        override func draw(in ctx: LoomCGContext) {
            // ChatRecordingBlobAppearance: the centre is 0.45 of the side, the outer wave 0.627…1.178, the middle one
            // their geometric mean.
            let side = Double(bounds.width), centre = CGPoint(x: bounds.midX, y: bounds.midY)
            let outerScale = 0.627 + (1.178 - 0.627) * min(1, max(0, level))
            func fill(_ path: LoomCGPath, _ alpha: Double) {
                ctx.addPath(path)
                ctx.setFillColor(color.withAlpha(alpha).loom)
                ctx.fillPath()
            }
            if story {
                fill(outer.path(centre: centre, side: side * (0.8 + 0.1 * min(1, max(0, level)))), 0.15)
                fill(middle.path(centre: centre, side: side * (0.7 + 0.1 * min(1, max(0, level)))), 0.30)
                return
            }
            fill(outer.path(centre: centre, side: side * outerScale), 0.15)
            fill(middle.path(centre: centre, side: side * (0.45 * outerScale).squareRoot()), 0.30)
            let r = side * 0.45 / 2
            fill(LoomCGPath(ellipseIn: CGRect(x: Double(centre.x) - r, y: Double(centre.y) - r, width: r * 2, height: r * 2), transform: nil), 1)
        }
    }
}

/// Eight points around a circle that wander from one random shape to the next (ChatRecordingBlobMotion).
struct BlobMotion {
    private var from = BlobMotion.points(), to = BlobMotion.points()
    private var elapsed = 0.0, duration = 1.0, fastest = 0.0

    mutating func advance(_ step: Double, level: Double) {
        fastest = max(fastest, level)
        elapsed += step
        while elapsed >= duration {
            elapsed -= duration
            from = to
            to = Self.points()
            duration = 1 / (0.9 + 3.1 * min(1, fastest))
            fastest = 0
        }
    }

    private static func points() -> [CGPoint] {
        let angle = 2 * Double.pi / 8, start = angle * Double.random(in: 0..<1), low = 1 / 1.1
        return (0..<8).map { i in
            let radius = (low + Double.random(in: 0..<1) * (1 - low)) / 2
            let at = start + Double(i) * angle
            return CGPoint(x: sin(at) * radius, y: cos(at) * radius)
        }
    }

    func path(centre: CGPoint, side: Double) -> LoomCGPath {
        let t = max(0, min(1, elapsed / duration)), eased = t * t * (3 - 2 * t)
        let p = zip(from, to).map { a, b in
            CGPoint(x: centre.x + (a.x + (b.x - a.x) * eased) * side, y: centre.y + (a.y + (b.y - a.y) * eased) * side)
        }
        // Handles along the chord between the neighbours, a third of the way: a circle for equal radii.
        let angle = 2 * Double.pi / 8, reach = (4.0 / 3 * tan(angle / 4)) / sin(angle / 2) / 2
        let path = LoomCGMutablePath()
        path.move(to: p[0])
        for i in 0..<8 {
            let a = p[i], b = p[(i + 1) % 8], before = p[(i + 7) % 8], after = p[(i + 2) % 8]
            func unit(_ u: CGPoint, _ v: CGPoint) -> CGPoint {
                let dx = v.x - u.x, dy = v.y - u.y, l = max(0.001, (dx * dx + dy * dy).squareRoot())
                return CGPoint(x: dx / l, y: dy / l)
            }
            let length = ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot() * reach
            let ua = unit(before, b), ub = unit(a, after)
            path.addCurve(to: b, control1: CGPoint(x: a.x + ua.x * length, y: a.y + ua.y * length), control2: CGPoint(x: b.x - ub.x * length, y: b.y - ub.y * length))
        }
        path.closeSubpath()
        return path
    }
}

/// `Media("videoRecorder:preview")`: what the camera sees, mirrored as in a mirror, or the paused recording.
final class RecordingPreviewLayer: LoomHostedLayer {
    let layer = LoomCALayer()
    private unowned let ui: RecordingUI
    private var serial = -1

    init(ui: RecordingUI) {
        self.ui = ui
        layer.contentsGravity = .resizeAspectFill
        layer.masksToBounds = true
        layer.backgroundColor = RGBA(hex: 0x000000).withAlpha(0.6).loom
    }

    /// The slot is always in the document: only while it is seen it looks for pictures.
    var playsMedia: Bool { true }
    func setPlayable(_ playable: Bool) {
        guard playable else { return MediaClock.shared.remove(self) }
        MediaClock.shared.add(self, quiet: true) { [weak self] _ in self?.tick() }
    }

    deinit { MediaClock.shared.remove(self) }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        layer.cornerRadius = size.width / 2
        tick()
    }

    private func tick() {
        guard let picture = ui.controller.picture(after: serial) else { return }
        serial = picture.serial
        let side = PictureTake.side
        var pixels = picture.pixels
        if ui.controller.phase != .paused {
            pixels.withUnsafeMutableBytes { raw in
                let p = raw.bindMemory(to: UInt32.self)
                for y in 0..<side { for x in 0..<side / 2 { p.swapAt(y * side + x, y * side + side - 1 - x) } }
            }
        }
        layer.setPicture(LoomCGImage.bgra(pixels, width: side, height: side))
        MediaClock.shared.changed()
    }
}

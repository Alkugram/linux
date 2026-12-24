import Foundation
import LoomPlatform
import LoomUI
import LoomUICore

/// One picture that falls to dust (packages/DustLayer: DustEffectShaders.metal): a particle a point, all with their own way, let
/// go from the left to the right within 0.45 seconds; they fly 42 to 84 points a second, rise faster and faster and live 0.7 to
/// 1.5 seconds of a clock that runs twice as fast.
final class DustCloud {
    /// The picture's pixels (BGRA, premultiplied), `scale` pixels a point.
    let pixels: [UInt8], width: Int, scale: Int, columns: Int, rows: Int
    private(set) var phase: Float = 0.35
    private struct Particle { var cell: Int32, x: Float, y: Float, vx: Float, vy: Float, life: Float }
    private var particles: [Particle] = []
    /// How far a particle can get from its place: 84 a second for 1.5 seconds, and up by the 120 more each second gives.
    static let reach: CGFloat = 128, rise: CGFloat = 264

    init?(pixels: [UInt8], width: Int, height: Int, scale: Int) {
        guard scale > 0, width >= scale, height >= scale, pixels.count >= width * height * 4 else { return nil }
        (self.pixels, self.width, self.scale) = (pixels, width, scale)
        (columns, rows) = (width / scale, height / scale)
        var random = SystemRandomNumberGenerator()
        for row in 0..<rows {
            for column in 0..<columns where !Self.isClear(pixels, width, column * scale, row * scale, scale) {
                let way = Float.random(in: 0..<(2 * .pi), using: &random), speed = Float.random(in: 0.1..<0.2, using: &random) * 420
                particles.append(.init(cell: Int32(row * columns + column), x: Float(column), y: Float(row), vx: cos(way) * speed, vy: sin(way) * speed,
                                       life: Float.random(in: 0.7..<1.5, using: &random)))
            }
        }
        if particles.isEmpty { return nil }
    }

    private static func isClear(_ pixels: [UInt8], _ width: Int, _ x: Int, _ y: Int, _ side: Int) -> Bool {
        for row in y..<(y + side) { for column in x..<(x + side) where pixels[(row * width + column) * 4 + 3] != 0 { return false } }
        return true
    }

    var count: Int { particles.count }
    var isOver: Bool { particles.isEmpty || phase >= 3 }

    /// How far a column `x` (0...1) is let go at `phase` (particleEaseInValueAt).
    static func freedom(_ x: Float, phase: Float) -> Float {
        let done = max(0, min(0.8, phase)) / 0.8, at = done - (1 - done) * 0.8
        return 1 - max(0, min(0.8, x - at)) / 0.8
    }

    func step(_ seconds: Float) {
        phase += seconds
        let time = seconds * 2, free = (0..<columns).map { Self.freedom(Float($0) / Float(columns), phase: phase) }
        particles.withUnsafeMutableBufferPointer { all in
            for index in all.indices {
                let part = free[Int(all[index].cell) % columns]
                all[index].x += all[index].vx * time * part
                all[index].y += all[index].vy * time * part
                all[index].vy -= time * 120 * part
                all[index].life = max(0, all[index].life - time * part)
            }
        }
        particles.removeAll { $0.life <= 0 }
    }

    /// The dust in a picture of `columns` + 2 `reach` by `rows` + `rise` + `reach` points, one pixel for each of the picture's.
    func draw() -> (pixels: [UInt8], width: Int, height: Int) {
        let left = Int(Self.reach), top = Int(Self.rise), wide = (columns + left * 2) * scale, high = (rows + top + left) * scale
        var out = [UInt8](repeating: 0, count: wide * high * 4)
        out.withUnsafeMutableBufferPointer { out in
            pixels.withUnsafeBufferPointer { source in
                for particle in particles {
                    let alpha = Int(min(0.3, particle.life) / 0.3 * 256)
                    let cell = Int(particle.cell), sx = cell % columns * scale, sy = cell / columns * scale
                    let x = Int(((particle.x + Float(left)) * Float(scale)).rounded()), y = Int(((particle.y + Float(top)) * Float(scale)).rounded())
                    guard x >= 0, y >= 0, x + scale <= wide, y + scale <= high else { continue }
                    for row in 0..<scale {
                        for column in 0..<scale {
                            let from = ((sy + row) * width + sx + column) * 4, to = ((y + row) * wide + x + column) * 4
                            let own = Int(source[from + 3]) * alpha / 256
                            if own == 0 { continue }
                            for channel in 0..<4 {
                                out[to + channel] = UInt8(min(255, Int(source[from + channel]) * alpha / 256 + Int(out[to + channel]) * (255 - own) / 255))
                            }
                        }
                    }
                }
            }
        }
        return (out, wide, high)
    }
}

/// Messages the user deletes fall to dust where they stood (ChatController.checkMessageDeletions): rows under 300 points, no
/// service messages, and only in a window that is looked at.
public final class MessageDust {
    private unowned let host: LoomCoreView
    private let rasterize: (LoomCALayer, CGSize) -> (pixels: [UInt8], width: Int, height: Int)?
    private let queue = DispatchQueue(label: "alkugram.dust", qos: .userInitiated)
    private final class Item {
        let cloud: DustCloud, view: PictureHost
        var busy = false, last = ProcessInfo.processInfo.systemUptime
        init(_ cloud: DustCloud, _ view: PictureHost) { self.cloud = cloud; self.view = view }
    }
    private var items: [Item] = []

    /// `rasterize` draws a layer of a size into pixels.
    public init(in host: LoomCoreView, rasterize: @escaping (LoomCALayer, CGSize) -> (pixels: [UInt8], width: Int, height: Int)?) {
        self.host = host
        self.rasterize = rasterize
    }
    public var isRunning: Bool { !items.isEmpty }

    /// Starts the dust of a picture that stood at `frame` in the host; false when there is nothing to fall.
    public func start(_ picture: LoomCALayer, at frame: CGRect) -> Bool {
        let shown = picture.frame
        picture.frame = CGRect(origin: .zero, size: frame.size)
        defer { picture.frame = shown }
        guard let made = rasterize(picture, frame.size), let cloud = DustCloud(pixels: made.pixels, width: made.width, height: made.height, scale: max(1, Int((CGFloat(made.width) / frame.width).rounded()))) else { return false }
        let view = PictureHost(frame: CGRect(x: frame.minX - DustCloud.reach, y: frame.minY - DustCloud.rise, width: CGFloat(cloud.columns) + DustCloud.reach * 2, height: CGFloat(cloud.rows) + DustCloud.rise + DustCloud.reach))
        view.wantsLayer = true
        host.addSubview(view)
        let item = Item(cloud, view)
        items.append(item)
        show(item, cloud.draw())
        MediaClock.shared.add(item, quiet: true) { [weak self, weak item] now in if let item { self?.tick(item, now) } }
        return true
    }

    private func show(_ item: Item, _ made: (pixels: [UInt8], width: Int, height: Int)) {
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        item.view.layer?.contents = LoomCGImage.bgra(made.pixels, width: made.width, height: made.height)
        LoomCATransaction.commit()
        MediaClock.shared.changed()
    }

    private func tick(_ item: Item, _ now: CFTimeInterval) {
        guard !item.busy else { return }
        // A frame that comes late makes one long step (DustLayer takes 0.2 at most).
        let passed = min(0.2, now - item.last) / Motion.slowness
        guard passed > 0 else { return }
        item.busy = true
        item.last = now
        let cloud = item.cloud
        queue.async { [weak self] in
            cloud.step(Float(passed))
            let made = cloud.draw(), over = cloud.isOver
            DispatchQueue.main.async {
                guard let self else { return }
                item.busy = false
                if over { self.end(item) } else { self.show(item, made) }
            }
        }
    }

    private func end(_ item: Item) {
        MediaClock.shared.remove(item)
        item.view.removeFromSuperview()
        items.removeAll { $0 === item }
        LoomTransaction.flush()
    }
}

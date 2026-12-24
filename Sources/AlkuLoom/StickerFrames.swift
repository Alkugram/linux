import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore

/// A sticker file's pictures at one size and colour, shared by every place that shows it: a text with ten equal custom
/// emoji decodes once. Animated ones (.tgs, .webm) loop on `MediaClock` while someone is playing them; short loops of
/// small pictures are kept, so that after the first round they cost nothing.
final class StickerFrames {
    struct Key: Hashable {
        var path: String
        var width: Int
        var height: Int
        /// The colour a one-colour emoji is repainted with (`needs_repainting`), as #rrggbbaa.
        var tint: String?
        var play = StickerPlay.loop
    }

    private static var live: [Key: Weak] = [:]
    private struct Weak { weak var frames: StickerFrames? }

    /// First pictures of late, so that a page opened again starts with them.
    private static var firsts: [Key: LoomCGImage] = [:], firstsOrder: [Key] = [], firstsSize = 0
    static let firstsLimit = 16 << 20
    private static func remember(_ image: LoomCGImage, _ key: Key) {
        guard firsts.updateValue(image, forKey: key) == nil else { return }
        firstsOrder.append(key)
        firstsSize += key.width * key.height * 4
        while firstsSize > firstsLimit, !firstsOrder.isEmpty {
            let old = firstsOrder.removeFirst()
            firsts[old] = nil
            firstsSize -= old.width * old.height * 4
        }
    }
    static func forgetFirsts() { firsts = [:]; firstsOrder = []; firstsSize = 0 }

    static func shared(_ key: Key) -> StickerFrames {
        // What plays once starts anew in each place.
        if key.play == .once { return StickerFrames(key) }
        if let frames = live[key]?.frames { return frames }
        live = live.filter { $0.value.frames != nil }
        let frames = StickerFrames(key)
        live[key] = Weak(frames: frames)
        return frames
    }

    /// The most bytes of frames one loop may keep.
    static let keepLimit = 4 << 20
    static let rate = 30.0
    private static let queues = (0..<3).map { DispatchQueue(label: "alkugram.sticker.\($0)", qos: .utility) }
    private static var nextQueue = 0
    /// First pictures do not wait behind the next ones of everything that plays (an emoji panel's hundred).
    private static let openers = (0..<3).map { DispatchQueue(label: "alkugram.sticker.first.\($0)", qos: .userInitiated) }

    let key: Key
    private let queue: DispatchQueue, opener: DispatchQueue
    /// The picture shown now.
    private(set) var image: LoomCGImage?
    private(set) var failed = false
    private var viewers: [ObjectIdentifier: (StickerFrames) -> Void] = [:]
    private var players = Set<ObjectIdentifier>()
    // Of the step that runs (`busy`), but for `still`.
    private var source: FrameSource?
    private var kept: [Int: LoomCGImage] = [:]
    private(set) var still = false
    private var opened = false
    private var busy = false
    private var started: CFTimeInterval = 0
    private var due: CFTimeInterval = 0
    private var shown = -1
    // A video's frames come in order: kept until the loop ends, then played from memory.
    private var film: [(image: LoomCGImage, time: Double)] = []
    private var filmLength: Double?

    private init(_ key: Key) {
        self.key = key
        queue = Self.queues[Self.nextQueue % Self.queues.count]
        opener = Self.openers[Self.nextQueue % Self.openers.count]
        Self.nextQueue += 1
        image = Self.firsts[key]
        still = image != nil && (key.play == .first || key.play == .last)
    }

    /// Shows the frames in `viewer`: `show` is called for each new picture. The first one is made at once.
    func add(_ viewer: AnyObject, _ show: @escaping (StickerFrames) -> Void) {
        viewers[ObjectIdentifier(viewer)] = show
        if image == nil, !failed { if !busy { step(MediaClock.now()) } } else { show(self) }
    }

    func remove(_ viewer: AnyObject) {
        viewers[ObjectIdentifier(viewer)] = nil
        play(viewer, false)
    }

    func play(_ viewer: AnyObject, _ on: Bool) {
        let id = ObjectIdentifier(viewer), playing = !players.isEmpty
        if on { players.insert(id) } else { players.remove(id) }
        guard playing != !players.isEmpty else { return }
        if on {
            started = MediaClock.now()
            due = 0
            if !still { MediaClock.shared.add(self, quiet: true) { [weak self] now in self?.tick(now) } }
        } else {
            MediaClock.shared.remove(self)
        }
    }

    deinit { MediaClock.shared.remove(self) }

    private func tick(_ now: CFTimeInterval) {
        guard !busy, now >= due else { return }
        step(now)
    }

    /// Makes and shows the picture for `now`.
    private func step(_ now: CFTimeInterval) {
        busy = true
        let elapsed = players.isEmpty ? 0 : max(0, now - started), shown = self.shown
        // One step at a time (`busy`), so it may run on either queue.
        (image == nil ? opener : queue).async { [self] in
            var image: LoomCGImage?, frame = shown, wait = 1 / Self.rate, still = false, failed = false, restart = false
            if source == nil, filmLength == nil {
                if let picture = Self.picture(key) {
                    image = picture
                    still = true
                } else if let opened = FrameSource(path: key.path) {
                    source = opened
                } else {
                    failed = true
                }
            }
            if let source, source.isLottie {
                let step = max(1, Int((source.fps / min(Self.rate, source.fps)).rounded()))
                let last = max(0, source.frames - 1), at = Int(elapsed * source.fps) / step * step, index: Int
                switch key.play {
                case .first: index = min(1, last)
                case .last: index = last
                case .once: index = min(at, last)
                default: index = at % max(1, source.frames)
                }
                wait = Double(step) / source.fps
                still = source.frames <= step || key.play == .first || key.play == .last || key.play == .once && index == last
                if index != shown {
                    frame = index
                    if let ready = kept[index] { image = ready } else {
                        image = Self.image(source.render(frame: index, width: key.width, height: key.height), key)
                        if key.play == .loop, key.width * key.height * 4 * (source.frames / step + 1) <= Self.keepLimit { kept[index] = image }
                    }
                }
            } else if let length = filmLength {
                let time = elapsed.truncatingRemainder(dividingBy: max(0.05, length))
                let index = (film.lastIndex { $0.time <= time }) ?? 0
                wait = length / Double(max(1, film.count))
                if index != shown { frame = index; image = film[index].image }
            } else if let source {
                wait = max(1 / Self.rate, 1 / source.fps)
                var next = source.next(width: key.width, height: key.height)
                if next == nil {
                    if key.play == .once, shown >= 0 { still = true } else if film.count > 1 {
                        filmLength = film[film.count - 1].time + 1 / source.fps
                        self.source = nil
                        image = film[0].image
                        frame = 0
                        restart = true
                    } else {
                        source.seek(0)
                        next = source.next(width: key.width, height: key.height)
                    }
                }
                if let next {
                    image = Self.image(next.pixels, key)
                    frame = shown + 1
                    still = key.play == .first || key.play == .last
                    // Longer films are decoded again each round.
                    if let image, key.play == .loop, key.width * key.height * 4 * (Int(max(source.duration, 0.1) * source.fps) + 1) <= Self.keepLimit * 2 { film.append((image, next.time)) }
                }
            }
            if still, key.play == .first || key.play == .last { source = nil }
            DispatchQueue.main.async {
                self.busy = false
                self.failed = failed
                if still, !self.still {
                    self.still = true
                    MediaClock.shared.remove(self)
                }
                if restart { self.started = now }
                self.shown = frame
                self.due = now + wait * 0.98
                // The time it took to open the file is not a part of the animation.
                if !self.opened { self.opened = true; self.started = MediaClock.now() }
                guard image != nil || failed else { return }
                if let image {
                    if self.image == nil { Self.remember(image, self.key) }
                    self.image = image
                }
                MediaClock.shared.changed()
                for show in Array(self.viewers.values) { show(self) }
            }
        }
    }

    // MARK: - Pictures

    /// A still sticker (webp, png), scaled down to the slot so that it stays smooth and small in memory.
    private static func picture(_ key: Key) -> LoomCGImage? {
        guard let data = FileManager.default.contents(atPath: key.path) else { return nil }
        let bytes = [UInt8](data)
        if bytes.prefix(2) == [0x1f, 0x8b] || bytes.first == 0x7b { return nil } // Lottie
        if bytes.prefix(4) == [0x1a, 0x45, 0xdf, 0xa3] { return nil } // webm
        guard let (pixels, w, h) = StickerPixels.decode(bytes) else { return nil }
        let (scaled, sw, sh) = StickerPixels.fit(pixels, w, h, into: (key.width, key.height))
        return image(scaled, key, width: sw, height: sh)
    }

    private static func image(_ pixels: [UInt8], _ key: Key, width: Int? = nil, height: Int? = nil) -> LoomCGImage? {
        let painted = key.tint.flatMap { RGBA($0) }.map { StickerPixels.repaint(pixels, $0) } ?? pixels
        return LoomCGImage.bgra(painted, width: width ?? key.width, height: height ?? key.height)
    }
}



/// Premultiplied BGRA pixels of stickers.
enum StickerPixels {
    static func decode(_ bytes: [UInt8]) -> ([UInt8], Int, Int)? {
        if let webp = WebP.decode(bytes) { return webp }
        guard let decoded = ImageCodec.decode(bytes) else { return nil }
        return (decoded.bgra, decoded.width, decoded.height)
    }

    /// Every pixel in one colour, by its opacity: Telegram's one-colour emoji take the text's.
    static func repaint(_ pixels: [UInt8], _ color: RGBA) -> [UInt8] {
        var out = pixels
        let b = Int((color.b * color.a * 255).rounded()), g = Int((color.g * color.a * 255).rounded()), r = Int((color.r * color.a * 255).rounded())
        let a = Int((color.a * 255).rounded())
        for i in stride(from: 0, to: out.count - 3, by: 4) {
            let alpha = Int(out[i + 3])
            if alpha == 0 { continue }
            out[i] = UInt8(b * alpha / 255)
            out[i + 1] = UInt8(g * alpha / 255)
            out[i + 2] = UInt8(r * alpha / 255)
            out[i + 3] = UInt8(a * alpha / 255)
        }
        return out
    }

    /// The picture averaged down to fit `box`; a smaller one stays as it is.
    static func fit(_ pixels: [UInt8], _ w: Int, _ h: Int, into box: (Int, Int)) -> ([UInt8], Int, Int) {
        let scale = min(Double(box.0) / Double(w), Double(box.1) / Double(h))
        guard scale < 1 else { return (pixels, w, h) }
        let tw = max(1, Int((Double(w) * scale).rounded())), th = max(1, Int((Double(h) * scale).rounded()))
        var out = [UInt8](repeating: 0, count: tw * th * 4)
        pixels.withUnsafeBufferPointer { from in
            for y in 0..<th {
                let y0 = y * h / th, y1 = max(y0 + 1, (y + 1) * h / th)
                for x in 0..<tw {
                    let x0 = x * w / tw, x1 = max(x0 + 1, (x + 1) * w / tw)
                    var sum = (0, 0, 0, 0)
                    for sy in y0..<y1 {
                        var i = (sy * w + x0) * 4
                        for _ in x0..<x1 {
                            sum.0 += Int(from[i]); sum.1 += Int(from[i + 1]); sum.2 += Int(from[i + 2]); sum.3 += Int(from[i + 3])
                            i += 4
                        }
                    }
                    let n = (y1 - y0) * (x1 - x0), o = (y * tw + x) * 4
                    out[o] = UInt8(sum.0 / n); out[o + 1] = UInt8(sum.1 / n); out[o + 2] = UInt8(sum.2 / n); out[o + 3] = UInt8(sum.3 / n)
                }
            }
        }
        return (out, tw, th)
    }
}

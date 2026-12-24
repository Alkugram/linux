import CAlkuMedia
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// Frames of a GIF, video, video sticker (FFmpeg) or animated sticker (rlottie), decoded at the size they are shown.
/// Not thread-safe: one queue uses a source at a time.
public final class FrameSource {
    private var decoder: OpaquePointer?
    private var lottie: OpaquePointer?
    public let width: Int
    public let height: Int
    public let fps: Double
    public let duration: Double
    public let frames: Int

    public convenience init?(path: String) {
        // .tgs is gzipped Lottie JSON (1f 8b), sometimes plain JSON.
        var isLottie = path.hasSuffix(".tgs") || path.hasSuffix(".json")
        if !isLottie, let handle = FileHandle(forReadingAtPath: path) {
            let head = [UInt8](handle.readData(ofLength: 2))
            try? handle.close()
            isLottie = head == [0x1f, 0x8b]
        }
        if isLottie, let l = am_lottie_open(path) {
            var w: Int32 = 0, h: Int32 = 0, n: Int32 = 0, rate = 0.0
            am_lottie_info(l, &w, &h, &n, &rate)
            guard w > 0, h > 0, n > 0 else { am_lottie_close(l); return nil }
            self.init(lottie: l, width: Int(w), height: Int(h), frames: Int(n), fps: rate > 0 ? rate : 60)
            return
        }
        guard let d = am_decoder_open(path) else { return nil }
        self.init(d)
    }

    /// A video that is still coming: waits for its beginning, so not on the main thread.
    convenience init?(source: am_source) {
        guard let d = am_decoder_open_source(source) else { return nil }
        self.init(d)
    }

    private init(lottie l: OpaquePointer, width: Int, height: Int, frames: Int, fps: Double) {
        lottie = l
        self.width = width; self.height = height; self.frames = frames; self.fps = fps
        duration = Double(frames) / fps
    }

    private init?(_ d: OpaquePointer) {
        var w: Int32 = 0, h: Int32 = 0, length = 0.0, rate = 0.0
        am_decoder_info(d, &w, &h, &length, &rate)
        guard w > 0, h > 0 else { am_decoder_close(d); return nil }
        decoder = d
        width = Int(w); height = Int(h); duration = length; fps = rate > 0 ? min(rate, 120) : 25
        frames = 0
    }

    deinit {
        if let decoder { am_decoder_close(decoder) }
        if let lottie { am_lottie_close(lottie) }
    }

    public var isLottie: Bool { lottie != nil }

    /// The pixel size to decode for a box of `size` points at `scale`: the box's pixels, never above the source's.
    public func pixelSize(for size: CGSize, scale: CGFloat, fill: Bool) -> (Int, Int) {
        let box = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        let sw = CGFloat(width), sh = CGFloat(height)
        let fit = fill ? max(box.width / sw, box.height / sh) : min(box.width / sw, box.height / sh)
        let f = min(1, fit)
        return (max(1, Int((sw * f).rounded())), max(1, Int((sh * f).rounded())))
    }

    /// The next video frame (time in seconds), or nil at the end.
    public func next(width w: Int, height h: Int) -> (pixels: [UInt8], time: Double)? {
        guard let decoder else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let t = pixels.withUnsafeMutableBufferPointer { am_decoder_next(decoder, Int32(w), Int32(h), $0.baseAddress) }
        return t < 0 ? nil : (pixels, t)
    }

    public func seek(_ seconds: Double) {
        if let decoder { am_decoder_seek(decoder, seconds) }
    }

    /// Leaves out the frames before `seconds` (playback that fell behind its clock).
    public func skip(to seconds: Double) {
        if let decoder { am_decoder_skip(decoder, seconds) }
    }

    /// A Lottie frame.
    public func render(frame: Int, width w: Int, height h: Int) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        if let lottie {
            pixels.withUnsafeMutableBufferPointer { am_lottie_render(lottie, Int32(max(0, min(frames - 1, frame))), Int32(w), Int32(h), $0.baseAddress) }
        }
        return pixels
    }
}

/// Plays a file's sound through PulseAudio (or PipeWire's Pulse server); with no sound server its clock still runs,
/// so progress shows.
public final class SoundPlayer {
    private let player: OpaquePointer
    public let path: String

    public init?(path: String) {
        guard let player = am_player_open(path) else { return nil }
        self.player = player
        self.path = path
    }

    /// The sound of a video that is still coming, from `start` on: waits for its beginning, so not on the main thread.
    init?(source: am_source, start: Double, duration: Double) {
        guard let player = am_player_open_source(source, start, duration) else { return nil }
        self.player = player
        path = ""
    }

    deinit { am_player_close(player) }

    /// Leaves out what comes before `seconds`, without going back.
    func skip(to seconds: Double) { am_player_skip(player, seconds) }
    public func play() { am_player_play(player) }
    public func pause() { am_player_pause(player) }
    public func seek(_ seconds: Double) { am_player_seek(player, seconds) }
    /// The speed, 0.2 to 2.5; the pitch stays.
    public func setRate(_ rate: Double) { am_player_set_rate(player, rate) }
    /// 0 to 1.
    public func setVolume(_ volume: Double) { am_player_set_volume(player, volume) }
    public var position: Double { am_player_position(player) }
    public var duration: Double { am_player_duration(player) }
    public var isPlaying: Bool { am_player_state(player) == 1 }
    public var ended: Bool { am_player_state(player) == 2 }
    public var hasOutput: Bool { am_player_has_output(player) != 0 }

    static let tapRate = 48_000.0
    /// Keeps the sound as it is decoded for `tapped`.
    func tap(_ on: Bool) { am_player_tap(player, on ? 1 : 0) }
    /// The mono samples decoded since the last call, from `time` seconds on; `fresh`: they do not go on from the last ones.
    func tapped<T>(_ use: (UnsafeBufferPointer<Int16>, _ time: Double, _ fresh: Bool) -> T) -> T? {
        withUnsafeTemporaryAllocation(of: Int16.self, capacity: 48_000) { buffer in
            var time = 0.0, fresh: Int32 = 0
            let n = Int(am_player_tapped(player, buffer.baseAddress, 48_000, &time, &fresh))
            return n > 0 ? use(UnsafeBufferPointer(rebasing: buffer[0..<n]), time, fresh != 0) : nil
        }
    }
}

/// The players' speed change on its own (for the tests): interleaved 16-bit stereo at 48 kHz.
enum SoundStretch {
    static func process(_ samples: [Int16], rate: Double, piece: Int = 1024) -> [Int16] {
        guard let stretch = am_stretch_create() else { return [] }
        defer { am_stretch_free(stretch) }
        am_stretch_set_rate(stretch, rate)
        var out: [Int16] = [], at = 0
        let frames = samples.count / 2
        while at < frames {
            let n = min(piece, frames - at)
            var made = [Int16](repeating: 0, count: Int(am_stretch_bound(stretch, Int32(n))) * 2)
            let count = samples.withUnsafeBufferPointer { am_stretch_process(stretch, $0.baseAddress! + at * 2, Int32(n), at + n == frames ? 1 : 0, &made) }
            out += made.prefix(Int(count) * 2)
            at += n
        }
        return out
    }
}

/// One timer for everything that plays: animations in the history and the viewer's video. It runs only while
/// something plays, at most `rate` times a second.
public final class MediaClock {
    public static let shared = MediaClock()
    private var timer: Timer?
    private var tickers: [ObjectIdentifier: (CFTimeInterval) -> Void] = [:]
    /// Lets the host push changed layers to the screen after a tick (LoomTransaction.flush).
    public var afterTick: (() -> Void)?
    public var rate: Double = 60

    /// Owners that say themselves when they changed something (`changed`); after the others every tick is flushed.
    private var quiet = Set<ObjectIdentifier>()
    private var dirty = false
    /// A quiet owner showed a new picture: the next tick puts it on the screen.
    public func changed() { dirty = true }

    public func add(_ owner: AnyObject, quiet: Bool = false, _ tick: @escaping (CFTimeInterval) -> Void) {
        tickers[ObjectIdentifier(owner)] = tick
        names[ObjectIdentifier(owner)] = String(describing: type(of: owner))
        if quiet { self.quiet.insert(ObjectIdentifier(owner)) } else { self.quiet.remove(ObjectIdentifier(owner)) }
        guard timer == nil else { return }
        flushed = nil
        let timer = Timer(timeInterval: 1 / rate, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    public func remove(_ owner: AnyObject) {
        tickers[ObjectIdentifier(owner)] = nil
        names[ObjectIdentifier(owner)] = nil
        quiet.remove(ObjectIdentifier(owner))
        if tickers.isEmpty { timer?.invalidate(); timer = nil }
    }

    /// Whether no window can be seen (told by the host): pictures wait then, sound and recordings go on.
    public var isUnseen: (() -> Bool)?
    private var unseen = false, looked: CFTimeInterval = 0
    static let looks: CFTimeInterval = 0.5

    private var names: [ObjectIdentifier: String] = [:]
    /// The kinds of what is ticked now, for looking for what keeps an idle window busy (`moving` in a `--do` script).
    public var tickerNames: [String] { names.values.sorted() }
    public var isRunning: Bool { timer != nil }
    func moves(_ owner: AnyObject) -> Bool { tickers[ObjectIdentifier(owner)] != nil }

    /// Seconds on a steady clock.
    public static func now() -> CFTimeInterval { ProcessInfo.processInfo.systemUptime }

    /// What drawing the window after a tick took, smoothed: the next tick is late by it, since both need the main thread.
    public private(set) var cost: CFTimeInterval = 0
    private var flushed: CFTimeInterval?, rested: CFTimeInterval = 0
    /// Between two pictures of a small mark that moves all the time (a list's): seldom enough that drawing it takes a tenth
    /// of the main thread.
    public var markInterval: CFTimeInterval { max(1.0 / 20, cost * 10) }

    /// The next tick waits until the main queue had its turn: a pass of the loop serves a timer that is due or the queue, and
    /// while the window takes longer to draw than a tick lasts the timer is always due.
    private func rearm(after now: CFTimeInterval) {
        let step = 1 / rate
        next = max(next + step, now)
        // Only in case the queue itself is held up by a loop within one of its blocks.
        timer?.fireDate = Date(timeIntervalSinceNow: 1)
        DispatchQueue.main.async { [weak self] in
            guard let self, let timer = self.timer else { return }
            let wait = self.sleeps ? Self.looks : max(0, self.next - MediaClock.now())
            timer.fireDate = Date(timeIntervalSinceNow: wait)
        }
    }
    private var next: CFTimeInterval = 0, sleeps = false

    private func tick() {
        let now = MediaClock.now()
        sleeps = false
        rearm(after: now)
        if let at = flushed {
            let late = max(0, now - at - 1 / rate)
            cost = min(0.2, cost * 0.7 + late * 0.3)
            // As long as drawing took, the thread is left to everything else.
            rested = now + min(0.2, late)
            flushed = nil
        }
        if let isUnseen, now - looked >= Self.looks { looked = now; unseen = isUnseen() }
        if unseen {
            let heard = tickers.filter { !quiet.contains($0.key) }
            for tick in Array(heard.values) { tick(now) }
            // Nothing but pictures: the clock itself slows down until there is somebody to look.
            if heard.isEmpty { sleeps = true } else { afterTick?() }
            return
        }
        for tick in Array(tickers.values) { tick(now) }
        guard now >= rested, dirty || quiet.count < tickers.count else { return }
        dirty = false
        flushed = now
        afterTick?()
    }
}

/// A `Media("anim:<fit>:<path>")` slot in the history: plays the file in place, looping, muted, only while Loom says
/// the slot is on screen (setPlayable), at most 30 frames a second, decoded at the slot's pixel size.
/// `anim:once:<tag>|<path>` plays once and rests on its last frame, at once when `played` has the tag; "onceflip" and
/// "stickerflip" are mirrored. `<fit>` is "fit", "sticker" (stops at its end unless stickers loop), "gif" and "fill" (GIFs and videos, cropped) or "round" (video messages, in a circle).
public final class AnimatedMediaLayer: LoomHostedLayer {
    public let layer = LoomCALayer()
    public private(set) var name = ""
    /// The tags of `once` animations that have played to their end.
    public static var played: Set<String> = []
    /// One has just reached it.
    public static var onPlayed: ((String) -> Void)?
    /// A frame of a `once` animation that starts something (a winning dice's confetti), by tag; `onMark` is told when it shows.
    public static var marks: [String: Int] = [:]
    public static var onMark: ((String) -> Void)?
    private var path = ""
    private var tag: String?
    private var flipped = false
    private var fill = false
    private var size = CGSize.zero
    private var scale: CGFloat = 2
    private var source: FrameSource?
    private let queue = DispatchQueue(label: "alkugram.animation", qos: .utility)
    private var playable = false
    private var busy = false
    private var started: CFTimeInterval = 0
    private var due: CFTimeInterval = 0
    private var shownFrame = -1
    private var failed = false
    private var rested = false
    /// Settings ▸ Stickers and Emoji ▸ Loop Animated Stickers: without it a sticker plays once each time it comes on screen.
    var loops: () -> Bool = { LocalSettings.shared.bool("stickers.loop") }
    var isMoving: Bool { MediaClock.shared.moves(self) }
    private var playsOnce: Bool { (name.hasPrefix("anim:sticker:") || name.hasPrefix("anim:stickerflip:")) && !loops() }
    /// Frames a second at most.
    var cap: Double = 30
    /// Where the sound of this video is, when it plays with one: the picture keeps to it. Nil: it loops by itself.
    var follow: (() -> Double?)?
    private var following = false
    /// The time of the shown frame.
    private var shownTime = 0.0
    /// A picture of a video is on: its file, its moment and the whole length.
    var onTime: ((String, Double, Double) -> Void)?
    /// Whether this kind of media plays by itself (the autoplay settings); a still first frame otherwise.
    let allowed: (String) -> Bool

    init(allowed: @escaping (String) -> Bool) {
        self.allowed = allowed
        layer.contentsGravity = .resizeAspect
    }

    deinit { MediaClock.shared.remove(self) }

    public var playsMedia: Bool { true }

    public func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        show(element.style.image, size: size, scale: scale)
    }

    func show(_ name: String, size: CGSize, scale: CGFloat) {
        self.size = size
        self.scale = scale
        layer.contentsScale = scale
        guard name != self.name else { return }
        self.name = name
        let parts = name.split(separator: ":", maxSplits: 2).map(String.init)
        guard parts.count == 3 else { return }
        let fit = parts[1]
        path = parts[2]
        tag = nil
        flipped = fit.hasSuffix("flip")
        if fit.hasPrefix("once"), let bar = path.firstIndex(of: "|") {
            tag = String(path[..<bar])
            path = String(path[path.index(after: bar)...])
        }
        fill = !["fit", "sticker", "stickerflip"].contains(fit) && tag == nil
        layer.contentsGravity = fill ? .resizeAspectFill : .resizeAspect
        layer.masksToBounds = fill
        layer.cornerRadius = fit == "round" ? min(size.width, size.height) / 2 : 0
        source = nil
        failed = false
        rested = false
        shownFrame = -1
        layer.contents = nil
        if playable { start() }
    }

    public func setPlayable(_ playable: Bool) {
        guard playable != self.playable else { return }
        self.playable = playable
        if playable { start() } else { MediaClock.shared.remove(self) }
    }

    private func start() {
        guard !failed, !path.isEmpty else { return }
        if let tag, Self.played.contains(tag) {
            if layer.contents == nil || !rested { decode(at: .infinity, now: MediaClock.now(), once: true) }
            return
        }
        guard allowed(name) || follow?() != nil else {
            // Autoplay is off: the first frame only.
            if layer.contents == nil { decode(at: 0, now: MediaClock.now(), once: true) }
            return
        }
        if rested { shownFrame = -1; source?.seek(0) }
        rested = false
        started = MediaClock.now() - (source.map { Double(max(0, shownFrame)) / max(1, $0.fps) } ?? 0)
        due = 0
        MediaClock.shared.add(self, quiet: true) { [weak self] now in self?.tick(now) }
    }

    static func mirrored(_ pixels: [UInt8], width w: Int, height h: Int) -> [UInt8] {
        var made = pixels
        for y in 0..<h {
            for x in 0..<w { for k in 0..<4 { made[(y * w + x) * 4 + k] = pixels[(y * w + w - 1 - x) * 4 + k] } }
        }
        return made
    }

    /// Its sound started, moved or ended.
    func soundChanged() {
        guard playable, !isMoving, follow?() != nil else { return }
        start()
    }

    private func tick(_ now: CFTimeInterval) {
        guard !busy, now >= due else { return }
        if let place = follow?() {
            following = true
            // Paused, or the shown frame is still the one for this moment.
            if shownFrame >= 0, place < shownTime + 0.01, place > shownTime - 0.25 { return }
            decode(at: place, now: now, once: false, to: place)
            return
        }
        if following {
            // The sound is over: from the beginning again, without it.
            following = false
            source?.seek(0)
            if !allowed(name) { MediaClock.shared.remove(self); decode(at: 0, now: now, once: true); return }
        }
        decode(at: now - started, now: now, once: false)
    }

    private func decode(at elapsed: Double, now: CFTimeInterval, once: Bool, to place: Double? = nil) {
        busy = true
        let last = shownTime
        let path = self.path, size = self.size, scale = self.scale, fill = self.fill, cap = self.cap
        let existing = source
        let shown = shownFrame, tag = self.tag, flipped = self.flipped, ends = tag != nil || playsOnce
        queue.async { [weak self] in
            guard let source = existing ?? FrameSource(path: path) else {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.busy = false
                    self.failed = true
                    MediaClock.shared.remove(self)
                }
                return
            }
            let (w, h) = source.pixelSize(for: size, scale: scale, fill: fill)
            var pixels: [UInt8]?
            var frame = shown
            var restart = false, ended = false
            var wait = 1 / min(cap, source.fps), time = last
            if let place, !source.isLottie {
                if place < last - 0.25 || place > last + 2 || shown < 0 { source.seek(max(0, place)) } else if place > last + 0.1 { source.skip(to: place) }
                if let next = source.next(width: w, height: h) {
                    pixels = next.pixels
                    frame = Int((next.time * source.fps).rounded())
                    time = next.time
                } else {
                    wait = 0.1 // (the picture may end before the sound)
                }
            } else if source.isLottie {
                let step = max(1, Int((source.fps / min(cap, source.fps)).rounded()))
                var index = 0
                if ends {
                    index = elapsed.isInfinite ? source.frames - 1 : min(Int(elapsed * source.fps) / step * step, source.frames - 1)
                    // The last frame, even when the steps pass over it.
                    if index + step >= source.frames { index = source.frames - 1 }
                    ended = index == source.frames - 1
                } else {
                    index = (Int(elapsed * source.fps) / step * step) % source.frames
                }
                if index != shown || once {
                    pixels = source.render(frame: index, width: w, height: h)
                    frame = index
                }
                wait = Double(step) / source.fps
            } else {
                // Videos: frames come in order; ones already late are dropped.
                var next = source.next(width: w, height: h)
                if next == nil, ends {
                    ended = true
                } else if elapsed.isInfinite {
                    // To the last picture of a video that has played before.
                    while let later = source.next(width: w, height: h) { next = later }
                    ended = true
                }
                if next == nil, !ended {
                    source.seek(0)
                    restart = true
                    next = source.next(width: w, height: h)
                }
                if let next {
                    pixels = next.pixels
                    frame = Int((next.time * source.fps).rounded())
                    time = next.time
                    wait = max(1 / min(cap, source.fps), 1 / source.fps)
                }
            }
            if flipped { pixels = pixels.map { Self.mirrored($0, width: w, height: h) } }
            let image = pixels.flatMap { LoomCGImage.bgra($0, width: w, height: h) }
            DispatchQueue.main.async {
                guard let self, self.path == path else { return }
                self.source = source
                self.busy = false
                if restart { self.started = now }
                if let image {
                    LoomCATransaction.begin()
                    LoomCATransaction.setDisableActions(true)
                    self.layer.contents = image
                    LoomCATransaction.commit()
                    MediaClock.shared.changed()
                    self.shownFrame = frame
                    self.shownTime = time
                    if !source.isLottie { self.onTime?(path, time, source.duration) }
                }
                if let tag, self.tag == tag, let mark = Self.marks[tag], ended || frame >= mark {
                    Self.marks[tag] = nil
                    Self.onMark?(tag)
                }
                if once || ended { MediaClock.shared.remove(self) }
                if ended, tag == nil { self.rested = true }
                if ended, let tag, self.tag == tag {
                    self.rested = true
                    if Self.played.insert(tag).inserted { Self.onPlayed?(tag) }
                }
                self.due = now + wait * 0.98
            }
        }
    }
}

/// A video message's picture (`round:<chat>:<message>|<clip>|<still>`): the still until the clip shows its first frame, in a
/// circle, the clip looping muted or keeping to its sound.
final class RoundVideoLayer: LoomHostedLayer {
    let layer = LoomCALayer()
    let clip: AnimatedMediaLayer
    private var still = "", picture: (String) -> LoomCGImage?, sound: (String) -> Double?, key = ""

    init(allowed: @escaping (String) -> Bool, picture: @escaping (String) -> LoomCGImage?, sound: @escaping (String) -> Double?) {
        clip = AnimatedMediaLayer(allowed: allowed)
        self.picture = picture
        self.sound = sound
        layer.masksToBounds = true
        layer.contentsGravity = .resizeAspectFill
        layer.addSublayer(clip.layer)
        clip.follow = { [weak self] in self.flatMap { $0.sound($0.key) } }
    }

    var playsMedia: Bool { true }
    func setPlayable(_ playable: Bool) { clip.setPlayable(playable) }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        let parts = element.style.image.dropFirst("round:".count).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3 else { return }
        key = parts[0]
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        layer.contentsScale = scale
        layer.cornerRadius = min(size.width, size.height) / 2
        clip.layer.frame = CGRect(origin: .zero, size: size)
        if still != parts[2] || layer.contents == nil {
            still = parts[2]
            layer.contents = still.isEmpty ? nil : picture(still)
        }
        LoomCATransaction.commit()
        if !parts[1].isEmpty { clip.show("anim:round:" + parts[1], size: size, scale: scale) }
    }
}

/// Makes the history's animation slots (`anim:` names).
public final class MediaPlayback {
    public init() {}
    private var layers: [WeakLayer] = []
    private struct WeakLayer { weak var layer: AnimatedMediaLayer? }

    /// The autoplay settings: GIFs ("data.autoplayGifs") and videos ("data.autoplayVideos"), and Power Saving's.
    public var allowed: (String) -> Bool = { name in
        guard Lockdown.rule(.automaticMedia) == .allow else { return false }
        if name.hasPrefix("anim:gif:") { return PowerSaving.allows("gif") }
        if name.hasPrefix("anim:fill:") || name.hasPrefix("anim:round:") { return PowerSaving.allows("video") }
        if name.hasPrefix("anim:once") { return PowerSaving.allows("emoji_effects") }
        return PowerSaving.allows("stickers")
    }

    /// A picture by its name, for a video message before its clip is here.
    public var picture: (String) -> LoomCGImage? = { _ in nil }
    /// Where a video message's sound is, while it plays ("chat:message").
    public var sound: (String) -> Double? = { _ in nil }
    /// A sound started, moved or ended.
    public func soundChanged() { for entry in layers { entry.layer?.soundChanged() } }

    private struct WeakTimeLabel { weak var label: VideoTimeLeftLayer? }
    /// The labels of the videos that play in their messages.
    private var timeLabels: [WeakTimeLabel] = []

    public func hostedLayer(_ element: Element) -> LoomHostedLayer? {
        layers.removeAll { $0.layer == nil }
        if element.style.image.hasPrefix("round:") {
            let round = RoundVideoLayer(allowed: { [weak self] in self?.allowed($0) ?? true }, picture: { [weak self] in self?.picture($0) },
                                        sound: { [weak self] in self?.sound($0) })
            layers.append(WeakLayer(layer: round.clip))
            return round
        }
        if element.style.image.hasPrefix(VideoTimeLeftLayer.prefix) {
            let label = VideoTimeLeftLayer()
            timeLabels.removeAll { $0.label == nil }
            timeLabels.append(WeakTimeLabel(label: label))
            return label
        }
        guard element.style.image.hasPrefix("anim:") else { return nil }
        let layer = AnimatedMediaLayer(allowed: { [weak self] in self?.allowed($0) ?? true })
        layer.onTime = { [weak self] path, time, duration in self?.timeLabels.forEach { $0.label?.follow(path, at: time, of: duration) } }
        layers.append(WeakLayer(layer: layer))
        return layer
    }
}

import CAlkuMedia
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// A video in the viewer: frames decoded at the shown size on a queue, timed by the sound's clock when there is
/// sound output, by the wall clock otherwise; play, pause, seek. GIFs loop without sound.
/// With a `VideoStream` it plays what is still being downloaded: when that runs out the clock stands (`isBuffering`) until two
/// seconds are here, and another quality takes over at the beginning of a fragment.
final class ViewerVideo {
    private(set) var source: FrameSource?
    private(set) var sound: SoundPlayer?
    let stream: VideoStream?
    let loop: Bool
    /// Where the pictures go; the small window has a layer of its own.
    var layer: ViewerVideoLayer { didSet { layer.layer.contents = shown } }
    private var shown: LoomCGImage?
    let queue = DispatchQueue(label: "alkugram.viewer.video", qos: .userInitiated)
    var onFrame: (() -> Void)?
    var onProgress: (() -> Void)?
    /// Nothing of it can be played.
    var onFailure: (() -> Void)?
    var pixelSize: (() -> CGSize)?
    private(set) var playing = false
    var volume: Double = 0.8 {
        didSet {
            // 0 mutes by pausing the sound: the wall clock goes on.
            if volume > 0 { sound?.setVolume(volume) }
            guard (volume == 0) != (oldValue == 0) else { return }
            if volume == 0 { base = position(volume: oldValue); wallStart = MediaClock.now(); sound?.pause() } else if playing, !isBuffering {
                let now = position(volume: 0)
                base = now
                if stream == nil { sound?.seek(now) } else { sound?.skip(to: now) }
                sound?.play()
            }
        }
    }
    /// The playback speed (0.2 to 2.5); GIFs keep 1.
    var rate: Double = 1 {
        didSet {
            guard rate != oldValue else { return }
            let now = position(rate: oldValue)
            base = now
            wallStart = MediaClock.now()
            sound?.setRate(rate)
        }
    }
    private var base: Double = 0
    private var wallStart: CFTimeInterval = 0
    private var busy = false
    private var generation = 0
    private var pending: (image: LoomCGImage, time: Double)?
    private var lastProgress: CFTimeInterval = 0
    private var scrubbing = false
    private var scrubResume = false
    private(set) var shownTime: Double = 0
    private var ended = false
    private var stopped = false

    // A stream's.
    /// The clock stands until enough has come.
    private(set) var isBuffering = false
    private var readers: [StreamReader] = []
    /// Another quality, open and waiting for its moment.
    private var next: VideoStream.Opened?
    private var isSwitching = false
    private var openings = 0

    init?(path: String, loop: Bool, layer: ViewerVideoLayer) {
        guard let source = FrameSource(path: path), !source.isLottie else { return nil }
        self.source = source
        self.sound = loop ? nil : SoundPlayer(path: path)
        stream = nil
        self.loop = loop
        self.layer = layer
        sound?.setVolume(volume)
    }

    init(stream: VideoStream, layer: ViewerVideoLayer) {
        self.stream = stream
        loop = false
        self.layer = layer
        stream.onChange = { [weak self] in self?.changed() }
        reopen(at: 0)
    }

    deinit { for reader in readers + (next?.readers ?? []) { reader.close() } }

    var duration: Double { stream?.duration ?? max(source?.duration ?? 0, sound?.duration ?? 0) }
    /// The first picture has been shown.
    var hasPicture: Bool { shown != nil }

    /// The playback clock.
    var position: Double { position(rate: rate) }

    private func position(rate: Double? = nil, volume: Double? = nil) -> Double {
        guard playing, !isBuffering else { return base }
        if let sound, sound.hasOutput, volume ?? self.volume > 0 { return sound.position }
        let now = base + (MediaClock.now() - wallStart) * (rate ?? self.rate)
        return stream == nil || duration <= 0 ? now : min(now, duration)
    }

    func play() {
        if ended { seek(0) }
        ended = false
        wallStart = MediaClock.now()
        playing = true
        if volume > 0, !isBuffering { sound?.play() }
        MediaClock.shared.add(self) { [weak self] now in self?.tick(now) }
    }

    func pause() {
        base = position
        playing = false
        sound?.pause()
        // A stream goes on fetching ahead and may change its quality.
        if stream == nil { MediaClock.shared.remove(self) }
    }

    func toggle() { playing ? pause() : play() }

    func stop() {
        playing = false
        stopped = true
        sound?.pause()
        MediaClock.shared.remove(self)
        generation += 1
        next?.close()
        next = nil
        for reader in readers { reader.close() }
        stream?.close()
    }

    func seek(_ seconds: Double) {
        let t = max(0, min(duration > 0 ? duration : seconds, seconds))
        base = t
        wallStart = MediaClock.now()
        ended = false
        generation += 1
        pending = nil
        busy = false
        if stream != nil {
            isBuffering = true
            letGo()
            openings += 1
            let opening = openings
            // While the slider is dragged only where it rests is opened.
            DispatchQueue.main.asyncAfter(deadline: .now() + (scrubbing ? 0.2 : 0)) { [weak self] in
                if let self, self.openings == opening { self.reopen(at: t) }
            }
            return
        }
        guard let source else { return }
        queue.async { source.seek(t) }
        sound?.seek(t)
        if !playing { decodeOne() }
    }

    func beginScrub() {
        scrubResume = playing
        if playing { pause() }
        scrubbing = true
    }

    func endScrub() {
        scrubbing = false
        if scrubResume { play() }
        scrubResume = false
    }

    // MARK: - A stream

    /// What played is read no further: its end is not the video's.
    private func letGo() {
        sound?.pause()
        sound = nil
        source = nil
    }

    private func reopen(at time: Double) {
        guard let stream, !stopped else { return }
        isBuffering = true
        base = time
        generation += 1
        pending = nil
        busy = false
        letGo()
        next?.close()
        next = nil
        isSwitching = false
        for reader in readers { reader.close() }
        readers = []
        openings += 1
        MediaClock.shared.add(self) { [weak self] now in self?.tick(now) }
        stream.open(at: time) { [weak self] opened in
            guard let self, !self.stopped else { opened?.close(); return }
            guard let opened else { self.onFailure?(); return }
            self.install(opened, at: time)
        }
    }

    private func install(_ opened: VideoStream.Opened, at time: Double) {
        for reader in readers { reader.close() }
        readers = opened.readers
        source = opened.source
        sound = opened.sound
        sound?.setRate(rate)
        if volume > 0 { sound?.setVolume(volume) }
        stream?.took(opened)
        base = time
        wallStart = MediaClock.now()
        generation += 1
        pending = nil
        busy = false
        decodeOne()
    }

    private func changed() {
        if MediaClock.now() - lastProgress > 0.25 { lastProgress = MediaClock.now(); onProgress?() }
    }

    /// Enough to go on: two seconds, or all there is.
    private func isReady(at position: Double) -> Bool {
        guard let stream, source != nil else { return false }
        return stream.buffered(from: position, readers: readers) >= min(2, max(0, duration - position - 0.05))
    }

    private func streamTick(_ stream: VideoStream) {
        let now = position
        if isBuffering {
            if source != nil, pending != nil || shownTime >= now - 0.1 && shown != nil && !busy, !readers.contains(where: \.isStarving), isReady(at: now) {
                isBuffering = false
                base = now
                wallStart = MediaClock.now()
                if playing, volume > 0 { sound?.play() }
                onProgress?()
            }
        } else if playing, readers.contains(where: \.isStarving) {
            base = now
            isBuffering = true
            sound?.pause()
            onProgress?()
        }
        if let next, isBuffering, now < next.start - 0.001 {
            // The clock will not get there: the quality is chosen again, for here.
            next.close()
            self.next = nil
            isSwitching = false
        } else if let next, now >= next.start - 0.001 {
            self.next = nil
            isSwitching = false
            // It was opened for a moment that has gone by.
            if now > next.start + 0.02 { next.source.skip(to: now); next.sound?.skip(to: now) }
            let wasBuffering = isBuffering
            install(next, at: now)
            isBuffering = wasBuffering
            if playing, !isBuffering, volume > 0 { sound?.play() }
        }
        guard let wanted = stream.tick(at: now, rate: rate, readers: readers, stands: isBuffering, mayChange: !isSwitching && source != nil && !scrubbing) else { return }
        isSwitching = true
        let opening = openings
        stream.open(at: playing ? wanted.at : now, level: wanted.level) { [weak self] opened in
            guard let self, !self.stopped, self.openings == opening else { opened?.close(); return }
            guard let opened else { self.isSwitching = false; return }
            self.next = opened
        }
    }

    // MARK: - Pictures

    /// One frame while paused (after a seek).
    private func decodeOne() {
        decode { [weak self] image, time in
            guard let self else { return }
            if let image { self.show(image, time) } else if self.stream != nil { self.finish() }
        }
    }

    private func tick(_ now: CFTimeInterval) {
        if let stream {
            streamTick(stream)
            if now - lastProgress > 0.25 { lastProgress = now; onProgress?() }
            guard playing else { return }
        }
        let clock = position
        if let pending, pending.time <= clock + 0.008 {
            self.pending = nil
            show(pending.image, pending.time)
        }
        if pending == nil, !busy, !ended, source != nil {
            decode { [weak self] image, time in
                guard let self else { return }
                if let image {
                    self.pending = (image, time)
                } else if self.loop {
                    self.seek(0)
                } else {
                    self.finish()
                }
            }
        }
        if stream == nil, now - lastProgress > 0.25 {
            lastProgress = now
            onProgress?()
        }
    }

    /// Played to the end.
    private func finish() {
        guard !readers.contains(where: \.isClosed) else { return }
        ended = true
        base = duration
        playing = false
        isBuffering = false
        sound?.pause()
        MediaClock.shared.remove(self)
        onProgress?()
    }

    private func show(_ image: LoomCGImage, _ time: Double) {
        shown = image
        LoomCATransaction.begin()
        LoomCATransaction.setDisableActions(true)
        layer.layer.contents = image
        LoomCATransaction.commit()
        shownTime = time
        onFrame?()
    }

    private func decode(_ done: @escaping (LoomCGImage?, Double) -> Void) {
        guard let source else { return }
        busy = true
        let generation = self.generation
        let box = pixelSize?() ?? CGSize(width: 640, height: 480)
        // Too slow for the speed: leave out the frames whose time has passed.
        let clock = position, late = playing && !isBuffering && clock - shownTime > 0.1
        queue.async { [weak self] in
            if late { source.skip(to: clock) }
            let (w, h) = source.pixelSize(for: box, scale: 1, fill: false)
            let frame = source.next(width: w, height: h)
            let image = frame.flatMap { LoomCGImage.bgra($0.pixels, width: w, height: h) }
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                self.busy = false
                done(image, frame?.time ?? 0)
            }
        }
    }
}

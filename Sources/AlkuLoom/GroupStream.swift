import AlkuCalls
import CAlkuMedia
import Foundation
import Glibc
import TDClient

/// A part of a live stream as the server sends it: a header, then an MP4 (the Mac's BroadcastPartHeader.cpp).
enum StreamPart {
    static let signature: UInt32 = 0xA12E_810D

    /// Where the MP4 begins; nil when the header cannot be read.
    static func slice(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        var at = 0
        func number() -> Int32? {
            guard bytes.count - at >= 4 else { return nil }
            defer { at += 4 }
            return Int32(bitPattern: UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16 | UInt32(bytes[at + 3]) << 24)
        }
        // A TL string: its length, the text, zeros up to a multiple of four.
        func skipText() -> Bool {
            guard at < bytes.count else { return false }
            var length = Int(bytes[at])
            var head = 1
            if length == 254 {
                guard bytes.count - at >= 4 else { return false }
                length = Int(bytes[at + 1]) | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]) << 16
                head = 4
            }
            guard bytes.count - at >= head + length else { return false }
            at = min(bytes.count, at + (head + length + 3) / 4 * 4)
            return true
        }
        guard let mark = number(), UInt32(bitPattern: mark) == signature, skipText(), number() != nil, let events = number(), events > 0,
              let offset = number(), offset >= 0, skipText(), number() != nil, number() != nil, at + Int(offset) < bytes.count else { return nil }
        return data.dropFirst(at + Int(offset))
    }
}

/// Plays a live stream (RTMP) of a video chat the user has joined: asks TDLib for its parts of a second each and shows
/// and sounds them in order, two seconds behind the end, as the Mac's GroupCallStreamPlayer does. Main queue only.
public final class GroupStream {
    public let frames = CallFrames()
    /// The first picture is there; the stream has stopped coming.
    public var onStart: (() -> Void)?
    public var onStop: (() -> Void)?

    static let step: Int64 = 1000
    private let id: Int64
    private let send: (TDObject, @escaping (TDObject) -> Void) -> Void
    private let player: StreamPlayer
    private var next: Int64 = 0
    private var failures = 0
    private var fetching = false
    private var stopped = false
    private var running = false
    /// How long to wait before asking again (shorter in tests).
    var pause: TimeInterval = 0.4
    /// The parts asked for, for tests.
    private(set) var asked: [Int64] = []

    public init(groupCallId: Int64, output: String, silent: Bool, send: @escaping (TDObject, @escaping (TDObject) -> Void) -> Void) {
        id = groupCallId
        self.send = send
        player = StreamPlayer(frames: frames, device: output, silent: silent)
        player.onPicture = { [weak self] in
            guard let self, !self.stopped, !self.running else { return }
            self.running = true
            self.onStart?()
        }
        player.onRoom = { [weak self] in self?.fetch() }
    }

    public func start() { findEnd() }

    public func stop() {
        stopped = true
        player.stop()
    }

    private func again(_ seconds: TimeInterval, _ body: @escaping (GroupStream) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in if let self, !self.stopped { body(self) } }
    }

    /// The stream's end now; two seconds of it are let load.
    private func findEnd() {
        send(TDObject("getGroupCallStreams", ["group_call_id": id])) { [weak self] answer in
            guard let self, !self.stopped else { return }
            guard let end = answer.objects("streams").compactMap({ $0.int("time_offset") }).max(), end > 0 else { self.again(self.pause * 5) { $0.findEnd() }; return }
            self.failures = 0
            self.next = max(0, end / Self.step * Self.step - 2 * Self.step)
            self.fetch()
        }
    }

    private func fetch() {
        guard !stopped, !fetching, next > 0, player.waiting < 3 else { return }
        fetching = true
        let time = next
        asked.append(time)
        send(TDObject("getGroupCallStreamSegment", ["group_call_id": id, "time_offset": time, "scale": 0, "channel_id": 1,
                                                    "video_quality": ["@type": "groupCallVideoQualityFull"]])) { [weak self] answer in
            guard let self, !self.stopped else { return }
            self.fetching = false
            if answer.type == "data", let data = answer.string("data").flatMap({ Data(base64Encoded: $0) }), !data.isEmpty {
                self.failures = 0
                self.next = time + Self.step
                if let slice = StreamPart.slice(data) { self.player.add(slice) }
                self.fetch()
                return
            }
            // Not made yet (TIME_TOO_BIG), or already gone (TIME_TOO_SMALL): then on from the end.
            self.failures += 1
            let gone = answer.string("message")?.contains("TIME_TOO_SMALL") == true
            if gone || self.failures > 20 {
                if !gone, self.running { self.running = false; self.onStop?() }
                self.next = 0
                self.again(gone ? 0 : self.pause * 5) { $0.findEnd() }
            } else {
                self.again(self.pause) { $0.fetch() }
            }
        }
    }
}

/// Decodes and plays the parts on a thread of its own; the sound card is the clock.
final class StreamPlayer: @unchecked Sendable {
    var onPicture: (() -> Void)?
    /// A part has begun to play: there is room for another.
    var onRoom: (() -> Void)?

    private let frames: CallFrames
    private let device: String
    private let silent: Bool
    private let wake = NSCondition()
    private var parts: [Data] = []
    private var stopped = false
    private var started = false
    private static let latency = 0.12

    init(frames: CallFrames, device: String, silent: Bool) {
        self.frames = frames
        self.device = device
        self.silent = silent
    }

    var waiting: Int { wake.lock(); defer { wake.unlock() }; return parts.count }

    func add(_ part: Data) {
        wake.lock()
        parts.append(part)
        let start = !started
        started = true
        wake.signal()
        wake.unlock()
        if start { Thread.detachNewThread { [self] in run() } }
    }

    func stop() {
        wake.lock()
        stopped = true
        parts = []
        wake.signal()
        wake.unlock()
    }

    private func take() -> Data? {
        wake.lock()
        defer { wake.unlock() }
        while parts.isEmpty, !stopped { wake.wait() }
        return stopped ? nil : parts.removeFirst()
    }
    private var isStopped: Bool { wake.lock(); defer { wake.unlock() }; return stopped }

    private func run() {
        guard let sound = am_sound_create() else { return }
        defer { am_sound_free(sound) }
        let hears = !silent && am_sound_open(sound, device, Int32(Self.latency * 1000)) == 0
        var clock = Date(), shown = false
        // Pictures wait as long as their sound does in the output.
        var late: [(due: Double, frame: CallFrame)] = []
        var time = 0.0
        while let part = take() {
            DispatchQueue.main.async { [weak self] in self?.onRoom?() }
            guard let file = MemoryFile(part) else { continue }
            var samples: UnsafePointer<Int16>?
            let count = Int(am_sound_decode(sound, file.path, &samples))
            let video = FrameSource(path: file.path)
            let size = video.map { Self.size($0.width, $0.height) } ?? (0, 0)
            var next = video.flatMap { Self.read($0, size) }
            let start = time, length = count > 0 ? Double(count) / 48000 : max(video?.duration ?? 0, 0)
            let chunk = 960 // 20 ms
            var at = 0
            let silence = [Int16](repeating: 0, count: chunk * 2)
            if clock < Date().addingTimeInterval(-0.5) { clock = Date() }
            while Double(at) / 48000 < length, !isStopped {
                let step = min(chunk, max(1, Int(length * 48000) - at))
                var wrote = false
                if hears {
                    wrote = samples != nil && at + step <= count ? am_sound_write(sound, samples! + at * 2, Int32(step)) == 0 : am_sound_write(sound, silence, Int32(step)) == 0
                }
                if !wrote {
                    clock = clock.addingTimeInterval(Double(step) / 48000)
                    let rest = clock.timeIntervalSinceNow
                    if rest > 0 { Thread.sleep(forTimeInterval: rest) }
                }
                at += step
                time = start + Double(at) / 48000
                while let frame = next, start + frame.time <= time {
                    late.append((start + frame.time + (hears ? Self.latency : 0), frame.frame))
                    next = Self.read(video!, size)
                }
                // Of several due at once only the newest is worth showing.
                if let last = late.lastIndex(where: { $0.due <= time }) {
                    frames.push(late[last].frame)
                    late.removeFirst(last + 1)
                    if !shown { shown = true; DispatchQueue.main.async { [weak self] in self?.onPicture?() } }
                }
            }
        }
    }

    /// No larger than the usual window needs.
    static func size(_ width: Int, _ height: Int) -> (Int, Int) {
        guard width > 0, height > 0 else { return (0, 0) }
        let k = min(1, 1280 / Double(max(width, height)))
        return (max(2, Int(Double(width) * k) / 2 * 2), max(2, Int(Double(height) * k) / 2 * 2))
    }

    private static func read(_ video: FrameSource, _ size: (Int, Int)) -> (time: Double, frame: CallFrame)? {
        guard size.0 > 0, let frame = video.next(width: size.0, height: size.1) else { return nil }
        return (frame.time, CallFrame(pixels: frame.pixels, width: size.0, height: size.1))
    }
}

/// Bytes with a path to read them by, never on the disk.
final class MemoryFile {
    private let descriptor: Int32
    var path: String { "/proc/self/fd/\(descriptor)" }

    init?(_ data: Data) {
        descriptor = data.withUnsafeBytes { am_memory_file($0.baseAddress, $0.count) }
        guard descriptor >= 0 else { return nil }
    }
    deinit { close(descriptor) }
}

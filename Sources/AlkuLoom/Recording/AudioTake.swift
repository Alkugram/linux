import CAlkuMedia
import Foundation

/// The sound of a recording: 48 kHz mono 16-bit samples in a WAV file of the private recordings folder, so that a pause
/// can play it. The microphone's thread appends; everything else may be called from any thread.
public final class AudioTake {
    static let header = 44
    public static let rate = Double(AM_RECORD_RATE)
    public let url: URL
    private let lock = NSLock()
    private var file: FileHandle?
    private var count = 0
    private var peaks: [UInt16] = []
    private var peak: UInt16 = 0
    private var loud: UInt16 = 0
    private var broken = false

    public init?(url: URL) {
        self.url = url
        guard FileManager.default.createFile(atPath: url.path, contents: Self.wavHeader(samples: 0), attributes: [.posixPermissions: 0o600]),
              let file = try? FileHandle(forUpdating: url) else { return nil }
        self.file = file
        _ = try? file.seekToEnd()
    }

    public var duration: Double { lock.withLock { Double(count) / Self.rate } }
    /// True once the disk refused the sound.
    public var failed: Bool { lock.withLock { broken } }

    /// The loudest sample since the last call, for the blob around the button.
    public func takeLevel() -> Int { lock.withLock { defer { loud = 0 }; return Int(loud) } }

    public func append(_ samples: UnsafeBufferPointer<Int16>) {
        guard !samples.isEmpty else { return }
        lock.withLock {
            guard let file, !broken else { return }
            do { try file.write(contentsOf: Data(buffer: samples)) } catch { broken = true; return }
            for sample in samples {
                peak = max(peak, sample.magnitude)
                count += 1
                if count % VoiceWaveform.samplesPerPeak == 0 { peaks.append(peak); loud = max(loud, peak); peak = 0 }
            }
        }
    }

    /// Writes the sizes into the header, so the file plays as it is now.
    public func seal() {
        lock.withLock {
            guard let file else { return }
            try? file.seek(toOffset: 0)
            try? file.write(contentsOf: Self.wavHeader(samples: count))
            _ = try? file.seekToEnd()
        }
    }

    /// Drops everything outside `range` (seconds) for good: going on after a trim.
    public func crop(to range: Range<Double>) -> Bool {
        lock.withLock {
            guard let file else { return false }
            let first = sample(range.lowerBound), last = sample(range.upperBound)
            guard last > first else { return false }
            do {
                if first > 0 {
                    // Moved to the front in pieces: a long recording does not have to fit in memory.
                    var from = first
                    while from < last {
                        let n = min(last - from, 1 << 18)
                        try file.seek(toOffset: UInt64(Self.header + from * 2))
                        guard let data = try file.read(upToCount: n * 2), data.count == n * 2 else { broken = true; return false }
                        try file.seek(toOffset: UInt64(Self.header + (from - first) * 2))
                        try file.write(contentsOf: data)
                        from += n
                    }
                }
                try file.truncate(atOffset: UInt64(Self.header + (last - first) * 2))
                try file.seekToEnd()
            } catch { broken = true; return false }
            let step = VoiceWaveform.samplesPerPeak
            count = last - first
            peaks = Array(peaks[min(peaks.count, first / step)..<min(peaks.count, first / step + count / step)])
            peak = 0
            return true
        }
    }

    private func sample(_ seconds: Double) -> Int { max(0, min(count, Int((seconds * Self.rate).rounded()))) }

    /// `count` waveform values (0…31) of a part of the recording.
    public func waveform(_ range: Range<Double>? = nil, count: Int = 100) -> [UInt8] {
        lock.withLock {
            let step = VoiceWaveform.samplesPerPeak
            let first = min(peaks.count, range.map { sample($0.lowerBound) / step } ?? 0)
            let last = min(peaks.count, max(first, range.map { sample($0.upperBound) / step } ?? peaks.count))
            return VoiceWaveform.values(peaks: peaks[first..<last], count: count)
        }
    }

    /// Opus in OGG of a part of the recording. Slow: not on the main thread.
    public func encodeVoice(_ range: Range<Double>, to out: URL) -> Bool {
        let (first, last) = lock.withLock { (sample(range.lowerBound), sample(range.upperBound)) }
        guard last > first else { return false }
        return am_voice_encode(url.path, Int64(Self.header), Int64(first), Int64(last - first), out.path) == 0
    }

    /// The samples of a part of the recording, `size` at a time.
    func read(_ range: Range<Double>, size: Int, _ body: ([Int16]) -> Bool) -> Bool {
        let (first, last) = lock.withLock { (sample(range.lowerBound), sample(range.upperBound)) }
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        do {
            try file.seek(toOffset: UInt64(Self.header + first * 2))
            var at = first
            while at < last {
                let n = min(size, last - at)
                guard let data = try file.read(upToCount: n * 2), data.count == n * 2 else { return false }
                guard body(data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }) else { return false }
                at += n
            }
        } catch { return false }
        return true
    }

    /// Closes and deletes the file. The recording is gone.
    public func discard() {
        lock.withLock {
            try? file?.close()
            file = nil
            try? FileManager.default.removeItem(at: url)
        }
    }

    deinit { discard() }

    static func wavHeader(samples: Int) -> Data {
        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(clamping: samples * 2)
        data.append(contentsOf: "RIFF".utf8); put(bytes &+ 36)
        data.append(contentsOf: "WAVEfmt ".utf8); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(AM_RECORD_RATE)); put(UInt32(AM_RECORD_RATE * 2)); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: "data".utf8); put(bytes)
        return data
    }
}

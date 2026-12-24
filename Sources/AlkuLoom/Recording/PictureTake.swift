import CAlkuMedia
import Foundation

/// The pictures of a round video message while it is made: JPEGs in memory with their times (at most a minute), and
/// the last one for the preview. The camera's thread appends.
public final class PictureTake {
    /// round_video_encoding's defaults on the Mac: diameter 384, 1000 kbit/s, sound 64 kbit/s, a minute at most.
    public static let side = 384
    public static let videoRate = 1_000_000, audioRate = 64000
    public static let limit = 60.0

    private struct Picture {
        var time: Double
        var data: Data
    }

    private let lock = NSLock()
    private var pictures: [Picture] = []
    private var packer: OpaquePointer?
    private var last: [UInt8] = []
    private var serial = 0

    public init?() {
        packer = am_packer_create(Int32(Self.side))
        if packer == nil { return nil }
    }

    deinit { am_packer_free(packer) }

    public var count: Int { lock.withLock { pictures.count } }

    /// The last picture and its number, for the preview.
    public func latest(after known: Int) -> (serial: Int, pixels: [UInt8])? {
        lock.withLock { serial == known || last.isEmpty ? nil : (serial, last) }
    }

    /// `time` is nil while nothing is recorded: only the preview takes it.
    public func append(_ bgra: UnsafeBufferPointer<UInt8>, at time: Double?) {
        lock.withLock {
            last = Array(bgra)
            serial += 1
            guard let time, let packer, time > pictures.last?.time ?? -1 else { return }
            var data: UnsafePointer<UInt8>?
            let size = am_packer_pack(packer, bgra.baseAddress, &data)
            guard size > 0, let data else { return }
            pictures.append(Picture(time: time, data: Data(bytes: data, count: Int(size))))
        }
    }

    /// Drops everything outside `range`, whose start becomes 0.
    public func crop(to range: Range<Double>) {
        lock.withLock { pictures = Self.cut(pictures, range) }
    }

    /// The pictures of a part, the one showing at its start first.
    private static func cut(_ pictures: [Picture], _ range: Range<Double>) -> [Picture] {
        let first = pictures.lastIndex { $0.time <= range.lowerBound } ?? 0
        return pictures.dropFirst(first).filter { $0.time < range.upperBound }.map { Picture(time: max(0, $0.time - range.lowerBound), data: $0.data) }
    }

    /// The picture showing at a time, BGRA.
    public func picture(at time: Double) -> [UInt8]? {
        lock.withLock {
            guard let found = pictures.last(where: { $0.time <= time }) ?? pictures.first else { return nil }
            return unpack(found.data)
        }
    }

    private func unpack(_ data: Data) -> [UInt8]? {
        guard let packer else { return nil }
        var out = [UInt8](repeating: 0, count: Self.side * Self.side * 4)
        let done = data.withUnsafeBytes { am_packer_unpack(packer, $0.bindMemory(to: UInt8.self).baseAddress, Int32(data.count), &out) }
        return done == 0 ? out : nil
    }

    /// H.264 and AAC in MP4 of a part of the recording. Slow: not on the main thread.
    public func encode(_ range: Range<Double>, sound: AudioTake, to out: URL) -> Bool {
        let pictures = lock.withLock { Self.cut(self.pictures, range) }
        guard !pictures.isEmpty, sound.duration > range.lowerBound, let decoder = am_packer_create(Int32(Self.side)) else { return false }
        defer { am_packer_free(decoder) }
        guard let round = am_round_create(out.path, Int32(Self.side), Int32(Self.videoRate), Int32(Self.audioRate)) else { return false }
        var pixels = [UInt8](repeating: 0, count: Self.side * Self.side * 4)
        var next = 0, heard = 0, good = true
        func picturesUp(to time: Double) {
            while good, next < pictures.count, pictures[next].time <= time {
                let data = pictures[next].data
                if data.withUnsafeBytes({ am_packer_unpack(decoder, $0.bindMemory(to: UInt8.self).baseAddress, Int32(data.count), &pixels) }) == 0 {
                    good = am_round_picture(round, pixels, pictures[next].time) == 0
                }
                next += 1
            }
        }
        picturesUp(to: 0)
        good = sound.read(range, size: 4800) { samples in
            guard am_round_sound(round, samples, Int32(samples.count)) == 0 else { return false }
            heard += samples.count
            picturesUp(to: Double(heard) / AudioTake.rate)
            return good
        } && good
        let finished = am_round_finish(round) == 0
        if !good { try? FileManager.default.removeItem(at: out) }
        return good && finished
    }

    /// The first picture of a part as a JPEG of at most 320 points (what TDLib takes as a thumbnail).
    public func thumbnail(at time: Double) -> (data: Data, side: Int)? {
        guard let pixels = picture(at: time) else { return nil }
        let side = 320, scale = Double(Self.side) / Double(side)
        var small = [UInt8](repeating: 255, count: side * side * 4)
        for y in 0..<side {
            let sy = min(Self.side - 2, Int(Double(y) * scale)), fy = Double(y) * scale - Double(sy)
            for x in 0..<side {
                let sx = min(Self.side - 2, Int(Double(x) * scale)), fx = Double(x) * scale - Double(sx)
                let at = (sy * Self.side + sx) * 4, to = (y * side + x) * 4
                for c in 0..<3 {
                    let top = Double(pixels[at + c]) * (1 - fx) + Double(pixels[at + 4 + c]) * fx
                    let bottom = Double(pixels[at + Self.side * 4 + c]) * (1 - fx) + Double(pixels[at + Self.side * 4 + 4 + c]) * fx
                    small[to + c] = UInt8(max(0, min(255, top * (1 - fy) + bottom * fy)))
                }
            }
        }
        guard let packer = am_packer_create(Int32(side)) else { return nil }
        defer { am_packer_free(packer) }
        var data: UnsafePointer<UInt8>?
        let size = am_packer_pack(packer, small, &data)
        guard size > 0, let data else { return nil }
        return (Data(bytes: data, count: Int(size)), side)
    }
}

import Foundation
import TDClient

/// The qualities of a channel's video (`messageVideo.alternative_videos`) and which one plays, by Telegram for macOS's rules
/// (packages/VideoPreload HLSVideoContent.swift, packages/AdaptiveStreaming, which follow hls.js).
public struct VideoLevel: Equatable {
    /// The shorter side of the picture: what the Mac calls a quality everywhere.
    public var key: Int
    public var width: Int, height: Int
    /// Bits a second: the file's size over the video's length.
    public var bandwidth: Int
    /// The fragmented MP4 and the list of its fragments, TDLib file ids.
    public var file: Int64, size: Int64
    public var playlist: Int64

    public init(key: Int, width: Int, height: Int, bandwidth: Int, file: Int64, size: Int64, playlist: Int64) {
        self.key = key; self.width = width; self.height = height; self.bandwidth = bandwidth
        self.file = file; self.size = size; self.playlist = playlist
    }

    /// SVideoView.roundToStandardQuality.
    public static func standard(_ size: Int) -> Int { [360, 480, 720, 1080, 1440, 2160].min { abs($0 - size) < abs($1 - size) } ?? size }
    public var title: String { "\(Self.standard(key))p" }
}

public enum VideoQuality: Equatable {
    case auto
    case fixed(Int)

    /// As it is kept in the settings ("video.quality").
    public init(setting: String?) { self = setting.flatMap(Int.init).map { .fixed($0) } ?? .auto }
    public var setting: String { if case let .fixed(key) = self { return String(key) }; return "auto" }
    public var key: Int? { if case let .fixed(key) = self { return key }; return nil }
}

public enum VideoLevels {
    /// The levels of a message's video, the smallest first; empty when it has none that play here (HLSQualitySet: only H.264 and
    /// H.265, one file for each quality).
    public static func read(_ content: TDObject?) -> [VideoLevel] {
        guard let content, content.type == "messageVideo", let video = content.object("video") else { return [] }
        let duration = Double(video.int("duration") ?? 0)
        var found: [Int: VideoLevel] = [:]
        for item in content.objects("alternative_videos") {
            guard ["h264", "h265", "avc", "hevc"].contains(item.string("codec") ?? ""), let file = item.object("video"), let id = file.int("id"),
                  let list = item.object("hls_file")?.int("id"), list != 0,
                  let size = file.int("size").flatMap({ $0 > 0 ? $0 : nil }) ?? file.int("expected_size"), size > 0 else { continue }
            let width = Int(item.int("width") ?? 0), height = Int(item.int("height") ?? 0), key = min(width, height)
            guard key > 0 else { continue }
            let bandwidth = duration > 0 ? Int(Double(size) / duration) * 8 : 1_000_000
            // As the Mac, whose later file of the same size takes the place of the earlier.
            found[key] = VideoLevel(key: key, width: width, height: height, bandwidth: bandwidth, file: id, size: size, playlist: list)
        }
        return found.values.sorted { ($0.height, $0.bandwidth, $0.key) < ($1.height, $1.bandwidth, $1.key) }
    }

    /// The one to begin with while nothing is known about the connection: the smallest of at least 600, else the smallest.
    public static func first(_ levels: [VideoLevel]) -> Int {
        let keys = levels.map(\.key).sorted()
        guard let key = keys.first(where: { $0 >= 600 }) ?? keys.first else { return 0 }
        return levels.firstIndex { $0.key == key } ?? 0
    }

    /// The level nearest to a quality chosen by hand, for this video may not have that very one.
    public static func nearest(_ levels: [VideoLevel], to key: Int) -> Int {
        let keys = levels.map(\.key).sorted()
        guard let best = keys.min(by: { abs($0 - key) < abs($1 - key) }) else { return 0 }
        return levels.firstIndex { $0.key == best } ?? 0
    }

    /// The highest level whose bits fit `bandwidth` and whose next piece comes before the player runs dry (hls.js's findBestLevel).
    static func best(_ levels: [VideoLevel], current: Int?, bandwidth: Double, segment: Double, buffered: Double, patience: Double, factor: Double, upFactor: Double) -> Int? {
        let wait = 0.1
        for index in levels.indices.reversed() {
            let usable = (index > (current ?? -1) ? upFactor : factor) * bandwidth, bits = Double(levels[index].bandwidth)
            let time = wait + bits * segment / usable
            if usable >= bits, time <= wait || time < buffered + patience { return index }
        }
        return nil
    }

    /// The level to begin with when an earlier video told how fast the connection is.
    public static func first(_ levels: [VideoLevel], bandwidth: Double?, segment: Double = 5) -> Int {
        guard let bandwidth else { return first(levels) }
        return best(levels, current: nil, bandwidth: bandwidth, segment: segment, buffered: 0, patience: 4, factor: 1, upFactor: 1) ?? 0
    }

    /// The level for the next piece (hls.js's getNextABRAutoLevel): one that never runs dry, else one that does for no longer than
    /// a piece or 4 seconds, else the lowest.
    public static func next(_ levels: [VideoLevel], current: Int, bandwidth: Double, segment: Double, buffered: Double) -> Int {
        guard levels.count > 1 else { return current }
        if buffered > 0, let level = best(levels, current: current, bandwidth: bandwidth, segment: segment, buffered: buffered, patience: 0, factor: 0.95, upFactor: 0.7) { return level }
        return best(levels, current: current, bandwidth: bandwidth, segment: segment, buffered: buffered, patience: min(segment > 0 ? segment : 4, 4), factor: 0.95, upFactor: 0.7) ?? 0
    }
}

/// How fast bytes come, in bits a second (hls.js's estimator): the smaller of a quick and a slow average over the time spent
/// downloading, so it falls quickly and rises slowly.
public struct BandwidthEstimate: Equatable {
    private struct Average: Equatable {
        var half: Double, value = 0.0, weight = 0.0
        mutating func add(_ sample: Double, weight w: Double) {
            let keep = pow(0.5, w / half)
            value = sample * (1 - keep) + keep * value
            weight += w
        }
        var estimate: Double { weight > 0 ? value / (1 - pow(0.5, weight / half)) : 0 }
    }
    private var fast = Average(half: 3), slow = Average(half: 9)
    public init() {}

    public mutating func add(bytes: Int64, seconds: Double) {
        guard bytes > 0 else { return }
        let time = max(seconds, min(0.05, Double(bytes) / 100_000_000))
        fast.add(Double(bytes) * 8 / time, weight: time)
        slow.add(Double(bytes) * 8 / time, weight: time)
    }

    /// nil before anything was measured.
    public var bitsPerSecond: Double? { fast.weight >= 0.001 ? min(fast.estimate, slow.estimate) : nil }
}

/// The list of a quality's fragments: an HLS media playlist whose pieces are byte ranges of one file (HLSMediaPlaylist.swift).
public struct FragmentList: Equatable {
    public struct Fragment: Equatable {
        public var start: Double, duration: Double
        public var bytes: Range<Int64>
    }
    /// The file's beginning, which every piece needs before it.
    public var header: Range<Int64>
    public var fragments: [Fragment]
    public var duration: Double { fragments.last.map { $0.start + $0.duration } ?? 0 }
    public var longest: Double { fragments.map(\.duration).max() ?? 0 }

    public init(header: Range<Int64>, fragments: [Fragment]) { self.header = header; self.fragments = fragments }

    /// nil when it is not such a list or a range lies outside the file.
    public init?(_ text: String, size: Int64) {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.first == "#EXTM3U" else { return nil }
        func range(_ value: String, after end: Int64) -> Range<Int64>? {
            let parts = value.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")).split(separator: "@", maxSplits: 1).map { Int64($0) }
            guard let length = parts.first ?? nil, length > 0, length <= size else { return nil }
            let start = parts.count > 1 ? parts[1] ?? -1 : end
            return start >= 0 && start <= size - length ? start..<(start + length) : nil
        }
        var header: Range<Int64> = 0..<0, list: [Fragment] = [], duration: Double?, bytes: Range<Int64>?, time = 0.0
        for line in lines.dropFirst() {
            if line.hasPrefix("#EXTINF:") {
                guard let value = Double(line.dropFirst(8).prefix { $0 != "," }), value.isFinite, value >= 0 else { return nil }
                duration = value
            } else if line.hasPrefix("#EXT-X-BYTERANGE:") {
                guard let found = range(String(line.dropFirst(17)), after: list.last?.bytes.upperBound ?? 0) else { return nil }
                bytes = found
            } else if line.hasPrefix("#EXT-X-MAP:") {
                guard let at = line.range(of: "BYTERANGE=") else { continue }
                let rest = line[at.upperBound...], value = rest.first == "\"" ? rest.dropFirst().prefix { $0 != "\"" } : rest.prefix { $0 != "," }
                guard let found = range(String(value), after: 0) else { return nil }
                header = found
            } else if !line.hasPrefix("#"), !line.isEmpty {
                guard let part = bytes else { return nil }
                list.append(Fragment(start: time, duration: duration ?? 0, bytes: part))
                time += duration ?? 0
                duration = nil
                bytes = nil
            }
        }
        guard !list.isEmpty else { return nil }
        self.init(header: header, fragments: list)
    }

    /// The fragment that shows at `time`.
    public func index(at time: Double) -> Int { max(0, (fragments.firstIndex { $0.start > time } ?? fragments.count) - 1) }

    /// The bytes that make a file of their own from the fragment at `time` on.
    public func pieces(from time: Double) -> [Range<Int64>] {
        let first = fragments[index(at: time)].bytes.lowerBound
        // The first fragment's bytes may hold the beginning too.
        if header.isEmpty || first < header.upperBound { return [first..<fragments.last!.bytes.upperBound] }
        return [header, first..<fragments.last!.bytes.upperBound]
    }

    /// Up to which moment the file is there when the bytes from the fragment at `time` on reach to `end`.
    public func time(reached end: Int64, from time: Double) -> Double {
        var reached = time
        for fragment in fragments[index(at: time)...] {
            if fragment.bytes.upperBound <= end { reached = fragment.start + fragment.duration; continue }
            let length = Double(fragment.bytes.count)
            if end > fragment.bytes.lowerBound, length > 0 { reached = max(reached, fragment.start + fragment.duration * Double(end - fragment.bytes.lowerBound) / length) }
            break
        }
        return reached
    }
}

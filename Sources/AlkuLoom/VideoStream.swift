import AlkuCore
import CAlkuMedia
import Foundation
import TDClient

/// A file of TDLib's that is read while it is downloaded. Readers wait on their own threads; the main thread asks TDLib for
/// the place the longest waiting one needs (`downloadFile` with an offset) and hears what has come (`updateFile`).
final class StreamedFile {
    let id: Int64, size: Int64
    private weak var account: Account?
    private var watch: UUID?
    private let condition = NSCondition()

    // Under the condition's lock.
    private var ready: [Range<Int64>] = []
    private var path = ""
    private var descriptor: Int32 = -1
    private var oldDescriptors: [Int32] = []
    private var waiting: [(reader: ObjectIdentifier, offset: Int64)] = []
    private var closed = false

    // The main thread's.
    /// Where the download goes on that TDLib was last asked for, and when it was.
    private var asked: (from: Int64, end: Int64, at: Double)?
    private var active = false
    private var last: (bytes: Int64, at: Double)?
    /// Not past this byte (the fragments of the next minute); nil: to the end.
    var limit: Int64?
    /// Bytes that came and the seconds they took.
    var onBytes: ((Int64, Double) -> Void)?
    var onChange: (() -> Void)?
    /// Someone else wanted this file before: closing leaves the download alone.
    private let wasWanted: Bool

    init(_ file: TDObject, account: Account) {
        id = file.int("id") ?? 0
        size = file.int("size").flatMap { $0 > 0 ? $0 : nil } ?? file.int("expected_size") ?? 0
        self.account = account
        wasWanted = account.files.state(file).isDownloading
        take(file)
        watch = account.files.watch(id) { [weak self] in self?.take($0) }
    }

    deinit {
        for one in oldDescriptors + [descriptor] where one >= 0 { Foundation.close(one) }
    }

    var isComplete: Bool { condition.withLock { ready.first == 0..<max(1, size) } }

    /// How far the bytes from `offset` on reach.
    func end(from offset: Int64) -> Int64 { condition.withLock { ready.first { $0.contains(offset) }?.upperBound ?? offset } }
    var ranges: [Range<Int64>] { condition.withLock { ready } }

    private func take(_ file: TDObject) {
        guard let local = file.object("local") else { return }
        let complete = local.bool("is_downloading_completed"), place = local.string("path") ?? ""
        let from = complete ? 0 : local.int("download_offset") ?? 0, count = complete ? size : local.int("downloaded_prefix_size") ?? 0
        condition.lock()
        if !place.isEmpty, place != path {
            let opened = open(place, O_RDONLY | O_CLOEXEC)
            if opened >= 0 {
                if descriptor >= 0 { oldDescriptors.append(descriptor) } // somebody may be reading from it
                descriptor = opened
                path = place
            }
        }
        if count > 0, descriptor >= 0 { Self.add(from..<min(size, from + count), to: &ready) }
        condition.broadcast()
        condition.unlock()
        let now = MediaClock.now(), bytes = local.int("downloaded_size") ?? 0, isActive = local.bool("is_downloading_active")
        if let last, active, bytes > last.bytes { onBytes?(bytes - last.bytes, now - last.at) }
        if bytes != last?.bytes || !isActive { last = (bytes, now) }
        active = isActive
        onChange?()
        pump()
    }

    static func add(_ range: Range<Int64>, to list: inout [Range<Int64>]) {
        guard !range.isEmpty else { return }
        var made = range, rest: [Range<Int64>] = []
        for one in list {
            if one.upperBound < made.lowerBound || one.lowerBound > made.upperBound { rest.append(one) }
            else { made = min(one.lowerBound, made.lowerBound)..<max(one.upperBound, made.upperBound) }
        }
        list = (rest + [made]).sorted { $0.lowerBound < $1.lowerBound }
    }

    /// What comes within a second and a half; asking anew for less would only stop the download.
    private var near: Int64 { min(1 << 20, max(1 << 14, Int64((VideoStream.bandwidth.bitsPerSecond ?? 1_400_000) / 8 * 1.5))) }

    /// Asks TDLib for what a reader waits for. Called when one begins to wait, when bytes came, and every now and then.
    func pump() {
        guard let first = condition.withLock({ closed ? nil : waiting.first?.offset }) else { return }
        let now = MediaClock.now()
        if let asked {
            // On its way already: the download runs towards it and is not far.
            let reached = end(from: asked.from)
            if first >= asked.from, first < asked.end, first <= reached + near, active || now - asked.at < 0.5 { return }
            if first == asked.from, now - asked.at < 0.5 { return }
        }
        ask(from: first)
    }

    /// Goes on ahead of the readers, up to `limit`.
    func readAhead(from offset: Int64) {
        guard let limit, !active, condition.withLock({ !closed && waiting.isEmpty }) else { return }
        let reached = end(from: offset)
        if reached < min(limit, size), MediaClock.now() - (asked?.at ?? 0) > 0.5 { ask(from: reached) }
    }

    private func ask(from offset: Int64) {
        guard let account, offset < size else { return }
        // A limit would stop a download of the whole file.
        let end = account.files.isWanted(id) ? size : limit.map { max(offset + 1, min(size, $0)) } ?? size
        asked = (offset, end, MediaClock.now())
        last = (last?.bytes ?? 0, MediaClock.now()) // the time nothing was asked for says nothing about the connection
        account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 32, "offset": offset, "limit": end == size ? 0 : end - offset, "synchronous": false])) { [weak self] in
            if $0.type == "file" { self?.take($0) }
        }
    }

    /// On a reader's thread: up to `count` bytes, 0 at the end, -1 when the reader or the file was closed.
    func read(_ offset: Int64, into out: UnsafeMutablePointer<UInt8>, count: Int, for reader: StreamReader) -> Int {
        if offset >= size { return 0 }
        condition.lock()
        let key = ObjectIdentifier(reader)
        var isWaiting = false
        while true {
            if closed || reader.isClosed { break }
            if let range = ready.first(where: { $0.contains(offset) }) {
                let descriptor = self.descriptor
                waiting.removeAll { $0.reader == key }
                reader.waitingSince = nil
                condition.unlock()
                let n = pread(descriptor, out, Int(min(Int64(count), range.upperBound - offset)), off_t(offset))
                return n > 0 ? n : -1
            }
            if !isWaiting {
                isWaiting = true
                waiting.append((key, offset))
                reader.waitingSince = MediaClock.now()
                DispatchQueue.main.async { [weak self] in self?.pump() }
            }
            condition.wait()
        }
        waiting.removeAll { $0.reader == key }
        reader.waitingSince = nil
        condition.unlock()
        return -1
    }

    func wake(_ body: () -> Void) { condition.withLock { body(); condition.broadcast() } }
    func waitingSince(_ reader: StreamReader) -> Double? { condition.withLock { reader.waitingSince } }

    /// Nobody watches the video any more. What has come stays in TDLib's cache; the rest is not fetched, unless it is wanted elsewhere.
    func close() {
        wake { closed = true }
        guard let account else { return }
        if let watch { account.files.unwatch(id, watch) }
        watch = nil
        if asked != nil, active, !wasWanted, !account.files.isWanted(id), !isComplete {
            account.client.send(TDObject("cancelDownloadFile", ["file_id": id, "only_if_pending": false]))
        }
    }
}

/// One decoder's way through a file: all of it, or pieces laid one after another (a fragmented MP4 from some moment on).
final class StreamReader {
    let file: StreamedFile
    let pieces: [Range<Int64>]
    let forward: Bool
    /// Both under the file's lock.
    fileprivate(set) var isClosed = false
    fileprivate(set) var waitingSince: Double?
    private let lock = NSLock()
    private var reached: Int64 = 0

    init(_ file: StreamedFile, pieces: [Range<Int64>]? = nil) {
        self.file = file
        self.pieces = pieces ?? [0..<file.size]
        forward = pieces != nil
    }

    /// The byte of the file read last.
    var place: Int64 { lock.withLock { reached } }

    private func read(_ offset: Int64, _ out: UnsafeMutablePointer<UInt8>, _ count: Int) -> Int {
        var rest = offset
        for piece in pieces {
            let length = Int64(piece.count)
            if rest >= length { rest -= length; continue }
            let at = piece.lowerBound + rest
            let n = file.read(at, into: out, count: Int(min(Int64(count), length - rest)), for: self)
            if n > 0 { lock.withLock { reached = at + Int64(n) } }
            return n
        }
        return 0
    }

    func close() { file.wake { isClosed = true } }
    var isStarving: Bool { file.waitingSince(self).map { MediaClock.now() - $0 > 0.25 } ?? false }

    /// For a decoder, which lets go of it in the end.
    var source: am_source {
        am_source(context: Unmanaged.passRetained(self).toOpaque(), size: pieces.reduce(0) { $0 + Int64($1.count) }, read: { context, offset, out, count in
            guard let context, let out else { return -1 }
            return Int32(Unmanaged<StreamReader>.fromOpaque(context).takeUnretainedValue().read(offset, out, Int(count)))
        }, release: { context in
            if let context { Unmanaged<StreamReader>.fromOpaque(context).release() }
        }, forward: forward ? 1 : 0)
    }
}

/// A message's video that plays while it is downloaded: one of its qualities (`alternative_videos`), or the original where there
/// is no other. The quality is the user's choice or, on Auto, what the connection carries (VideoQuality.swift).
public final class VideoStream {
    /// What plays: the picture, the sound and their readers.
    struct Opened {
        var source: FrameSource
        var sound: SoundPlayer?
        var level: Int
        var start: Double
        var readers: [StreamReader]
        func close() { for reader in readers { reader.close() } }
    }

    let account: Account
    public let levels: [VideoLevel]
    private let content: TDObject
    private let original: TDObject?
    private var files: [Int64: StreamedFile] = [:]
    private var lists: [Int: FragmentList] = [:]
    private var failed: Set<Int> = []
    private(set) var level = 0
    public private(set) var quality: VideoQuality
    private let statedDuration: Double
    private var opening: [StreamReader] = []
    private var lastChoice = 0.0
    private(set) var isClosed = false
    /// Something came: the ranges behind the slider changed.
    var onChange: (() -> Void)?
    var log: (String) -> Void = { print("alkugram: viewer: \($0)") }
    /// What earlier videos of this run said about the connection.
    static var bandwidth = BandwidthEstimate()
    private static let queue = DispatchQueue(label: "alkugram.viewer.open", qos: .userInitiated, attributes: .concurrent)

    /// Whether a message's video can play before it is here whole.
    static func fits(_ message: HistoryMessage, account: Account) -> Bool {
        // A secret chat's files are deciphered from their beginning, all of it.
        guard message.contentType == "messageVideo", message.selfDestruct == nil, !HistoryStore.isSecret(message.chatId), let content = message.content else { return false }
        if !VideoLevels.read(content).isEmpty { return true }
        guard let file = content.object("video")?.object("video"), file.int("id") != nil, (file.int("size") ?? 0) > 0 else { return false }
        return !account.files.state(file).isLocal
    }

    init(_ message: HistoryMessage, account: Account, quality: VideoQuality) {
        self.account = account
        content = message.content ?? TDObject("messageVideo")
        original = content.object("video")?.object("video")
        statedDuration = Double(content.object("video")?.int("duration") ?? 0)
        let levels = VideoLevels.read(content)
        self.levels = levels
        self.quality = levels.isEmpty ? .auto : quality.key.map { .fixed(levels[VideoLevels.nearest(levels, to: $0)].key) } ?? .auto
        level = quality.key.map { VideoLevels.nearest(levels, to: $0) } ?? VideoLevels.first(levels, bandwidth: Self.bandwidth.bitsPerSecond)
    }

    var duration: Double { lists[level]?.duration ?? statedDuration }
    /// Qualities as the menu lists them, the best first.
    public var choices: [VideoLevel] { levels.enumerated().filter { !failed.contains($0.offset) }.map(\.element).sorted { $0.key > $1.key } }

    func choose(_ next: VideoQuality) {
        quality = next
        lastChoice = 0
        if let key = next.key { log("quality \(VideoLevel.standard(key))p chosen") } else { log("quality: automatic") }
    }

    // MARK: - Files

    private func file(_ id: Int64, _ make: () -> TDObject?) -> StreamedFile? {
        if let file = files[id] { return file }
        guard let object = make() else { return nil }
        let file = StreamedFile(object, account: account)
        guard file.size > 0 else { return nil }
        file.onBytes = { Self.bandwidth.add(bytes: $0, seconds: $1) }
        file.onChange = { [weak self] in self?.onChange?() }
        files[id] = file
        return file
    }

    private func alternative(_ id: Int64) -> TDObject? {
        content.objects("alternative_videos").lazy.flatMap { [$0.object("video"), $0.object("hls_file")] }.compactMap { $0 }.first { $0.int("id") == id }
    }

    private var current: StreamedFile? { levels.isEmpty ? original?.int("id").flatMap { files[$0] } : files[levels[level].file] }

    /// A quality's list of fragments, a small file.
    private func list(_ index: Int, _ done: @escaping (FragmentList?) -> Void) {
        if let list = lists[index] { return done(list) }
        let level = levels[index]
        func read(_ path: String?) {
            var list: FragmentList?
            if let path, let data = FileManager.default.contents(atPath: path), data.count < 1 << 21 { list = FragmentList(String(decoding: data, as: UTF8.self), size: level.size) }
            if let list { lists[index] = list } else { failed.insert(index); log("no fragments of \(level.title)") }
            done(list)
        }
        let known = account.files.state(alternative(level.playlist))
        if let path = known.path { return read(path) }
        account.client.send(TDObject("downloadFile", ["file_id": level.playlist, "priority": 32, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
            guard let self, !self.isClosed else { return }
            read(AlkuCore.FileTransfers.State(file).path)
        }
    }

    // MARK: - Opening

    /// Opens a quality (the current one without a name) at a moment; nil when it cannot be read or something newer was opened.
    func open(at time: Double, level wanted: Int? = nil, _ done: @escaping (Opened?) -> Void) {
        for reader in opening { reader.close() }
        opening = []
        guard !levels.isEmpty else {
            guard let id = original?.int("id"), let file = file(id, { original }) else { return done(nil) }
            return open(StreamReader(file), StreamReader(file), at: time, level: 0, done)
        }
        let index = wanted ?? level
        list(index) { [weak self] list in
            guard let self, !self.isClosed else { return }
            guard let list else {
                // Another quality, if one is left.
                guard let other = self.levels.indices.filter({ !self.failed.contains($0) }).min(by: { abs($0 - index) < abs($1 - index) }) else { return done(nil) }
                if wanted == nil { self.level = other }
                return wanted == nil ? self.open(at: time, done) : done(nil)
            }
            let level = self.levels[index]
            guard let file = self.file(level.file, { self.alternative(level.file) }) else { self.failed.insert(index); return done(nil) }
            self.limit(file, list, at: time)
            let pieces = list.pieces(from: time)
            self.open(StreamReader(file, pieces: pieces), StreamReader(file, pieces: pieces), at: time, level: index, done)
            // The others' lists: a change of quality must not wait for them.
            for other in self.levels.indices where self.lists[other] == nil && !self.failed.contains(other) { self.list(other) { _ in } }
        }
    }

    private func open(_ picture: StreamReader, _ sound: StreamReader, at time: Double, level: Int, _ done: @escaping (Opened?) -> Void) {
        opening = [picture, sound]
        let duration = self.duration
        Self.queue.async { [weak self] in
            let source = FrameSource(source: picture.source)
            if let source, time > 0 { picture.forward ? source.skip(to: time) : source.seek(time) }
            let player = source == nil ? nil : SoundPlayer(source: sound.source, start: time, duration: duration)
            DispatchQueue.main.async {
                let opened = source.map { Opened(source: $0, sound: player, level: level, start: time, readers: [picture, sound]) }
                guard let self, !self.isClosed, self.opening.first === picture else { opened?.close(); return }
                self.opening = []
                done(opened)
            }
        }
    }

    /// The new quality plays now.
    func took(_ opened: Opened) {
        guard level != opened.level else { return }
        let old = levels[level]
        level = opened.level
        files.removeValue(forKey: old.file)?.close()
        log("plays \(levels[level].title)")
    }

    // MARK: - While it plays

    private func limit(_ file: StreamedFile, _ list: FragmentList, at time: Double) {
        // A minute ahead, no more: the user may not stay.
        file.limit = list.fragments[list.index(at: min(list.duration, time + 60))].bytes.upperBound
    }

    /// How many seconds from `time` on are here.
    func buffered(from time: Double, readers: [StreamReader]) -> Double {
        guard let file = current else { return 0 }
        if file.isComplete { return max(0, duration - time) }
        if !levels.isEmpty {
            guard let list = lists[level] else { return 0 }
            let from = list.fragments[list.index(at: time)].bytes.lowerBound
            return max(0, list.time(reached: file.end(from: from), from: list.fragments[list.index(at: time)].start) - time)
        }
        guard file.size > 0, let place = readers.map(\.place).max() else { return 0 }
        return Double(file.end(from: max(0, place - 1)) - place) / Double(file.size) * duration
    }

    /// What is here, as parts of the slider.
    var ranges: [(Double, Double)] {
        guard let file = current, file.size > 0 else { return [] }
        guard !levels.isEmpty else { return file.ranges.map { (Double($0.lowerBound) / Double(file.size), Double($0.upperBound) / Double(file.size)) } }
        guard let list = lists[level], list.duration > 0 else { return [] }
        var made: [(Double, Double)] = []
        let ready = file.ranges
        for fragment in list.fragments where ready.contains(where: { $0.lowerBound <= fragment.bytes.lowerBound && $0.upperBound >= fragment.bytes.upperBound }) {
            let from = fragment.start / list.duration, to = (fragment.start + fragment.duration) / list.duration
            if let last = made.last, from - last.1 < 0.0001 { made[made.count - 1].1 = to } else { made.append((from, to)) }
        }
        return made
    }

    /// Fetches ahead and says which quality should play from which moment on, when that is not the one that does.
    func tick(at position: Double, rate: Double, readers: [StreamReader], stands: Bool, mayChange ready: Bool) -> (level: Int, at: Double)? {
        for file in files.values { file.pump() }
        guard let file = current else { return nil }
        guard !levels.isEmpty, let list = lists[level] else { return nil }
        limit(file, list, at: position)
        file.readAhead(from: list.fragments[list.index(at: position)].bytes.lowerBound)
        let now = MediaClock.now()
        guard ready, now - lastChoice > 1 else { return nil }
        lastChoice = now
        if let key = quality.key {
            let wanted = VideoLevels.nearest(levels, to: key)
            return wanted == level || failed.contains(wanted) ? nil : (wanted, position)
        }
        guard let speed = Self.bandwidth.bitsPerSecond else { return nil }
        let index = list.index(at: position), next = VideoLevels.next(levels, current: level, bandwidth: speed, segment: list.fragments[index].duration,
                                                                    buffered: buffered(from: position, readers: readers) / max(0.2, rate))
        guard next != level, !failed.contains(next), lists[next] != nil else { return nil }
        if stands { return (next, position) }
        // From the beginning of a fragment that is still to come.
        guard let from = list.fragments.first(where: { $0.start > position + 1 })?.start else { return nil }
        return (next, from)
    }

    func close() {
        isClosed = true
        for reader in opening { reader.close() }
        opening = []
        for file in files.values { file.close() }
        files = [:]
    }
}

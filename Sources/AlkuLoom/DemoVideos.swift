import AlkuCore
import CAlkuMedia
import Foundation
import TDClient

/// A video in several qualities for demo mode and the tests: made here from an invented clip and told by the server in parts,
/// as TDLib tells a file that is being downloaded (an offset, what is there from it on, and a file with holes on the disk).
public final class DemoVideos {
    struct Quality { var width: Int, height: Int, rate: Int }

    static let messageId: Int64 = 20_050
    /// The original; then the qualities, and their lists of fragments ten further.
    static let original: Int64 = 21_500
    static let qualities = [Quality(width: 640, height: 360, rate: 350_000), Quality(width: 854, height: 480, rate: 900_000), Quality(width: 1280, height: 720, rate: 2_400_000)]

    /// Bytes a second.
    public var speed: Double = 700_000
    /// What the server has, by file id.
    private(set) var files: [Int64: String] = [:]
    /// What has come of each.
    private(set) var ready: [Int64: [Range<Int64>]] = [:]
    private var runs: [Int64: Int] = [:]
    private let folder = NSTemporaryDirectory() + "alkugram-demo-videos-\(UUID().uuidString)"

    init(files: [Int64: String] = DemoVideos.clips.map(DemoVideos.files) ?? [:]) { self.files = files }
    deinit { try? FileManager.default.removeItem(atPath: folder) }

    /// The folder of the invented clips when it has the ones this needs (scripts/linux/demo-media.py).
    static var clips: String? {
        guard ChatHistoryLibrary.demoClip("long.wav") != nil else { return nil }
        return ChatHistoryLibrary.demoClip("long.mp4").map { ($0 as NSString).deletingLastPathComponent }
    }
    /// Previews of videos on YouTube and Vimeo, invented too: demo mode plays a stand-in (ExternalVideo.swift).
    static func links(now t: Int) -> [TDObject] {
        [("YouTube", "https://www.youtube.com/watch?v=AlkuGramDmo&t=75", "Loom on Linux, a tour", 21_520), ("Vimeo", "https://vimeo.com/100200300", "Windows that draw themselves", 21_521)].enumerated().map { i, video in
            TDObject(["@type": "message", "id": messageId + 1 + Int64(i), "chat_id": 3001, "date": t - 70 + i, "is_outgoing": false, "edit_date": 0,
                      "sender_id": ["@type": "messageSenderUser", "user_id": 2003], "content": [
                "@type": "messageText", "text": ["@type": "formattedText", "text": video.1, "entities": [] as [Any]] as [String: Any], "link_preview": [
                    "@type": "linkPreview", "url": video.1, "display_url": video.1, "site_name": video.0, "title": video.2,
                    "description": ["@type": "formattedText", "text": "", "entities": [] as [Any]] as [String: Any], "author": "", "show_large_media": true,
                    "type": ["@type": "linkPreviewTypeEmbeddedVideoPlayer", "url": "", "duration": 90, "width": 1280, "height": 720, "thumbnail": [
                        "@type": "photo", "sizes": [["@type": "photoSize", "type": "x", "width": 320, "height": 180, "photo": [
                            "@type": "file", "id": video.3, "local": ["@type": "localFile", "is_downloading_completed": true, "path": "demo"]] as [String: Any]] as [String: Any]]] as [String: Any]] as [String: Any],
                ] as [String: Any]] as [String: Any]])
        }
    }
    static var hasClips: Bool { clips != nil }

    static func files(_ folder: String) -> [Int64: String] {
        var made = [original: folder + "/stream-original.mp4"]
        for (i, quality) in qualities.enumerated() {
            made[original + 1 + Int64(i)] = "\(folder)/stream-\(quality.height).mp4"
            made[original + 11 + Int64(i)] = "\(folder)/stream-\(quality.height).m3u8"
        }
        return made
    }

    /// Makes what is missing in a folder, which takes some seconds the first time.
    static func prepare(_ folder: String, clip: String, sound: String?, qualities: [Quality] = DemoVideos.qualities, length: Double) -> Bool {
        let manager = FileManager.default
        if !manager.fileExists(atPath: folder + "/stream-original.mp4") {
            guard let last = qualities.last, write(clip, sound: sound, Quality(width: last.width, height: last.height, rate: last.rate * 2), length: length, fragmented: false, to: folder + "/stream-original.mp4") else { return false }
        }
        for quality in qualities where !manager.fileExists(atPath: "\(folder)/stream-\(quality.height).m3u8") {
            let path = "\(folder)/stream-\(quality.height).mp4"
            guard write(clip, sound: sound, quality, length: length, fragmented: true, to: path), let data = manager.contents(atPath: path), let list = playlist(data, length: length) else { return false }
            try? list.write(toFile: "\(folder)/stream-\(quality.height).m3u8", atomically: true, encoding: .utf8)
        }
        return true
    }

    private static func write(_ clip: String, sound: String?, _ quality: Quality, length: Double, fragmented: Bool, to path: String) -> Bool {
        var plan = am_compose_plan()
        let (w, h) = (Int32(quality.width), Int32(quality.height))
        (plan.width, plan.height) = (w, h)
        let tone = sound.flatMap { strdup($0) }
        defer { free(tone) }
        var job = am_edit(start: 0, end: length, decodeWidth: w, decodeHeight: h, plan: plan, mute: sound == nil ? 0 : 1, videoRate: Int32(quality.rate), audioRate: 64_000, audioChannels: 1,
                          copy: 0, keyframes: 2, sound: UnsafePointer(tone), soundStart: 0, still: 0, soundVolume: 1, ownVolume: 0, fragmented: fragmented ? 1 : 0)
        return am_edit_video(clip, path, &job, nil, nil) == 0
    }

    /// The list of a fragmented file's pieces, read from its boxes: each `moof` with the `mdat` after it, and when its first
    /// track (the picture) begins.
    static func playlist(_ data: Data, length: Double) -> String? {
        let data = [UInt8](data)
        func number(_ at: Int, _ count: Int) -> Int { at + count <= data.count ? data[at..<at + count].reduce(0) { $0 << 8 | Int($1) } : 0 }
        func boxes(_ range: Range<Int>) -> [(name: String, at: Int, body: Range<Int>)] {
            var list: [(name: String, at: Int, body: Range<Int>)] = [], at = range.lowerBound
            while at + 8 <= range.upperBound {
                let size = number(at, 4)
                guard size >= 8, at + size <= range.upperBound else { break }
                list.append((String(decoding: data[at + 4..<at + 8], as: UTF8.self), at, at + 8..<at + size))
                at += size
            }
            return list
        }
        func inside(_ range: Range<Int>, _ path: String...) -> Range<Int>? {
            path.reduce(range) { found, name in found.flatMap { boxes($0).first { $0.name == name }?.body } }
        }
        // Both boxes begin with a version; 1 has 64-bit times.
        guard let clock = inside(0..<data.count, "moov", "trak", "mdia", "mdhd").map({ number($0.lowerBound + (data[$0.lowerBound] == 1 ? 20 : 12), 4) }), clock > 0 else { return nil }
        var pieces: [(from: Int, to: Int, start: Double)] = []
        for box in boxes(0..<data.count) {
            if box.name == "moof", let time = inside(box.body, "traf", "tfdt") {
                pieces.append((box.at, box.body.upperBound, Double(number(time.lowerBound + 4, data[time.lowerBound] == 1 ? 8 : 4)) / Double(clock)))
            } else if box.name == "mdat", !pieces.isEmpty { pieces[pieces.count - 1].to = box.body.upperBound }
        }
        guard let first = pieces.first else { return nil }
        let ends = pieces.dropFirst().map(\.start) + [length], durations = zip(pieces, ends).map { max(0.01, $1 - $0.start) }
        var text = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(Int((durations.max() ?? 2).rounded(.up)))\n#EXT-X-MAP:URI=\"mtproto\",BYTERANGE=\"\(first.from)@0\"\n"
        for (piece, duration) in zip(pieces, durations) { text += "#EXTINF:\(duration),\n#EXT-X-BYTERANGE:\(piece.to - piece.from)@\(piece.from)\nmtproto\n" }
        return text + "#EXT-X-ENDLIST\n"
    }

    // MARK: - The message

    static func content(_ files: [Int64: String], qualities: [Quality] = DemoVideos.qualities, length: Int) -> [String: Any] {
        func file(_ id: Int64) -> [String: Any] {
            let size = files[id].flatMap { try? FileManager.default.attributesOfItem(atPath: $0)[.size] as? NSNumber }?.int64Value ?? 0
            return ["@type": "file", "id": id, "size": size, "expected_size": size, "local": ["@type": "localFile", "path": ""] as [String: Any], "remote": ["@type": "remoteFile"] as [String: Any]]
        }
        let last = qualities.last ?? Quality(width: 1280, height: 720, rate: 0)
        return ["@type": "messageVideo", "caption": ["@type": "formattedText", "text": "Half a minute by the river, in three qualities"] as [String: Any], "video": [
            "@type": "video", "duration": length, "width": last.width, "height": last.height, "file_name": "river.mp4", "mime_type": "video/mp4", "supports_streaming": true,
            "thumbnail": ["@type": "thumbnail", "format": ["@type": "thumbnailFormatJpeg"], "width": 320, "height": 180,
                          "file": ["@type": "file", "id": 21_520, "local": ["@type": "localFile", "is_downloading_completed": true, "path": "demo:video"] as [String: Any]] as [String: Any]] as [String: Any],
            "video": file(original),
        ] as [String: Any], "alternative_videos": qualities.enumerated().map { i, quality in
            ["@type": "alternativeVideo", "id": "\(i + 1)", "width": quality.width, "height": quality.height, "codec": "h264",
             "video": file(original + 1 + Int64(i)), "hls_file": file(original + 11 + Int64(i))] as [String: Any]
        }]
    }

    static func message(now: Int) -> TDObject? {
        guard let clips, prepare(clips, clip: clips + "/long.mp4", sound: clips + "/long.wav", length: 30) else { return nil }
        return TDObject(["@type": "message", "id": messageId, "chat_id": Int64(3001), "date": now - 70, "is_outgoing": false, "edit_date": 0,
                         "sender_id": ["@type": "messageSenderUser", "user_id": 2002] as [String: Any], "content": content(files(clips), length: 30)])
    }

    /// Whether the server gives this message's video.
    public func has(_ message: HistoryMessage) -> Bool { message.id == Self.messageId && !files.isEmpty }

    // MARK: - The server

    public func install(on server: FakeTDServer) {
        guard !files.isEmpty else { return }
        let mine = { [weak self] (request: TDObject) in self?.files[request.int("file_id") ?? 0] != nil }
        server.on("downloadFile", when: mine) { [weak self, weak server] request in
            guard let self, let server, let id = request.int("file_id") else { return TDObject("ok") }
            return self.download(id, from: request.int("offset") ?? 0, limit: request.int("limit") ?? 0, server)
        }
        server.on("cancelDownloadFile", when: mine) { [weak self, weak server] request in
            guard let self, let server, let id = request.int("file_id") else { return TDObject("ok") }
            self.runs[id, default: 0] += 1
            server.push(TDObject("updateFile", ["file": self.file(id, from: 0, active: false)]))
            return TDObject("ok")
        }
    }

    private func file(_ id: Int64, from offset: Int64, active: Bool) -> [String: Any] {
        let size = Int64(files[id].flatMap { try? FileManager.default.attributesOfItem(atPath: $0)[.size] as? Int } ?? 0)
        let ranges = ready[id] ?? [], complete = ranges.first == 0..<size
        return ["@type": "file", "id": id, "size": size, "expected_size": size, "remote": ["@type": "remoteFile"] as [String: Any],
                "local": ["@type": "localFile", "path": ranges.isEmpty ? "" : "\(folder)/\(id).mp4", "is_downloading_active": active && !complete, "is_downloading_completed": complete,
                          "download_offset": offset, "downloaded_prefix_size": (ranges.first { $0.contains(offset) }?.upperBound ?? offset) - offset,
                          "downloaded_size": ranges.reduce(0) { $0 + Int64($1.count) }] as [String: Any]]
    }

    private func download(_ id: Int64, from offset: Int64, limit: Int64, _ server: FakeTDServer) -> TDObject {
        guard let path = files[id], let from = FileHandle(forReadingAtPath: path) else { return TDObject("error", ["code": 400, "message": "Invalid file identifier"]) }
        let size = Int64((try? from.seekToEnd()) ?? 0), place = "\(folder)/\(id).mp4"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: place) { FileManager.default.createFile(atPath: place, contents: nil) }
        let to = FileHandle(forUpdatingAtPath: place)
        let run = (runs[id] ?? 0) + 1
        runs[id] = run
        func put(_ range: Range<Int64>) {
            guard !range.isEmpty, let to else { return }
            try? from.seek(toOffset: UInt64(range.lowerBound))
            try? to.seek(toOffset: UInt64(range.lowerBound))
            if let part = try? from.read(upToCount: range.count) { try? to.write(contentsOf: part) }
            StreamedFile.add(range, to: &ready[id, default: []])
        }
        // A small file is there at once.
        if size < 50_000 { put(0..<size); return TDObject(file(id, from: 0, active: false)) }
        let end = limit > 0 ? min(size, offset + limit) : size
        func step() {
            guard runs[id] == run else { return }
            // The first byte that is missing from the place asked for on; then, without a limit, from the beginning.
            var at = ready[id]?.first { $0.contains(offset) }?.upperBound ?? offset
            var until = end
            if at >= end, limit == 0 { at = ready[id]?.first { $0.contains(0) }?.upperBound ?? 0; until = offset }
            let next = min(until, at + Int64(speed / 20))
            if next > at { put(at..<next) }
            let done = next >= until && (limit > 0 || ready[id]?.first == 0..<size)
            server.push(TDObject("updateFile", ["file": file(id, from: offset, active: !done)]))
            if !done { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { step() } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { step() }
        return TDObject(file(id, from: offset, active: true))
    }
}

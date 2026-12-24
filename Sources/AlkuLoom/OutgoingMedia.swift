import AlkuCore
import CAlkuMedia
import Foundation
import LoomPlatform
import TDClient

/// A file about to be sent: what it is, its size, length, title and performer, and its picture.
public final class OutgoingFile {
    public enum Kind: String { case photo, video, gif, audio, file }

    /// Another one with another picture: rows and image caches go by it.
    public internal(set) var id: String
    public let path: String
    public let name: String
    public let size: Int
    public let kind: Kind
    public let width: Int
    public let height: Int
    public let duration: Int
    public let title: String
    public let performer: String
    let hasPicture: Bool
    public var spoiler = false
    /// What the photo editor made it from: the untouched file and the edit, to take up again.
    public internal(set) var source: (path: String, edit: PhotoEdit)?

    /// The video editor's: the untouched video and the edit.
    public internal(set) var film: (path: String, edit: VideoEdit)?
    /// A file still being written (an edited video) and its first picture.
    let render: VideoRender?
    private let poster: PhotoPicture?
    /// A video's own cover, a JPEG.
    public internal(set) var cover: String?

    /// An edited video, which is there once `render` is done.
    init(render: VideoRender, name: String, animated: Bool, width: Int, height: Int, duration: Double, poster: PhotoPicture?) {
        id = UUID().uuidString
        path = render.path
        self.name = name
        size = 0
        kind = animated ? .gif : .video
        self.width = width
        self.height = height
        self.duration = max(1, Int(duration.rounded()))
        title = ""
        performer = ""
        hasPicture = poster != nil
        self.render = render
        self.poster = poster
    }

    static let audioExtensions: Set<String> = ["mp3", "m4a", "aac", "flac", "wav", "ogg", "oga", "opus", "wma", "aiff", "aif"]
    /// What Telegram plays as a video; other containers go as files.
    static let playableExtensions: Set<String> = ["mp4", "m4v", "mov"]

    /// Reads the file (its header, not its content). nil when there is no such file, or it is a folder or empty.
    public init?(path: String) {
        var folder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &folder), !folder.boolValue,
              let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber, size.intValue > 0 else { return nil }
        id = UUID().uuidString
        render = nil
        poster = nil
        self.path = path
        name = (path as NSString).lastPathComponent
        self.size = size.intValue
        let ext = (path as NSString).pathExtension.lowercased()
        var info = am_file_info()
        let read = (Account.mediaExtensions.contains(ext) || Self.audioExtensions.contains(ext)) && am_probe(path, &info) == 0
        width = Int(info.width)
        height = Int(info.height)
        duration = Int(info.duration.rounded())
        func text<T>(_ field: T) -> String { withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }.trimmingCharacters(in: .whitespacesAndNewlines) }
        title = text(info.title)
        performer = text(info.performer)
        let video = read && info.has_video != 0 && info.width > 0 && info.height > 0
        // messages.sendMedia's limits for a photo: a ratio of at most 20.
        let sane = video && max(width, height) <= 20 * min(width, height)
        if ext == "gif", video { kind = .gif }
        else if Self.playableExtensions.contains(ext), video { kind = .video }
        else if Account.photoExtensions.contains(ext) || ext == "tiff", sane { kind = .photo }
        else if Self.audioExtensions.contains(ext), read, info.has_audio != 0 { kind = .audio }
        else { kind = .file }
        hasPicture = video || (read && info.has_cover != 0)
    }

    /// Waits for an edited video to be written; not on the main thread.
    public var isWritten: Bool { render?.wait() ?? true }
    public var isVisual: Bool { kind == .photo || kind == .video || kind == .gif }

    struct Picture { var pixels: [UInt8]; var width: Int; var height: Int; var turned: Bool }

    /// The picture fitted in box × box pixels (never enlarged).
    func picture(box: Int) -> Picture? {
        guard hasPicture else { return nil }
        if let cover {
            var w: Int32 = 0, h: Int32 = 0
            guard let data = am_picture(cover, Int32(box), &w, &h, nil) else { return nil }
            defer { am_free(data) }
            return Picture(pixels: Array(UnsafeBufferPointer(start: data, count: Int(w) * Int(h) * 4)), width: Int(w), height: Int(h), turned: false)
        }
        if let poster {
            return PhotoEdit().render(poster, limit: box).map { Picture(pixels: $0.pixels, width: $0.width, height: $0.height, turned: false) }
        }
        var w: Int32 = 0, h: Int32 = 0, turned: Int32 = 0
        guard let data = am_picture(path, Int32(box), &w, &h, &turned) else { return nil }
        defer { am_free(data) }
        return Picture(pixels: Array(UnsafeBufferPointer(start: data, count: Int(w) * Int(h) * 4)), width: Int(w), height: Int(h), turned: turned != 0)
    }

    /// The picture for the photo editor, upright, at most 2560 a side.
    public static func editable(_ path: String) -> PhotoPicture? {
        var w: Int32 = 0, h: Int32 = 0
        guard let data = am_picture(path, 2560, &w, &h, nil) else { return nil }
        defer { am_free(data) }
        return PhotoPicture(pixels: Array(UnsafeBufferPointer(start: data, count: Int(w) * Int(h) * 4)), width: Int(w), height: Int(h))
    }

    /// Writes an edited picture as a new file with the original's name; an empty edit gives the original back.
    public static func edited(_ picture: PhotoPicture, from path: String, _ edit: PhotoEdit) -> OutgoingFile? {
        if edit.isEmpty { return OutgoingFile(path: path) }
        guard let shown = edit.render(picture) else { return nil }
        let folder = folder.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(((path as NSString).lastPathComponent as NSString).deletingPathExtension + ".jpg").path
        guard am_write_jpeg(target, shown.pixels, Int32(shown.width), Int32(shown.height), 90) == 0, let file = OutgoingFile(path: target) else { return nil }
        file.source = (path, edit)
        return file
    }

    /// A JPEG of an edited picture, at most 1280 a side.
    public static func cover(_ picture: PhotoPicture, _ edit: PhotoEdit) -> String? {
        edit.render(picture, limit: 1280).flatMap { write(Picture(pixels: $0.pixels, width: $0.width, height: $0.height, turned: false), quality: 87) }
    }
    /// A JPEG of the picture, at most `box` a side.
    public static func jpeg(_ picture: PhotoPicture, box: Int) -> String? {
        PhotoEdit().render(picture, limit: box).flatMap { write(Picture(pixels: $0.pixels, width: $0.width, height: $0.height, turned: false), quality: 90) }
    }

    // MARK: Files made for sending

    /// Where resized photos, thumbnails, archives and pasted pictures go; TDLib uploads from here, so they stay until
    /// the next start.
    public static let folder: URL = {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-outgoing")
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let date = (try? old.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            if date < Date(timeIntervalSinceNow: -2 * 24 * 3600) { try? FileManager.default.removeItem(at: old) }
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }()

    static func write(_ picture: Picture, quality: Int32) -> String? {
        let path = folder.appendingPathComponent(UUID().uuidString + ".jpg").path
        return am_write_jpeg(path, picture.pixels, Int32(picture.width), Int32(picture.height), quality) == 0 ? path : nil
    }

    private func thumbnail() -> [String: Any]? {
        guard let picture = picture(box: 320), let path = Self.write(picture, quality: 80) else { return nil }
        return ["@type": "inputThumbnail", "thumbnail": Self.local(path), "width": picture.width, "height": picture.height]
    }

    static func local(_ path: String) -> [String: Any] { ["@type": "inputFileLocal", "path": path] }

    /// The InputMessageContent without its caption. Reads and writes files: not on the main thread for big ones.
    /// A photo is sent as Telegram's clients send it, a JPEG of at most 1280 points a side (2560 when `large`).
    func content(asMedia: Bool, large: Bool) -> [String: Any] {
        var input: [String: Any] = [:]
        func message(_ type: String, _ field: String) -> [String: Any] {
            input["@type"] = "input" + type
            return ["@type": "inputMessage" + type, field: input]
        }
        if kind == .audio {
            input = ["audio": Self.local(path), "duration": duration, "title": title, "performer": performer]
            if let thumbnail = thumbnail() { input["album_cover_thumbnail"] = thumbnail }
            return message("Audio", "audio")
        }
        if asMedia {
            switch kind {
            case .photo:
                let box = large ? 2560 : 1280
                let ext = (path as NSString).pathExtension.lowercased()
                if let picture = picture(box: box) {
                    let asIs = ["jpg", "jpeg"].contains(ext) && !picture.turned && max(width, height) <= box && size < 5_000_000
                    if let file = asIs ? path : Self.write(picture, quality: 87) {
                        input = ["photo": Self.local(file), "width": picture.width, "height": picture.height]
                        return message("Photo", "photo")
                    }
                }
            case .video:
                input = ["video": Self.local(path), "duration": duration, "width": width, "height": height, "supports_streaming": true]
                if let thumbnail = thumbnail() { input["thumbnail"] = thumbnail }
                if let cover { input["cover"] = Self.local(cover) }
                return message("Video", "video")
            case .gif:
                input = ["animation": Self.local(path), "duration": duration, "width": width, "height": height]
                return message("Animation", "animation")
            case .audio, .file: break
            }
        }
        input = ["document": Self.local(path)]
        // A picture sent as a file stays one: TDLib would otherwise turn it into an animation or a video.
        if isVisual { input["disable_content_type_detection"] = true }
        if let thumbnail = thumbnail() { input["thumbnail"] = thumbnail }
        return message("Document", "document")
    }

    /// Which files may share an album: Telegram takes photos with videos, files with files, songs with songs.
    enum AlbumClass { case visual, document, audio, alone }
    func albumClass(asMedia: Bool) -> AlbumClass {
        if kind == .audio { return .audio }
        guard asMedia else { return .document }
        switch kind {
        case .photo, .video: return .visual
        case .gif: return .alone
        default: return .document
        }
    }
}

/// How the files of the preview go out.
public struct OutgoingMedia {
    public var files: [OutgoingFile]
    public var asMedia = true
    public var grouped = true
    public var captionAbove = false
    public var largePhotos = false
    public var caption = FormattedText()
    /// Stars to see it, in a channel: photos and videos only.
    public var price: Int64?
    public init(_ files: [OutgoingFile]) { self.files = files }

    /// Photos and videos as one message of paid media (TDLib has it for nothing else); nil when something else is among them.
    static func paid(_ contents: [[String: Any]], price: Int64, caption: [String: Any]?, above: Bool) -> [String: Any]? {
        var media: [[String: Any]] = []
        for content in contents {
            guard let photo = content["photo"] as? [String: Any] ?? content["video"] as? [String: Any] else { return nil }
            var item: [String: Any] = ["@type": "inputPaidMedia", "added_sticker_file_ids": [Any](), "width": photo["width"] ?? 0, "height": photo["height"] ?? 0]
            if let thumbnail = photo["thumbnail"] { item["thumbnail"] = thumbnail }
            if content["@type"] as? String == "inputMessagePhoto" {
                item["type"] = ["@type": "inputPaidMediaTypePhoto"]
                item["media"] = photo["photo"]
            } else {
                var type: [String: Any] = ["@type": "inputPaidMediaTypeVideo", "start_timestamp": 0, "duration": photo["duration"] ?? 0, "supports_streaming": photo["supports_streaming"] ?? true]
                if let cover = photo["cover"] { type["cover"] = cover }
                item["type"] = type
                item["media"] = photo["video"]
            }
            media.append(item)
        }
        var message: [String: Any] = ["@type": "inputMessagePaidMedia", "star_count": price, "paid_media": media, "show_caption_above_media": above, "payload": ""]
        if let caption { message["caption"] = caption }
        return message
    }

    /// canCollagesFromUrl: only songs, or no songs and nothing animated.
    public static func canGroup(_ files: [OutgoingFile], asMedia: Bool) -> Bool {
        let songs = files.filter { $0.kind == .audio }.count
        if songs > 0 { return songs == files.count }
        return !(asMedia && files.contains { $0.kind == .gif })
    }

    /// The messages and albums, in order. As the Mac sends them: albums of ten, the caption on the first with a photo
    /// or video (else the last); ungrouped files with a text send the text first, as a message of its own.
    /// Waits for edited videos still being written; nothing when one could not be.
    public func batches() -> [[[String: Any]]] {
        guard files.allSatisfy(\.isWritten) else { return [] }
        let contents = files.map { file -> [String: Any] in
            var content = file.content(asMedia: asMedia, large: largePhotos)
            if ["inputMessagePhoto", "inputMessageVideo", "inputMessageAnimation"].contains(content["@type"] as? String ?? "") {
                if file.spoiler { content["has_spoiler"] = true }
                if captionAbove { content["show_caption_above_media"] = true }
            }
            return content
        }
        var groups: [[Int]] = []
        for index in files.indices {
            let kind = files[index].albumClass(asMedia: asMedia)
            if grouped, kind != .alone, let last = groups.last, last.count < 10, files[last[0]].albumClass(asMedia: asMedia) == kind {
                groups[groups.count - 1].append(index)
            } else {
                groups.append([index])
            }
        }
        var batches = groups.map { $0.map { contents[$0] } }
        let caption = caption.trimmed
        if let price {
            // As the Mac: every paid album has the text; files one by one have it before them.
            let isApart = files.count > 1 && !grouped, text = caption.isEmpty || isApart ? nil : caption.td
            let paid = batches.compactMap { Self.paid($0, price: price, caption: text, above: captionAbove) }
            // All or nothing: what cannot be paid never goes out for free.
            guard paid.count == batches.count else { return [] }
            return (isApart && !caption.isEmpty ? [[["@type": "inputMessageText", "text": caption.td]]] : []) + paid.map { [$0] }
        }
        guard !caption.isEmpty, !batches.isEmpty else { return batches }
        if files.count > 1, !grouped {
            batches.insert([["@type": "inputMessageText", "text": caption.td]], at: 0)
        } else {
            let group = groups.firstIndex { files[$0[0]].isVisual && asMedia } ?? groups.count - 1
            // An album of files shows its text under the last one, an album of photos the first one's.
            let item = files[groups[group][0]].isVisual && asMedia ? 0 : batches[group].count - 1
            batches[group][item]["caption"] = caption.td
        }
        return batches
    }
}

/// Files packed into a .zip without compressing them ("Send as archive").
public enum ZipArchive {
    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
    }

    /// Writes `paths` into a new archive at `target`; false when a file cannot be read, or is over 4 GB (which needs
    /// the 64-bit format).
    public static func write(_ paths: [String], to target: String) -> Bool {
        guard FileManager.default.createFile(atPath: target, contents: nil), let out = FileHandle(forWritingAtPath: target) else { return false }
        defer { try? out.close() }
        func bytes(_ values: [(UInt64, Int)]) -> Data { Data(values.flatMap { value, count in (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }) }
        var directory = Data(), offset: UInt64 = 0, names = Set<String>(), count: UInt64 = 0
        for path in paths {
            guard let file = FileHandle(forReadingAtPath: path) else { return false }
            defer { try? file.close() }
            // Two files of one name: "a (2).txt".
            let base = (path as NSString).lastPathComponent as NSString
            var name = base as String, copy = 2
            while !names.insert(name).inserted {
                name = base.deletingPathExtension + " (\(copy))" + (base.pathExtension.isEmpty ? "" : "." + base.pathExtension)
                copy += 1
            }
            var crc: UInt32 = 0xFFFF_FFFF, size: UInt64 = 0
            while let chunk = try? file.read(upToCount: 1 << 20), !chunk.isEmpty {
                for byte in chunk { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
                size += UInt64(chunk.count)
            }
            crc ^= 0xFFFF_FFFF
            guard size < 0xFFFF_FFFF, offset + size < 0xFFFF_0000 else { return false }
            let title = Data(name.utf8)
            // Version 2.0, UTF-8 names, stored, 1 January 1980.
            let common: [(UInt64, Int)] = [(20, 2), (0x0800, 2), (0, 2), (0, 2), (0x21, 2), (UInt64(crc), 4), (size, 4), (size, 4), (UInt64(title.count), 2), (0, 2)]
            let header = bytes([(0x0403_4B50, 4)] + common) + title
            directory += bytes([(0x0201_4B50, 4), (20, 2)] + common + [(0, 2), (0, 2), (0, 2), (0, 4), (offset, 4)]) + title
            do {
                try out.write(contentsOf: header)
                try file.seek(toOffset: 0)
                while let chunk = try file.read(upToCount: 1 << 20), !chunk.isEmpty { try out.write(contentsOf: chunk) }
            } catch { return false }
            offset += UInt64(header.count) + size
            count += 1
        }
        let end = bytes([(0x0605_4B50, 4), (0, 2), (0, 2), (count, 2), (count, 2), (UInt64(directory.count), 4), (offset, 4), (0, 2)])
        return (try? out.write(contentsOf: directory + end)) != nil
    }
}

import Foundation
import TDClient

extension HistoryMessage {
    /// The message's own file (a document, video, song, voice…; a photo's largest size), as TDLib's `file`.
    public var file: TDObject? { content.flatMap(HistoryMessage.file) }

    public static func file(_ content: TDObject) -> TDObject? {
        switch content.type {
        case "messagePhoto":
            return content.object("photo")?.objects("sizes").max { ($0.int("width") ?? 0) < ($1.int("width") ?? 0) }?.object("photo")
        case "messageVideoNote": return content.object("video_note")?.object("video")
        case "messageVoiceNote": return content.object("voice_note")?.object("voice")
        case "messageDocument", "messageVideo", "messageAudio", "messageAnimation":
            let key = String(content.type.dropFirst("message".count)).lowercased()
            return content.object(key)?.object(key)
        default: return nil
        }
    }

    /// A name for the file when it is saved: its own, else the Mac's `photo_yyyy-MM-dd HH.mm.ss.jpeg` pattern. A name
    /// from a chat never brings a folder with it.
    public var fileName: String {
        let content = self.content
        let own = ["document", "video", "audio", "animation"].lazy.compactMap { content?.object($0)?.string("file_name") }.first { !$0.isEmpty }
        if let own {
            let name = own.split(whereSeparator: { $0 == "/" || $0 == "\0" }).last.map(String.init) ?? ""
            if !name.isEmpty, name != ".", name != ".." { return name }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let stamp = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(date)))
        switch contentType {
        case "messagePhoto": return "photo_\(stamp).jpeg"
        case "messageVoiceNote": return "voice_\(stamp).ogg"
        case "messageAudio": return "audio_\(stamp).mp3"
        case "messageAnimation": return "gif_\(stamp).mp4"
        case "messageVideo", "messageVideoNote": return "video_\(stamp).mp4"
        default: return "file_\(stamp)"
        }
    }
}

extension HistoryMessage {
    /// The caption of a message with media ("" without one).
    public var caption: String { content?.object("caption")?.string("text") ?? "" }

    /// What an album of this message's kind holds: pictures lie in a grid, files and songs under each other.
    public enum AlbumKind { case pictures, files, music }
    public var albumKind: AlbumKind? {
        guard albumId != nil else { return nil }
        switch contentType {
        case "messagePhoto", "messageVideo": return .pictures
        case "messageDocument": return .files
        case "messageAudio": return .music
        default: return nil
        }
    }

    /// The history's rows: the messages of one album together, everything else alone.
    public static func grouped(_ messages: [HistoryMessage]) -> [[HistoryMessage]] {
        var result: [[HistoryMessage]] = []
        for message in messages {
            if let kind = message.albumKind, let last = result.last?.last, last.albumId == message.albumId, last.albumKind == kind,
               last.isIncoming == message.isIncoming, (result.last?.count ?? 0) < 10 {
                result[result.count - 1].append(message)
            } else {
                result.append([message])
            }
        }
        return result
    }
}

/// Parsed contents by their JSON: the rows ask for a message's content several times on every layout.
enum ContentCache {
    nonisolated(unsafe) private static var parsed: [String: TDObject] = [:]
    private static let lock = NSLock()

    static func object(_ json: String) -> TDObject? {
        lock.lock()
        defer { lock.unlock() }
        if let object = parsed[json] { return object }
        guard let object = TDObject.parse(json) else { return nil }
        if parsed.count > 1500 { parsed.removeAll(keepingCapacity: true) }
        parsed[json] = object
        return object
    }
}

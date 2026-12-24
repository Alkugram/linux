import AlkuCore
import Foundation
import TDClient

/// The folder where recordings live while they are made and sent: private to the user, every file named after the
/// process that made it. A recording is deleted when it is cancelled; the encoded file when its message has been sent
/// or deleted. What a crashed run left is deleted at the next start.
public final class RecordingFiles {
    public let folder: URL
    /// Encoded files on their way: path → the pending message.
    private var outgoing: [String: Int64] = [:]
    private var counter = 0
    /// A message that failed to send can be sent again for this long after the app was closed.
    static let kept: TimeInterval = 86400

    public init(folder: URL? = nil) {
        let cache = ProcessInfo.processInfo.environment["XDG_CACHE_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? NSHomeDirectory() + "/.cache"
        self.folder = folder ?? URL(fileURLWithPath: cache).appendingPathComponent("AlkuGram/recordings")
    }

    public func make(_ kind: String) -> URL? {
        do { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) } catch { return nil }
        // A folder that was there before keeps its rights otherwise.
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        counter += 1
        return folder.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString.prefix(8))-\(counter).\(kind)")
    }

    /// Deletes what runs that are gone left: takes at once, encoded files (perhaps of a message that failed) after a day.
    public func clean(isRunning: (Int32) -> Bool = { kill($0, 0) == 0 || errno == EPERM }, now: Date = Date()) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            guard let pid = file.lastPathComponent.split(separator: "-").first.flatMap({ Int32($0) }), !isRunning(pid) else { continue }
            let made = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            let encoded = ["ogg", "mp4", "jpg"].contains(file.pathExtension)
            if !encoded || now.timeIntervalSince(made) > Self.kept { remove(file.path) }
        }
    }

    /// The encoded file `path` went out as `message` (0 until the server answers).
    public func sending(_ path: String, message: Int64) { outgoing[path] = message }
    public var isSending: Bool { !outgoing.isEmpty }

    /// Deletes a file and its thumbnail.
    public func remove(_ path: String) {
        outgoing[path] = nil
        try? FileManager.default.removeItem(atPath: path)
        if path.hasSuffix(".mp4") { try? FileManager.default.removeItem(atPath: path + ".jpg") }
    }

    /// TDLib's updates: a sent or deleted message no longer needs its file, a failed one keeps it for another try.
    public func handle(_ update: TDObject) {
        switch update.type {
        case "updateMessageSendSucceeded":
            let old = update.int("old_message_id") ?? 0
            for (path, message) in outgoing where old != 0 && message == old { remove(path) }
            // Also one that an earlier run left on its way.
            if let path = update.object("message").flatMap(Self.path), path.hasPrefix(folder.path + "/") { remove(path) }
        case "updateMessageSendFailed" where !outgoing.isEmpty:
            guard let message = update.object("message"), let id = message.int("id") else { return }
            let old = update.int("old_message_id") ?? 0
            for (path, known) in outgoing where (old != 0 && known == old) || Self.path(message) == path { outgoing[path] = id }
        case "updateNewMessage" where !outgoing.isEmpty:
            // Sending again makes a new message with the same file.
            guard let message = update.object("message"), let id = message.int("id"), let path = Self.path(message), outgoing[path] != nil else { return }
            outgoing[path] = id
        case "updateDeleteMessages" where !outgoing.isEmpty:
            guard update.bool("is_permanent"), !update.bool("from_cache") else { return }
            let ids = Set((update["message_ids"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.int64Value ?? ($0 as? Int64) ?? ($0 as? Int).map(Int64.init) })
            for (path, message) in outgoing where ids.contains(message) { remove(path) }
        default: break
        }
    }

    static func path(_ message: TDObject) -> String? {
        let content = message.object("content")
        let file = content?.object("voice_note")?.object("voice") ?? content?.object("video_note")?.object("video")
        return file?.object("local")?.string("path")
    }
}

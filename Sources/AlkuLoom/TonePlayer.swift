import AlkuCore
import Foundation
import TDClient

/// Plays notification tones: the bundled ones, and the account's saved sounds once downloaded.
public final class TonePlayer {
    private var player: SoundPlayer?
    private var wanted = ""
    /// Told what is played (the demo and the tests).
    public var onPlay: ((String) -> Void)?
    public init() {}

    static func bundled(_ name: String, _ ext: String = "m4a") -> URL? { Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Mac/Sounds") }

    /// `cloud`: the saved sound's TDLib file, by id.
    public func play(_ id: String, client: TDClient, cloud: @escaping (Int64) async -> TDObject?) {
        stop()
        wanted = id
        if let file = NotificationTone.file(id) { start(id, Self.bundled(file)?.path); return }
        guard id.hasPrefix("cloud."), let sound = Int64(id.dropFirst(6)) else { return }
        Task { @MainActor [weak self] in
            guard let file = await cloud(sound) else { return }
            var path = file.object("local")?.bool("is_downloading_completed") == true ? file.object("local")?.string("path") : nil
            if path == nil, let fileId = file.int("id") {
                let request = TDObject("downloadFile", ["file_id": fileId, "priority": 32, "offset": 0, "limit": 0, "synchronous": true])
                path = (try? await client.request(request))?.object("local")?.string("path")
            }
            if self?.wanted == id { self?.start(id, path) }
        }
    }

    /// The sound of a sent message (the Mac's `sent`).
    public func playSent() { start("sent", Self.bundled("sent", "mp3")?.path) }

    /// The sound of a quiz answered right.
    public func playConfetti() { start("confetti", Self.bundled("confetti", "mp3")?.path) }

    public func stop() {
        player?.pause()
        player = nil
        wanted = ""
    }

    private func start(_ id: String, _ path: String?) {
        guard let path, !path.isEmpty else { return }
        onPlay?(id)
        player = SoundPlayer(path: path)
        player?.play()
    }
}

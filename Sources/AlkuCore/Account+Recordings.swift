import Foundation
import TDClient

/// What a recorded message is sent as.
extension Account {
    /// A voice message: Opus in OGG with its 5-bit waveform. `once`: played one time (private chats only).
    public static func voiceContent(path: String, duration: Double, waveform: Data, once: Bool = false) -> [String: Any] {
        var content: [String: Any] = [
            "@type": "inputMessageVoiceNote",
            "voice_note": ["@type": "inputVoiceNote", "voice_note": ["@type": "inputFileLocal", "path": path], "duration": max(1, Int(duration.rounded())),
                           "waveform": waveform.base64EncodedString()] as [String: Any],
        ]
        if once { content["self_destruct_type"] = ["@type": "messageSelfDestructTypeImmediately"] }
        return content
    }

    /// A round video message, `side` pixels wide and high.
    public static func videoNoteContent(path: String, duration: Double, side: Int, thumbnail: (path: String, side: Int)?, once: Bool = false) -> [String: Any] {
        var note: [String: Any] = ["@type": "inputVideoNote", "video_note": ["@type": "inputFileLocal", "path": path], "duration": max(1, min(60, Int(duration.rounded()))),
                                   "length": side]
        if let thumbnail {
            note["thumbnail"] = ["@type": "inputThumbnail", "thumbnail": ["@type": "inputFileLocal", "path": thumbnail.path], "width": thumbnail.side,
                                 "height": thumbnail.side] as [String: Any]
        }
        var content: [String: Any] = ["@type": "inputMessageVideoNote", "video_note": note]
        if once { content["self_destruct_type"] = ["@type": "messageSelfDestructTypeImmediately"] }
        return content
    }
}

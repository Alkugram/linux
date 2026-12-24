import Foundation
import TDClient

/// What the composer's buttons send: a sticker or GIF from the emoji panel, files from the attach menu or a drop.
/// These build the InputMessageContent; `Account.send(content:to:options:)` sends it (TDLib uploads local files itself).
/// TDLib nests the file: inputMessagePhoto ▸ inputPhoto ▸ InputFile, and so on; a bare InputFile there is refused.
extension Account {
    /// A sticker already on the server (TDLib's `sticker`), as StickersPanel sends it.
    public static func stickerContent(_ sticker: TDObject) -> [String: Any] {
        [
            "@type": "inputMessageSticker",
            "sticker": [
                "@type": "inputSticker", "sticker": ["@type": "inputFileId", "id": sticker.object("sticker")?.int("id") ?? 0] as [String: Any],
                "width": sticker.int("width") ?? 512, "height": sticker.int("height") ?? 512,
            ] as [String: Any],
            "emoji": sticker.string("emoji") ?? "",
        ]
    }

    /// A saved GIF (TDLib's `animation`).
    public static func animationContent(_ animation: TDObject) -> [String: Any] {
        [
            "@type": "inputMessageAnimation",
            "animation": [
                "@type": "inputAnimation", "animation": ["@type": "inputFileId", "id": animation.object("animation")?.int("id") ?? 0] as [String: Any],
                "duration": animation.int("duration") ?? 0, "width": animation.int("width") ?? 0, "height": animation.int("height") ?? 0,
            ] as [String: Any],
        ]
    }

    public static let photoExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "heic", "bmp"]
    public static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "webm", "mkv", "avi"]
    /// FeatureFilePanelsHooks.mediaExts, the files the Mac offers to send "in a quick way".
    public static let mediaExtensions: Set<String> = photoExtensions.union(videoExtensions).union(["gif", "tiff"])

    /// A local file: compressed as a photo or video when `asMedia` and its extension is one, else a document.
    public static func fileContent(path: String, asMedia: Bool) -> [String: Any] {
        let file: [String: Any] = ["@type": "inputFileLocal", "path": path]
        let ext = (path as NSString).pathExtension.lowercased()
        func content(_ type: String, _ field: String, _ extra: [String: Any] = [:]) -> [String: Any] {
            let input: [String: Any] = ["@type": "input" + type, field: file]
            return ["@type": "inputMessage" + type, field: input.merging(extra) { $1 }]
        }
        if asMedia, photoExtensions.contains(ext) { return content("Photo", "photo") }
        if asMedia, videoExtensions.contains(ext) { return content("Video", "video", ["supports_streaming": true]) }
        if asMedia, ext == "gif" { return content("Animation", "animation") }
        return content("Document", "document")
    }
}

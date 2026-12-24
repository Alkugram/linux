import Foundation
import TDClient

extension Demo {
    /// Demo messages for the visual media rows, in the Linux Porting group (3001); ids from 20_000: a webp sticker each
    /// way, a video, a GIF and a round video. Their pictures are invented ("demo:…" paths that MediaVisual draws),
    /// except the sticker, a real 160-pixel lossy webp with alpha written to the temporary folder.
    static func visualMessages(now t: Int) -> [TDObject] {
        var result: [TDObject] = []
        var next: Int64 = 20_000
        func file(_ id: Int64, _ path: String) -> [String: Any] {
            ["@type": "file", "id": id, "local": ["@type": "localFile", "is_downloading_completed": true, "path": path]]
        }
        func thumbnail(_ id: Int64, _ kind: String, _ width: Int, _ height: Int) -> [String: Any] {
            ["@type": "thumbnail", "format": ["@type": "thumbnailFormatJpeg"], "width": width, "height": height, "file": file(id, "demo:" + kind)]
        }
        func message(_ content: [String: Any], ago: Int, from sender: Int64? = nil, outgoing: Bool = false) {
            next += 1
            result.append(TDObject([
                "@type": "message", "id": next, "chat_id": Int64(3001), "date": t - ago, "is_outgoing": outgoing,
                "sender_id": ["@type": "messageSenderUser", "user_id": outgoing ? 1000 : (sender ?? 2002)],
                "content": content, "edit_date": 0,
            ]))
        }
        func sticker(_ id: Int64) -> [String: Any] {
            ["@type": "messageSticker", "is_premium": false, "sticker": [
                "@type": "sticker", "id": id, "set_id": 9001, "width": 512, "height": 512, "emoji": "😊",
                "format": ["@type": "stickerFormatWebp"], "full_type": ["@type": "stickerFullTypeRegular"],
                "sticker": file(id, stickerPath),
            ] as [String: Any]]
        }
        message(sticker(21_001), ago: 280, from: 2006)
        message(["@type": "messageVideo", "caption": ["@type": "formattedText", "text": "The Linux build, recorded on Ubuntu 24.04"], "video": [
            "@type": "video", "duration": 47, "width": 1280, "height": 720, "file_name": "build.mp4", "mime_type": "video/mp4",
            "supports_streaming": true, "thumbnail": thumbnail(21_002, "video", 320, 180),
            "video": ["@type": "file", "id": 21_102, "size": 8_400_000],
        ] as [String: Any]], ago: 240, outgoing: true)
        let gifCaption: [String: Any] = ["@type": "formattedText", "text": "When the build passes on the first try 🎉", "entities": [
            ["@type": "textEntity", "offset": 29, "length": 9, "type": ["@type": "textEntityTypeBold"]],
        ]]
        message(["@type": "messageAnimation", "caption": gifCaption, "animation": [
            "@type": "animation", "duration": 3, "width": 480, "height": 270, "file_name": "party.mp4", "mime_type": "video/mp4",
            "thumbnail": thumbnail(21_003, "gif", 320, 180),
            "animation": ["@type": "file", "id": 21_103, "size": 420_000],
        ] as [String: Any]], ago: 200, from: 2002)
        message(["@type": "messageVideoNote", "is_viewed": true, "video_note": [
            "@type": "videoNote", "duration": 14, "length": 384, "thumbnail": thumbnail(21_004, "round", 240, 240),
            "video": ["@type": "file", "id": 21_104, "size": 900_000],
        ] as [String: Any]], ago: 150, from: 2002)
        message(sticker(21_005), ago: 90, outgoing: true)
        if let video = DemoVideos.message(now: t) { result.append(video); result += DemoVideos.links(now: t) }
        // With invented clips to play (scripts/linux/demo-media.py), an animated sticker too.
        if ChatHistoryLibrary.demoClip("sticker.tgs") != nil {
            message(["@type": "messageSticker", "is_premium": false, "sticker": [
                "@type": "sticker", "id": 21_006, "set_id": 9001, "width": 512, "height": 512, "emoji": "🟧",
                "format": ["@type": "stickerFormatTgs"], "full_type": ["@type": "stickerFullTypeRegular"],
                "sticker": ["@type": "file", "id": 21_006, "size": 2_000],
            ] as [String: Any]], ago: 60, from: 2006)
        }
        return result
    }

    /// The demo sticker, written once to the temporary folder.
    static let stickerPath: String = {
        let path = NSTemporaryDirectory() + "alkugram-demo-sticker.webp"
        if let data = Data(base64Encoded: stickerWebP.joined()) { try? data.write(to: URL(fileURLWithPath: path)) }
        return path
    }()

    /// A smiling face on a white sticker outline, 160 × 160, lossy webp with alpha.
    static let stickerWebP: [String] = [
        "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",
        "TkZ/xD3H/iHUSIgMl///2ggAABQ/+XTgAAA=",
    ]
}

import Foundation
import TDClient

extension Demo {
    /// Demo messages for the files media rows, in the Linux Porting group (3001); ids from 30_000: voice messages,
    /// music and documents, incoming and outgoing.
    static func filesMessages(now t: Int) -> [TDObject] {
        let chat: Int64 = 3001
        var result: [TDObject] = []
        var next: Int64 = 30_000
        func file(_ id: Int64, size: Int, local: Bool) -> [String: Any] {
            ["@type": "file", "id": id, "size": size, "expected_size": size,
             "local": ["@type": "localFile", "is_downloading_completed": local, "path": local ? "/tmp/demo" : ""]]
        }
        func message(_ content: [String: Any], ago: Int, from sender: Int64? = nil, reply: Int64? = nil) {
            next += 1
            let outgoing = sender == nil
            result.append(TDObject([
                "@type": "message", "id": next, "chat_id": chat, "date": t - ago, "is_outgoing": outgoing,
                "sender_id": ["@type": "messageSenderUser", "user_id": sender ?? 1000],
                "content": content, "edit_date": 0,
            ].merging(reply.map { ["reply_to": ["@type": "messageReplyToMessage", "chat_id": chat, "message_id": $0] as [String: Any]] } ?? [:]) { $1 }))
        }
        func caption(_ text: String) -> [String: Any] { ["@type": "formattedText", "text": text] }
        func voice(_ duration: Int, seed: Int, listened: Bool, size: Int) -> [String: Any] {
            ["@type": "messageVoiceNote", "caption": caption(""), "is_listened": listened,
             "voice_note": ["@type": "voiceNote", "duration": duration, "mime_type": "audio/ogg", "waveform": waveform(seed: seed),
                            "voice": file(31_000 + next, size: size, local: false)]]
        }
        func audio(_ title: String, _ performer: String, _ duration: Int, size: Int) -> [String: Any] {
            ["@type": "messageAudio", "caption": caption(""),
             "audio": ["@type": "audio", "duration": duration, "title": title, "performer": performer, "file_name": title + ".mp3",
                       "mime_type": "audio/mpeg", "audio": file(31_000 + next, size: size, local: false)]]
        }
        func document(_ name: String, size: Int, local: Bool, text: String = "", thumbnail: Bool = false) -> [String: Any] {
            var document: [String: Any] = ["@type": "document", "file_name": name, "mime_type": "application/octet-stream",
                                           "document": file(31_000 + next, size: size, local: local)]
            if thumbnail {
                document["thumbnail"] = ["@type": "thumbnail", "width": 140, "height": 140,
                                         "format": ["@type": "thumbnailFormatJpeg"],
                                         "file": ["@type": "file", "id": 32_000 + next, "size": 4_000,
                                                  "local": ["@type": "localFile", "is_downloading_completed": true, "path": "demo"]]]
            }
            return ["@type": "messageDocument", "caption": caption(text), "document": document]
        }

        message(voice(14, seed: 1, listened: false, size: 23_000), ago: 260, from: 2002)
        message(voice(42, seed: 2, listened: true, size: 68_000), ago: 250, reply: 30_001)
        message(audio("Northern Lights", "Aurora Ensemble", 225, size: 5_400_000), ago: 220, from: 2006)
        message(audio("Night Drive", "Synthwave Club", 198, size: 4_700_000), ago: 210)
        message(document("linux-port-plan.pdf", size: 2_516_582, local: false), ago: 180, from: 2002, reply: 30_002)
        message(document("gtk4-under-xvfb.png", size: 860_160, local: false, text: "The window under Xvfb, at 2x", thumbnail: true), ago: 170, from: 2002)
        message(document("AlkuGram-0.1-x86_64.AppImage", size: 91_540_275, local: true), ago: 150)
        return result
    }

    /// A voice waveform as TDLib sends it: 63 samples of 5 bits, packed little-endian, base64 in JSON.
    static func waveform(seed: Int) -> String {
        let count = 63
        var bytes = [UInt8](repeating: 0, count: (count * 5 + 7) / 8)
        for index in 0..<count {
            let x = Double(index) / Double(count)
            let envelope = sin(x * .pi) * 0.8 + 0.2
            let wobble = abs(sin(Double(index * (seed + 2)) * 0.9 + Double(seed))) * 0.7 + 0.3
            let value = UInt16(max(0, min(31, (envelope * wobble * 31).rounded())))
            let bit = index * 5, byte = bit / 8, shift = bit % 8
            bytes[byte] |= UInt8(truncatingIfNeeded: value << shift)
            if shift > 3 { bytes[byte + 1] |= UInt8(value >> (8 - shift)) }
        }
        return Data(bytes).base64EncodedString()
    }
}

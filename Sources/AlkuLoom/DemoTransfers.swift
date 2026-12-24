import AlkuCore
import Foundation
import TDClient

extension DemoServer {
    /// Demo mode's downloads: a file arrives in ten steps over three seconds, as TDLib would report it, and ends as a
    /// small text file with the document's name in the temporary folder.
    public func installFiles() {
        var stopped: Set<Int64> = []
        server.on("downloadFile") { [weak self] request in
            guard let self, let id = request.int("file_id") else { return TDObject("ok") }
            stopped.remove(id)
            let message = self.messages.first { $0.file?.int("id") == id }
            let size = message?.file?.int("size") ?? 1_000_000
            func file(_ step: Int) -> TDObject {
                var path = ""
                if step == 10 {
                    let folder = NSTemporaryDirectory() + "alkugram-demo-files"
                    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                    path = folder + "/" + (message?.fileName ?? "file.txt")
                    try? "A file of AlkuGram's demo mode.\n".write(toFile: path, atomically: true, encoding: .utf8)
                }
                return TDObject("file", ["id": id, "size": size, "expected_size": size,
                                         "local": ["@type": "localFile", "path": path, "is_downloading_active": step < 10, "is_downloading_completed": step == 10,
                                                   "downloaded_size": size * Int64(step) / 10] as [String: Any],
                                         "remote": ["@type": "remoteFile"] as [String: Any]])
            }
            for step in 1...10 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(step) * 0.3) { [weak self] in
                    guard !stopped.contains(id) else { return }
                    self?.server.push(TDObject("updateFile", ["file": file(step).fields]))
                }
            }
            return file(0)
        }
        server.on("cancelDownloadFile") { [weak self] request in
            guard let self, let id = request.int("file_id") else { return TDObject("ok") }
            stopped.insert(id)
            let size = self.messages.first { $0.file?.int("id") == id }?.file?.int("size") ?? 0
            self.server.push(TDObject("updateFile", ["file": ["@type": "file", "id": id, "size": size, "local": ["@type": "localFile", "path": ""] as [String: Any]] as [String: Any]]))
            return TDObject("ok")
        }
    }

    var messages: [HistoryMessage] { attached?.history.chats.values.flatMap { $0 } ?? [] }
}

extension Demo {
    /// `--media-states`: photos, videos, a GIF and a round video that wait, load and are being sent, in the Linux Porting group.
    @MainActor public static func mediaStates(_ account: Account) {
        let now = Int(Date().timeIntervalSince1970)
        var id: Int64 = 21_900
        func file(_ size: Int, loaded: Int? = nil, sent: Int? = nil, path: String = "") -> [String: Any] {
            id += 1
            return ["@type": "file", "id": id + 5_000, "size": size, "expected_size": size,
                    "local": ["@type": "localFile", "path": path, "is_downloading_active": loaded != nil, "is_downloading_completed": !path.isEmpty, "downloaded_size": loaded ?? 0] as [String: Any],
                    "remote": ["@type": "remoteFile", "is_uploading_active": sent != nil, "uploaded_size": sent ?? 0] as [String: Any]]
        }
        func thumbnail(_ kind: String) -> [String: Any] {
            ["@type": "thumbnail", "format": ["@type": "thumbnailFormatJpeg"], "width": 320, "height": 180, "file": file(100, path: "demo:" + kind)]
        }
        func video(_ file: [String: Any], streams: Bool, width: Int = 1280) -> [String: Any] {
            ["@type": "messageVideo", "caption": ["@type": "formattedText", "text": ""] as [String: Any], "video": [
                "@type": "video", "duration": 83, "width": width, "height": 720, "file_name": "clip.mp4", "mime_type": "video/mp4", "supports_streaming": streams,
                "thumbnail": thumbnail("video"), "video": file] as [String: Any]]
        }
        func photo(_ file: [String: Any]) -> [String: Any] {
            ["@type": "messagePhoto", "caption": ["@type": "formattedText", "text": ""] as [String: Any], "photo": ["@type": "photo", "sizes": [
                ["@type": "photoSize", "type": "x", "width": 800, "height": 600, "photo": file] as [String: Any]]] as [String: Any]]
        }
        func add(_ message: Int64, _ content: [String: Any], pending: Bool = false, outgoing: Bool = false, album: Int64 = 0, once: Bool = false) {
            var fields: [String: Any] = ["@type": "message", "id": message, "chat_id": Int64(3001), "date": now - 30, "is_outgoing": outgoing || pending, "media_album_id": album,
                                         "sender_id": ["@type": "messageSenderUser", "user_id": outgoing || pending ? 1000 : 2002] as [String: Any], "content": content, "edit_date": 0]
            if pending { fields["sending_state"] = ["@type": "messageSendingStatePending"] as [String: Any] }
            if once { fields["self_destruct_type"] = ["@type": "messageSelfDestructTypeImmediately"] as [String: Any] }
            account.history.insert([TDObject(fields)])
        }
        let mb = 1 << 20
        add(50_901, video(file(24 * mb), streams: true))
        add(50_902, video(file(24 * mb, loaded: 7 * mb), streams: true))
        add(50_903, video(file(24 * mb), streams: false))
        add(50_904, video(file(24 * mb, loaded: 15 * mb), streams: false))
        add(50_905, video(file(24 * mb, sent: 9 * mb), streams: true), pending: true)
        add(50_906, photo(file(2 * mb, sent: mb, path: "demo:photo")), pending: true)
        add(50_907, video(file(24 * mb), streams: true), album: 77)
        add(50_908, video(file(24 * mb, loaded: 15 * mb), streams: true), album: 77)
        add(50_909, photo(file(2 * mb, loaded: mb)), album: 77)
        for (message, content) in [(50_912, ["@type": "messageVoiceNote", "voice_note": ["@type": "voiceNote", "duration": 9, "waveform": "", "voice": file(9_000, path: "demo:voice")] as [String: Any]] as [String: Any]),
                                   (50_913, ["@type": "messageVideoNote", "is_viewed": false, "video_note": ["@type": "videoNote", "duration": 14, "length": 384, "thumbnail": thumbnail("round"),
                                                                                                           "video": file(9_000, path: "demo:round")] as [String: Any]] as [String: Any])] {
            add(Int64(message), content, once: true)
        }
        add(50_914, ["@type": "messageAudio", "audio": ["@type": "audio", "title": "On its way", "performer": "Demo", "duration": 200, "audio": file(4 * mb, sent: mb)] as [String: Any]], pending: true)
        add(50_915, ["@type": "messageVoiceNote", "voice_note": ["@type": "voiceNote", "duration": 9, "waveform": "", "voice": file(9_000, sent: 3_000)] as [String: Any]], pending: true)
        // Round videos of one's own and with their text open.
        for (message, outgoing, text) in [(50_916, true, ""), (50_917, false, "The words of a round video stand beside it"), (50_918, true, "The words of a round video stand beside it")] {
            var note: [String: Any] = ["@type": "videoNote", "duration": 14, "length": 384, "thumbnail": thumbnail("round"), "video": file(9_000, path: "demo:round")]
            if !text.isEmpty { note["speech_recognition_result"] = ["@type": "speechRecognitionResultText", "text": text] as [String: Any] }
            add(Int64(message), ["@type": "messageVideoNote", "is_viewed": true, "video_note": note], outgoing: outgoing)
        }
        for (message, own) in [(50_910, file(3 * mb)), (50_911, file(3 * mb, loaded: mb))] {
            add(Int64(message), ["@type": "messageVideoNote", "is_viewed": false, "video_note": ["@type": "videoNote", "duration": 14, "length": 384, "thumbnail": thumbnail("round"), "video": own] as [String: Any]])
        }
    }
}

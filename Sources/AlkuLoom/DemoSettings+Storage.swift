import AlkuCore
import Foundation
import TDClient

extension DemoSettings {
    func installStorage() {
        // Megabytes by chat and file type.
        var cache: [Int64: [String: Int64]] = [
            2001: ["Photo": 182, "Video": 640, "VoiceNote": 12, "Document": 96], 3001: ["Photo": 96, "Video": 210, "Audio": 74, "Sticker": 9],
            2002: ["Photo": 21, "Document": 340], 4001: ["Photo": 58, "Video": 122], 0: ["ProfilePhoto": 31, "Sticker": 64, "Thumbnail": 18, "PhotoStory": 24],
        ]
        func statistics() -> TDObject {
            let chats = cache.keys.sorted().map { id -> [String: Any] in
                let types = cache[id]!.sorted { $0.key < $1.key }.map { ["@type": "storageStatisticsByFileType", "file_type": ["@type": "fileType" + $0.key], "size": $0.value * 1_000_000, "count": 3] as [String: Any] }
                return ["@type": "storageStatisticsByChat", "chat_id": id, "size": cache[id]!.values.reduce(0, +) * 1_000_000, "count": 9, "by_file_type": types]
            }
            return TDObject("storageStatistics", ["size": cache.values.flatMap(\.values).reduce(0, +) * 1_000_000, "count": 40, "by_chat": chats])
        }
        server.on("getStorageStatistics") { _ in statistics() }
        server.on("getStorageStatisticsFast") { _ in
            TDObject("storageStatisticsFast", ["files_size": cache.values.flatMap(\.values).reduce(0, +) * 1_000_000, "file_count": 40, "database_size": 9_000_000, "language_pack_database_size": 0, "log_size": 0])
        }
        server.on("optimizeStorage") { request in
            guard request.int("size") == 0 else { return statistics() }
            let types = Set(request.objects("file_types").map { $0.type.replacingOccurrences(of: "fileType", with: "") })
            let chats = (request["chat_ids"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.int64Value }
            for id in cache.keys where chats.isEmpty || chats.contains(id) {
                cache[id] = cache[id]!.filter { !types.contains($0.key) }
                if cache[id]!.isEmpty { cache[id] = nil }
            }
            return statistics()
        }
        let me = 2002, t = Int(Date().timeIntervalSince1970)
        func file(_ id: Int, _ path: String, _ size: Int) -> [String: Any] {
            ["@type": "file", "id": id, "size": size, "local": ["@type": "localFile", "is_downloading_completed": true, "downloaded_size": size, "path": path] as [String: Any]]
        }
        func picture(_ id: Int, _ kind: String, _ size: Int) -> [String: Any] { ["@type": "photoSize", "type": "x", "width": 640, "height": 640, "photo": file(id, "demo:" + kind, size)] }
        func thumbnail(_ id: Int, _ kind: String) -> [String: Any] { ["@type": "thumbnail", "width": 320, "height": 320, "file": file(id, "demo:" + kind, 9000)] }
        var cached: [(filter: String, chat: Int, content: [String: Any])] = []
        for (n, kind) in ["round", "video", "gif", "round", "video", "gif"].enumerated() {
            let id = 88_100 + n, size = (n + 2) * 4_300_000
            let content: [String: Any] = kind == "round" ? ["@type": "messagePhoto", "photo": ["@type": "photo", "sizes": [picture(id, kind, size / 9)]] as [String: Any]]
                : kind == "video" ? ["@type": "messageVideo", "video": ["@type": "video", "duration": 40, "width": 640, "height": 640, "thumbnail": thumbnail(id + 50, kind), "video": file(id, "demo:" + kind, size * 7)] as [String: Any]]
                : ["@type": "messageAnimation", "animation": ["@type": "animation", "duration": 4, "width": 640, "height": 640, "thumbnail": thumbnail(id + 50, kind), "animation": file(id, "demo:" + kind, size / 3)] as [String: Any]]
            cached.append((kind == "gif" ? "Animation" : "PhotoAndVideo", [2001, 3001, 4001][n % 3], content))
        }
        for (n, name) in ["Release notes.pdf", "logs-2026-12.zip", "Contract.docx"].enumerated() {
            cached.append(("Document", 2002, ["@type": "messageDocument", "document": ["@type": "document", "file_name": name, "document": file(88_200 + n, "/tmp/" + name, 340_000_000 >> (n * 3))] as [String: Any]]))
        }
        for (n, title) in ["Morning Build", "Quiet Compiler"].enumerated() {
            cached.append(("Audio", 3001, ["@type": "messageAudio", "audio": ["@type": "audio", "title": title, "performer": "Demo Band", "duration": 180, "audio": file(88_300 + n, "/tmp/\(n).mp3", 37_000_000)] as [String: Any]]))
        }
        cached.append(("VoiceAndVideoNote", 2001, ["@type": "messageVoiceNote", "voice_note": ["@type": "voiceNote", "duration": 12, "voice": file(88_400, "/tmp/v.ogg", 6_000_000)] as [String: Any]]))
        func search(_ request: TDObject) -> [[String: Any]] {
            let filter = (request.object("filter")?.type ?? "").replacingOccurrences(of: "searchMessagesFilter", with: "")
            return cached.enumerated().filter { $1.filter == filter && (request.int("chat_id") ?? Int64($1.chat)) == Int64($1.chat) }.map { n, item in
                ["@type": "message", "id": 900_000 + n, "chat_id": item.chat, "date": t - n * 40_000, "sender_id": ["@type": "messageSenderUser", "user_id": me] as [String: Any], "content": item.content]
            }
        }
        server.on("searchMessages", when: { $0.object("filter") != nil && $0.object("filter")?.type != "searchMessagesFilterEmpty" }) { request in
            let found = search(request)
            return TDObject("foundMessages", ["total_count": found.count, "messages": found, "next_offset": ""])
        }
        server.on("deleteFile") { request in
            let id = Int(request.int("file_id") ?? 0)
            cached.removeAll { TDObject($0.content).description.contains("\(id)") }
            return TDObject("ok")
        }
        var network: [(String?, Int64, Int64)] = [("Photo", 48, 890), ("Video", 120, 3900), ("Document", 260, 410), ("VoiceNote", 6, 21), (nil, 14, 130)]
        var since: Int64 = 1_779_000_000
        server.on("getNetworkStatistics") { _ in
            TDObject("networkStatistics", ["since_date": since, "entries": network.map { type, sent, received -> [String: Any] in
                ["@type": "networkStatisticsEntryFile", "file_type": ["@type": "fileType" + (type ?? "None")], "network_type": ["@type": "networkTypeWiFi"],
                 "sent_bytes": sent * 1_000_000, "received_bytes": received * 1_000_000]
            }])
        }
        server.on("resetNetworkStatistics") { _ in
            network = []
            since = Int64(Date().timeIntervalSince1970)
            return TDObject("ok")
        }
    }
}

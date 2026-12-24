import AlkuCore
import Foundation
import TDClient

/// Demo mode's list of downloads, as TDLib keeps it.
extension DemoServer {
    /// Before `installFiles`: a file of the list moves with that one's `downloadFile`.
    public func installDownloads() {
        var list: [(id: Int64, message: TDObject, done: Bool, paused: Bool)] = []
        func record(_ entry: (id: Int64, message: TDObject, done: Bool, paused: Bool)) -> [String: Any] {
            ["@type": "fileDownload", "file_id": entry.id, "message": entry.message.fields, "add_date": 1, "complete_date": entry.done ? 2 : 0, "is_paused": entry.paused]
        }
        func tell(_ entry: (id: Int64, message: TDObject, done: Bool, paused: Bool)) {
            server.push(TDObject("updateFileDownload", ["file_id": entry.id, "complete_date": entry.done ? 2 : 0, "is_paused": entry.paused]))
        }
        func file(_ message: TDObject, done: Int64, active: Bool, path: String = "") -> [String: Any] {
            let known = message.object("content").flatMap(HistoryMessage.file)
            let size = known?.int("size") ?? 1_000_000
            return ["@type": "file", "id": known?.int("id") ?? 0, "size": size, "expected_size": size, "remote": ["@type": "remoteFile"] as [String: Any],
                    "local": ["@type": "localFile", "path": path, "is_downloading_active": active, "is_downloading_completed": !path.isEmpty, "downloaded_size": size * done / 10] as [String: Any]]
        }
        /// Tenths of the file, 0.3 s each, until it is paused or taken away.
        func run(_ id: Int64, from step: Int64) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, let index = list.firstIndex(where: { $0.id == id }), !list[index].paused, !list[index].done else { return }
                var path = ""
                if step == 10 {
                    let folder = NSTemporaryDirectory() + "alkugram-demo-files"
                    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                    path = folder + "/" + HistoryMessage(list[index].message).fileName
                    try? "A file of AlkuGram's demo mode.\n".write(toFile: path, atomically: true, encoding: .utf8)
                }
                self.server.push(TDObject("updateFile", ["file": file(list[index].message, done: step, active: step < 10, path: path)]))
                if step == 10 { list[index].done = true; tell(list[index]) } else { run(id, from: step + 1) }
            }
        }
        server.on("searchFileDownloads") { _ in TDObject("foundFileDownloads", ["files": list.map(record), "next_offset": ""]) }
        server.on("addFileToDownloads") { [weak self] request in
            guard let self, let id = request.int("file_id"), let chat = request.int("chat_id"), let message = request.int("message_id"),
                  let raw = self.demoMessages.first(where: { $0.int("chat_id") == chat && $0.int("id") == message }) else { return TDObject("error", ["code": 400, "message": "Message not found"]) }
            list.removeAll { $0.id == id }
            list.insert((id, raw, false, false), at: 0)
            self.server.push(TDObject("updateFileAddedToDownloads", ["file_download": record(list[0])]))
            run(id, from: 1)
            return TDObject(file(raw, done: 0, active: true))
        }
        server.on("toggleDownloadIsPaused") { [weak self] request in
            guard let self, let index = list.firstIndex(where: { $0.id == request.int("file_id") }) else { return TDObject("ok") }
            list[index].paused = request.bool("is_paused")
            tell(list[index])
            self.server.push(TDObject("updateFile", ["file": file(list[index].message, done: 4, active: !list[index].paused)]))
            if !list[index].paused { run(list[index].id, from: 5) }
            return TDObject("ok")
        }
        server.on("removeFileFromDownloads") { [weak self] request in
            guard let self, let id = request.int("file_id"), let index = list.firstIndex(where: { $0.id == id }) else { return TDObject("ok") }
            let entry = list.remove(at: index)
            if !entry.done || request.bool("delete_from_cache") { self.server.push(TDObject("updateFile", ["file": file(entry.message, done: 0, active: false)])) }
            self.server.push(TDObject("updateFileRemovedFromDownloads", ["file_id": id]))
            return TDObject("ok")
        }
        server.on("removeAllFilesFromDownloads") { [weak self] request in
            let gone = list.filter { request.bool("only_completed") ? $0.done : true }
            list.removeAll { entry in gone.contains { $0.id == entry.id } }
            for entry in gone { self?.server.push(TDObject("updateFileRemovedFromDownloads", ["file_id": entry.id])) }
            return TDObject("ok")
        }
    }

    /// One file that is here, one under way and one paused, for shots.
    public func fillDownloads() {
        let documents = demoMessages.filter { $0.object("content")?.type == "messageDocument" }
        for (index, message) in documents.prefix(4).enumerated() {
            guard let id = message.object("content").flatMap(HistoryMessage.file)?.int("id") else { continue }
            let wait = index < 2 ? 0.2 : 4.5
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                self?.attached?.files.download(id, message: (message.int("chat_id") ?? 0, message.int("id") ?? 0))
            }
            if index == 2 {
                DispatchQueue.main.asyncAfter(deadline: .now() + wait + 0.8) { [weak self] in
                    self?.attached?.client.send(TDObject("toggleDownloadIsPaused", ["file_id": id, "is_paused": true])) { _ in }
                }
            }
        }
    }

    var demoMessages: [TDObject] { Demo.filesMessages(now: Int(Date().timeIntervalSince1970)) }
}

import AlkuCore
import CAlkuMedia
import Foundation
import LoomUI
import LoomUICore
import TDClient

/// Pictures of maps, drawn by Telegram (getMapThumbnailFile): zoom 13 to 20, at most 1024 points a side. The place is
/// in the middle and has no pin.
public final class MapPictures {
    let account: Account
    private var cache: [String: LoomCGImage] = [:]
    private var order: [String] = []
    /// Asked for already: the callers waiting for the answer.
    private var waiting: [String: [(LoomCGImage?) -> Void]] = [:]

    public init(account: Account) { self.account = account }

    /// The picture of width × height points; nil when it cannot be had.
    public func get(latitude: Double, longitude: Double, zoom: Int, width: Int, height: Int, scale: Int = 2, chat: Int64 = 0, done: @escaping (LoomCGImage?) -> Void) {
        let request = TDObject("getMapThumbnailFile", [
            "location": ["@type": "location", "latitude": latitude, "longitude": longitude], "zoom": min(20, max(13, zoom)),
            "width": min(1024, max(16, width)), "height": min(1024, max(16, height)), "scale": min(3, max(1, scale)), "chat_id": chat,
        ])
        let key = String(format: "%.6f,%.6f,%d,%dx%d@%d", latitude, longitude, zoom, width, height, scale)
        if let image = cache[key] { done(image); return }
        if waiting[key] != nil { waiting[key]?.append(done); return }
        waiting[key] = [done]
        account.client.send(request) { [weak self] file in
            guard let self, file.type == "file" else { self?.finish(key, nil); return }
            if let path = Self.path(file) { self.load(key, path); return }
            self.account.client.send(TDObject("downloadFile", ["file_id": file.int("id") ?? 0, "priority": 32, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
                if let path = Self.path(file) { self?.load(key, path) } else { self?.finish(key, nil) }
            }
        }
    }

    private static func path(_ file: TDObject) -> String? {
        guard let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), !path.isEmpty else { return nil }
        return path
    }

    private func load(_ key: String, _ path: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let image = Self.image(at: path)
            DispatchQueue.main.async { [weak self] in self?.finish(key, image) }
        }
    }

    public static func image(at path: String) -> LoomCGImage? {
        var w: Int32 = 0, h: Int32 = 0, turned: Int32 = 0
        guard let data = am_picture(path, 3072, &w, &h, &turned) else { return nil }
        defer { am_free(data) }
        return LoomCGImage.bgra(Array(UnsafeBufferPointer(start: data, count: Int(w) * Int(h) * 4)), width: Int(w), height: Int(h))
    }

    private func finish(_ key: String, _ image: LoomCGImage?) {
        if let image {
            cache[key] = image
            order.append(key)
            // About 64 megabytes.
            while order.count > 1, order.reduce(0, { $0 + (cache[$1].map { $0.width * $0.height * 4 } ?? 0) }) > 64 << 20 { cache[order.removeFirst()] = nil }
        }
        for done in waiting.removeValue(forKey: key) ?? [] { done(image) }
        LoomTransaction.flush()
    }
}

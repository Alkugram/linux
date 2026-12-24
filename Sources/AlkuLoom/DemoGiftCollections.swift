import Foundation
import TDClient

/// Demo mode's collections of gifts: they can be made, renamed, filled, ordered and deleted.
final class DemoGiftCollections {
    private var list: [(id: Int, name: String, gifts: [String])] = [(1, "Shuttles", ["gift0", "gift2", "gift8"]), (2, "From friends", ["gift2", "gift3"])]
    private var last = 2

    init(_ server: FakeTDServer) {
        server.on("getGiftCollections") { [self] _ in TDObject("giftCollections", ["collections": list.indices.map { record($0).fields }]) }
        server.on("createGiftCollection") { [self] request in
            guard let name = request.string("name"), (1...12).contains(name.count) else { return TDObject("error", ["code": 400, "message": "Collection name is invalid"]) }
            last += 1
            list.append((last, name, ids(request)))
            return record(list.count - 1)
        }
        func change(_ type: String, _ body: @escaping (inout (id: Int, name: String, gifts: [String]), TDObject) -> Void) {
            server.on(type) { [self] request in
                guard let at = list.firstIndex(where: { $0.id == Int(request.int("collection_id") ?? 0) }) else { return TDObject("error", ["code": 400, "message": "Collection not found"]) }
                body(&list[at], request)
                return record(at)
            }
        }
        change("setGiftCollectionName") { $0.name = $1.string("name") ?? "" }
        change("addGiftCollectionGifts") { [self] shelf, request in shelf.gifts = ids(request) + shelf.gifts.filter { !ids(request).contains($0) } }
        change("removeGiftCollectionGifts") { [self] shelf, request in shelf.gifts.removeAll { ids(request).contains($0) } }
        change("reorderGiftCollectionGifts") { [self] shelf, request in shelf.gifts = ids(request) + shelf.gifts.filter { !ids(request).contains($0) } }
        server.on("deleteGiftCollection") { [self] request in list.removeAll { $0.id == Int(request.int("collection_id") ?? 0) }; return TDObject("ok") }
        server.on("reorderGiftCollections") { [self] request in
            let order = ((request["collection_ids"] as? [Any]) ?? []).compactMap { ($0 as? NSNumber)?.intValue }
            list.sort { (order.firstIndex(of: $0.id) ?? .max) < (order.firstIndex(of: $1.id) ?? .max) }
            return TDObject("ok")
        }
    }

    private func ids(_ request: TDObject) -> [String] { (request["received_gift_ids"] as? [String]) ?? [] }
    private func record(_ at: Int) -> TDObject {
        var fields: [String: Any] = ["id": list[at].id, "name": list[at].name, "gift_count": list[at].gifts.count]
        if !list[at].gifts.isEmpty, let icon = DemoStickers.sample(list[at].id + 3) { fields["icon"] = icon }
        return TDObject("giftCollection", fields)
    }

    /// The gifts of a collection (0: all), each with the collections it is in.
    func gifts(_ all: [[String: Any]], in collection: Int) -> [[String: Any]] {
        let marked = all.map { gift in gift.merging(["collection_ids": list.filter { $0.gifts.contains(gift["received_gift_id"] as? String ?? "") }.map(\.id)]) { $1 } }
        guard collection != 0 else { return marked }
        return (list.first { $0.id == collection }?.gifts ?? []).compactMap { id in marked.first { $0["received_gift_id"] as? String == id } }
    }
}

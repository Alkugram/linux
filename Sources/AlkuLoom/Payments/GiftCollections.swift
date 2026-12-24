import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Collections of the profile's gifts: made, renamed, filled, put in order and deleted. None of it costs anything.
extension ProfileGifts {
    func limit(_ option: String, _ usual: Int) -> Int { stars.account.store.options[option].flatMap { TDObject(["v": $0]).int("v") }.map(Int.init) ?? usual }

    /// The public name of the profile's owner, for the links of its collections.
    var address: String? {
        guard let peer else { return nil }
        let store = stars.account.store, owner = store.users[peer]?.raw ?? ChatRights(peer, store).flatMap { store.supergroups[$0.groupId] }
        return (owner?.object("usernames")?["active_usernames"] as? [String])?.first
    }

    func installCollections(_ libraries: LoomLibraries) {
        func action(_ name: String, _ body: @escaping (ProfileGifts, StarActions, Int64, [Value]) -> Void) {
            stars.action(libraries, "peerMediaGifts." + name) { [weak self] library, args, _ in
                library.act { [weak self] actions in
                    guard let self, self.manages, let owner = self.peer else { return }
                    body(self, actions, owner, args)
                }
            }
        }
        func id(_ args: [Value]) -> Int64 { StarsLibrary.id(args.first) ?? 0 }
        action("createCollection") { me, actions, owner, args in
            let gift = me.gift(args.first)?.string("received_gift_id")
            actions.askName(nil) { [weak me] name in
                actions.change("collection:new", TDObject("createGiftCollection", ["owner_id": Account.sender(owner), "name": name, "received_gift_ids": gift.map { [$0] } ?? []])) { made in
                    guard let me, me.peer == owner else { return }
                    me.collections.append(made)
                    me.register(made)
                    me.reload(select: made.int("id") ?? 0)
                }
            }
        }
        action("renameCollection") { me, actions, owner, args in
            let id = id(args)
            guard let old = me.collection(id)?.string("name") else { return }
            actions.askName(old) { [weak me] name in
                guard name != old else { return }
                actions.change("collection:\(id)", TDObject("setGiftCollectionName", ["owner_id": Account.sender(owner), "collection_id": id, "name": name])) { me?.put($0, of: owner) }
            }
        }
        // The document asked already.
        action("deleteCollection") { me, actions, owner, args in
            let id = id(args)
            guard me.collection(id) != nil else { return }
            actions.change("collection:\(id)", TDObject("deleteGiftCollection", ["owner_id": Account.sender(owner), "collection_id": id])) { [weak me] _ in
                guard let me, me.peer == owner else { return }
                me.collections.removeAll { $0.int("id") == id }
                me.reload(select: me.selected == id ? 0 : me.selected)
            }
        }
        action("shareCollection") { me, _, _, args in
            if let address = me.address { me.stars.copy("https://t.me/\(address)/c/\(id(args))") }
        }
        action("toggleGiftInCollection") { me, actions, owner, args in
            let id = id(args)
            guard args.count > 1, let collection = me.collection(id), let gift = me.gift(args[1]), let key = gift.string("received_gift_id"), !key.isEmpty else { return }
            let isIn = Self.collections(of: gift).contains(id)
            actions.change("collection:\(id)", TDObject(isIn ? "removeGiftCollectionGifts" : "addGiftCollectionGifts", ["owner_id": Account.sender(owner), "collection_id": id, "received_gift_ids": [key]])) { [weak me] in
                me?.put($0, of: owner)
                me?.reload()
                actions.modals.toast(actions.strings.filled("PeerMedia.Gifts.Collection.Alert." + (isIn ? "Removed" : "Added"), collection.string("name") ?? ""))
            }
        }
        action("reorderCollections") { me, actions, owner, args in
            let order = (args.first?.asList ?? []).compactMap { StarsLibrary.id($0) }, before = me.collections
            guard order.count == before.count, Set(order) == Set(before.compactMap { $0.int("id") }), order != before.compactMap({ $0.int("id") }) else { return }
            me.collections = order.compactMap(me.collection)
            me.stars.setNeedsUpdate()
            actions.change("collection:order", TDObject("reorderGiftCollections", ["owner_id": Account.sender(owner), "collection_ids": order]), failed: { [weak me] in if me?.peer == owner { me?.collections = before; me?.stars.setNeedsUpdate() } })
        }
        action("openAddGifts") { me, actions, owner, args in
            let id = id(args)
            guard me.collection(id) != nil else { return }
            GiftPicker(stars: me.stars, owner: owner, collection: id, limit: me.limit("gift_collection_size_max", 500)).open { [weak me] added, removed in
                func send(_ type: String, _ gifts: [String], _ then: @escaping () -> Void) {
                    guard !gifts.isEmpty else { return then() }
                    actions.change("collection:\(id)", TDObject(type, ["owner_id": Account.sender(owner), "collection_id": id, "received_gift_ids": gifts])) { me?.put($0, of: owner); then() }
                }
                send("removeGiftCollectionGifts", removed) { send("addGiftCollectionGifts", added) { if me?.peer == owner { me?.reload() } } }
            }
        }
    }

    static func collections(of gift: TDObject) -> [Int64] { ((gift["collection_ids"] as? [Any]) ?? []).compactMap { ($0 as? NSNumber)?.int64Value } }
    func collection(_ id: Int64) -> TDObject? { collections.first { $0.int("id") == id } }

    /// A collection as the server has it now.
    private func put(_ collection: TDObject, of owner: Int64) {
        guard peer == owner, let at = collections.firstIndex(where: { $0.int("id") == collection.int("id") }) else { return }
        collections[at] = collection
        register(collection)
        stars.setNeedsUpdate()
    }
}

extension StarActions {
    /// The name of a collection (the Mac's alert with a field, drawn by the albums' document).
    func askName(_ old: String?, _ done: @escaping (String) -> Void) {
        let words = "PeerMedia.Gifts.Collection"
        modals.open("stories.media.albumname", title: strings(words + (old == nil ? ".New.Title" : ".Update.Title")),
                    state: ["renaming": .bool(old != nil), "words": .string(words), "name": .string(old ?? "")], width: 280, meta: ["height": .num(0)], implement: { libraries in
            libraries.implementAction("ui.shake") { _, call in call.reply() }
        }) { value in
            guard let name = value?.asString?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return }
            done(name)
        }
    }
}

/// Which gifts are in a collection (the Mac's stars.select_gifts.loom).
final class GiftPicker {
    private let stars: StarsLibrary, owner: Int64, collection: Int64, limit: Int
    private var gifts: [TDObject] = [], next: String? = ""
    private var ready = false, loading = false, byValue = false, round = 0
    private var filter = ["unlimited": true, "limitedNonUpgradable": true, "limitedUpgradable": true, "unique": true, "displayed": true, "hidden": true]

    init(stars: StarsLibrary, owner: Int64, collection: Int64, limit: Int) {
        self.stars = stars
        self.owner = owner
        self.collection = collection
        self.limit = limit
    }

    /// The window holds the picker while it is open.
    func open(_ done: @escaping (_ added: [String], _ removed: [String]) -> Void) {
        stars.open("stars.select_gifts", libraries: ["selectGifts"], implement: { [self] libraries in
            stars.source(libraries, "selectGifts.state") { _ in self.record() }
            stars.action(libraries, "selectGifts.loadMore") { _, _, _ in self.load() }
            stars.action(libraries, "selectGifts.sort") { _, args, _ in
                self.byValue = args.first?.asString == "value"
                self.reload()
            }
            stars.action(libraries, "selectGifts.setFilter") { _, args, _ in
                guard case let .record(chosen)? = args.first else { return }
                for name in self.filter.keys { self.filter[name] = chosen[name]?.isTruthy == true }
                self.reload()
            }
            stars.action(libraries, "selectGifts.apply") { _, args, _ in
                func keys(_ i: Int) -> [String] { args.indices.contains(i) ? (args[i].asList ?? []).compactMap(\.asString) : [] }
                done(keys(0), keys(1))
            }
        })
        load()
    }

    private func reload() { round += 1; gifts = []; next = ""; loading = false; load() }

    private func load() {
        guard !loading, let offset = next else { return }
        loading = true
        let round = round
        func on(_ name: String) -> Bool { filter[name] == true }
        stars.account.client.send(TDObject("getReceivedGifts", [
            "business_connection_id": "", "owner_id": Account.sender(owner), "collection_id": 0, "exclude_unsaved": !on("hidden"), "exclude_saved": !on("displayed"), "exclude_unlimited": !on("unlimited"),
            "exclude_upgradable": !on("limitedUpgradable"), "exclude_non_upgradable": !on("limitedNonUpgradable"), "exclude_upgraded": !on("unique"), "exclude_without_colors": false, "exclude_hosted": false,
            "sort_by_price": byValue, "offset": offset, "limit": 50,
        ])) { [weak self] result in
            guard let self, self.round == round else { return }
            self.loading = false
            self.ready = true
            self.next = result.type == "receivedGifts" ? result.string("next_offset").flatMap { $0.isEmpty ? nil : $0 } : nil
            self.gifts += result.objects("gifts").filter { $0.string("received_gift_id")?.isEmpty == false }
            self.stars.need(result.objects("gifts").compactMap { StarDeal.sender($0.object("sender_id")) })
            self.stars.setNeedsUpdate()
        }
    }

    private func record() -> Value {
        .record(["ready": .bool(ready), "collectionId": .int(Int(collection)), "sorting": .string(byValue ? "value" : "date"), "filter": .record(filter.mapValues { .bool($0) }), "limit": .int(limit),
                 "gifts": .list(gifts.map { stars.profileCard($0, key: $0.string("received_gift_id") ?? "", own: true, width: 106) })])
    }
}

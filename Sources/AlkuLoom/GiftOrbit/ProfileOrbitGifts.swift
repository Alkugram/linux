import AlkuCore
import Foundation
import TDClient

extension ProfileLibrary {
    /// Where the circling gifts' stickers come from.
    public func useStickers(of emoji: CustomEmoji) { stickerFile = { [weak emoji] in emoji?.path($0, then: $1) } }

    /// Which gifts circle: pinned and unique, without the one worn as status; a bot shows none.
    var orbitGifts: [TDObject] {
        guard kind != .bot, !(kind == .saved && current?.fromChat == true) else { return [] }
        let worn = (userId == nil ? chat?.raw : userRaw)?.object("emoji_status")?.object("type")?.int("upgraded_gift_id")
        return Array(pinnedGifts.filter { $0.object("gift")?.object("gift")?.int("id") != worn }.prefix(GiftOrbit.most))
    }

    /// The first page of gifts has the pinned ones in front.
    @MainActor func loadPinnedGifts(_ generation: Int) async {
        guard kind != .bot, !(kind == .saved && current?.fromChat == true), let peer = userId ?? mediaChatId, (fullInfo?.int("gift_count") ?? 0) > 0 else { return }
        let page = await ask("getReceivedGifts", [
            "business_connection_id": "", "owner_id": Account.sender(peer), "collection_id": 0, "exclude_unsaved": true, "exclude_saved": false, "exclude_unlimited": false, "exclude_upgradable": false,
            "exclude_non_upgradable": false, "exclude_upgraded": false, "exclude_without_colors": false, "exclude_hosted": false, "sort_by_price": false, "offset": "", "limit": 20,
        ])
        guard generation == self.generation else { return }
        tabGifts = (page?.objects("gifts") ?? []).prefix(3).compactMap { received in
            let sent = received.object("gift"), gift = sent?.object("gift")
            return sent?.type == "sentGiftUpgraded" ? gift?.object("model")?.object("sticker") : gift?.object("sticker")
        }
        pinnedGifts = (page?.objects("gifts") ?? []).filter { $0.bool("is_pinned") && $0.object("gift")?.type == "sentGiftUpgraded" }
        publish()
    }
}

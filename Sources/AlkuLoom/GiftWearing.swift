import Foundation
import LoomCore
import TDClient

/// Whether a collectible's window shows how one looks with it (the Mac's `previewWear`): the click on Wear only opens
/// that page, its own button puts the gift on.
final class GiftWearing {
    var isShown = false
}

extension StarsLibrary {
    func isWorn(_ gift: TDObject) -> Bool {
        account.store.users[account.store.myId ?? 0]?.raw.object("emoji_status")?.object("type")?.string("upgraded_gift_id") == gift.string("id")
    }

    /// Puts it on, or tells what that takes.
    func wear(_ held: HeldGift, _ wearing: GiftWearing) {
        act { actions in
            actions.wear(held) { [weak self] in
                wearing.isShown = false
                self?.setNeedsUpdate()
            }
        }
    }

    /// The window's state with the user in the header, the gift beside their name and what wearing it brings.
    func wearRecord(_ gift: TDObject, over state: Value) -> Value {
        guard case var .record(fields) = state, case var .record(header)? = fields["header"], let me = account.store.myId else { return state }
        let width = 340.0, name = name(me)
        let size = measure.shape("w", [TextPiece(name, .systemFont(ofSize: 18, weight: .medium), .black)], maxWidth: width - 40).size
        let height = 30 + 100 + 20 + Double(size.height).rounded(.up) + 5 + 20 + 10
        let more: [String: Value] = [
            "height": .double(height), "titleSpans": .list([.record(["text": .string(name), "size": .double(18), "weight": .string("medium"), "color": .string("white")])]), "titleWidth": .double(Double(size.width)),
            "titleHeight": .double(Double(size.height)), "infoText": .string(strings("Peer.Status.online", fallback: "online")), "infoSpans": .null, "hasInfoLink": .bool(false), "hasAuthorMenu": .bool(false), "hasOnSale": .bool(false),
            "onSaleCaption": .null, "stacksOnSaleAboveInfo": .bool(false), "giftMessage": .null, "giftMessageHeight": .double(0), "backdropKey": .string(art.backdrop(gift, .header, width: width, height: height, centerY: 96)),
            "avatarKey": .string(avatar(me, 100)), "wearTooltip": .string("\(gift.string("title") ?? "") #\(gift.int("number") ?? 0)"), "actions": .list([]), "menuItems": .list([]),
        ]
        for (key, value) in more { header[key] = value }
        let page: [String: Value] = ["mode": .string("previewWear"), "converted": .bool(false), "header": .record(header), "okText": .string(strings("Gift.Wear.Start", fallback: "Start Wearing"))]
        for (key, value) in page { fields[key] = value }
        return .record(fields)
    }
}

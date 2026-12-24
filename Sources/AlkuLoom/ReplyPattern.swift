import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUICore
import TDClient

/// The symbols behind a reply (ChatLoomDrawnReply): the emoji its author chose for the background of replies, or a
/// collectible's symbol with the collectible itself at the right.
extension ChatHistoryLibrary {
    /// replyPattern and replyGiftEmojiId: a user's or a chat's emoji ids; a collectible's colours bring both.
    func replyMarks(author: Int64) -> (pattern: Int64?, gift: Int64?) {
        guard let raw = account.store.users[author]?.raw ?? account.store.chats[author]?.raw else { return (nil, nil) }
        func id(_ object: TDObject, _ name: String) -> Int64? { object.int(name).flatMap { $0 == 0 ? nil : $0 } }
        if let gift = raw.object("upgraded_gift_colors") { return (id(gift, "symbol_custom_emoji_id"), id(gift, "model_custom_emoji_id")) }
        return (id(raw, "background_custom_emoji_id"), nil)
    }

    /// patternPlacements: eight symbols fading to the left, seven beside a collectible.
    static let patternSpots: [(x: CGFloat, y: CGFloat, size: CGFloat)] = [(176, 13, 38), (349, 36, 58), (132, 64, 46), (241, 64, 54), (68, 121, 44), (178, 122, 47), (315, 122, 47), (51, 45, 58)]
    static func replyPattern(_ name: String, width: CGFloat, hasGift: Bool) -> [Value] {
        let spots = hasGift ? Array(patternSpots.dropLast()) : patternSpots
        return spots.enumerated().map { index, spot in
            let side = spot.size / 3
            return .record(["id": .num(Double(index)), "name": .string(name), "opacity": .num(0.3 * (1 - spot.x / 400)),
                            "x": .num(width - spot.x / 3 - side / 2), "y": .num(spot.y / 3 - side / 2), "w": .num(side), "h": .num(side)])
        }
    }

    /// The image of an emoji's first frame in one colour once it is here ("media:look:mark:<colour>:<id>"); asks for it otherwise.
    func emojiMark(_ id: Int64, _ color: RGBA) -> String? {
        let name = "media:look:mark:\(color.hex):\(id)"
        if cardImages[name] != nil { return name }
        guard let emoji = customEmoji else { return nil }
        emoji.whenKnown(id) { [weak self, weak emoji] sticker in
            guard let self, let emoji, cardImages[name] == nil else { return }
            let file = sticker.object("sticker")
            func draw() {
                guard let path = emoji.path(file, then: draw), self.drawnMarks.insert(name).inserted else { return }
                let side = 24 * self.scale
                DispatchQueue.global(qos: .utility).async {
                    let pixels = GiftArt.frame(path, side)
                    DispatchQueue.main.async {
                        guard let pixels else { return }
                        cardImages[name] = LoomCGImage.bgra(StickerPixels.repaint(pixels, color), width: side, height: side)
                        self.setNeedsUpdate()
                    }
                }
            }
            draw()
        }
        return nil
    }
}

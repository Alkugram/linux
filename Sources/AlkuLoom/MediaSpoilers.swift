import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore
import TDClient

/// Covered pictures: spoilers, photos and videos that destroy themselves, and paid media that has not been bought.
extension ChatHistoryLibrary {
    enum Cover: Equatable {
        /// Blurred under moving dust until clicked.
        case spoiler
        /// Shown only when opened, once or for some seconds.
        case secret(Int)
        /// Paid, not bought.
        case locked
        /// From somebody who is no contact, under Lockdown Mode: nothing of it is read before a click and a yes.
        case stranger
    }

    func cover(_ message: HistoryMessage) -> Cover? {
        if message.isLocked { return .locked }
        let content = message.content
        if let time = message.selfDestruct { return .secret(time) }
        if content?.bool("is_secret") == true { return .secret(0) }
        if Lockdown.hidesMedia(message, account.store) { return .stranger }
        guard content?.bool("has_spoiler") == true, !revealedSpoilers.contains("\(message.chatId):\(message.id)") else { return nil }
        return .spoiler
    }

    /// The blurred picture over which dust, a flame or a price lies.
    func coverImage(_ message: HistoryMessage, _ cover: Cover) -> String {
        let picture = pictureImage(message)
        if case .secret = cover { return picture.map { "media:cards:blur:" + $0 } ?? "media:cards:veil" }
        return "media:cards:dust:" + (picture ?? "none")
    }

    /// What a click on a covered picture asks for.
    static func coverTarget(_ cover: Cover, _ message: HistoryMessage) -> String {
        switch cover {
        case .spoiler: return "spoiler:\(message.chatId):\(message.id)"
        case .secret: return "secret:\(message.chatId):\(message.id)"
        case .stranger: return "reveal:\(message.chatId):\(message.id)"
        case .locked: return "unlock:\(message.chatId):\(message.id)"
        }
    }

    // MARK: - Paid media

    /// ChatPaidMedia: the pictures in an album's grid; while locked, "Unlock for ⭐ 50" in the middle, else the price or
    /// "Purchased" at the top right.
    func paidPicture(_ message: HistoryMessage, inGroup: Bool) -> Picture? {
        let items = message.paidMedia
        guard !items.isEmpty else { return nil }
        let side = min(320, blockWidth(message, inGroup: inGroup))
        var sizes = items.map(pictureSize)
        if sizes.count == 1 {
            let fitted = Self.aspectFitted(sizes[0], CGSize(width: side, height: side))
            sizes = [CGSize(width: max(200, floor(fitted.width)), height: max(100, floor(fitted.height)))]
        }
        let grid = ChatAlbumGrid(sizes: sizes, maxSize: CGSize(width: side, height: side), spacing: 2, scale: CGFloat(scale))
        let pictures = self.grid(items, grid)
        return Picture(size: grid.size) { origin, corners in
            var drawing = pictures.draw(origin, corners)
            let left = origin.x, top = origin.y
            let count = message.content?.int("star_count") ?? 0
            let locked = items.contains { $0.isLocked }
            let star = "⭐"
            let label: HostTexts.Shaped, plate: CGRect
            let key = "\(message.chatId):\(message.id)"
            if locked {
                let words = self.strings.plural("PaidMedia.UnlockFor", Int(count)).replacingOccurrences(of: "#", with: star)
                label = self.texts.shape("pml\(key)", [TextPiece(words, self.nameFont, .white)], maxWidth: 1000)
                let w = label.size.width + 24, h: CGFloat = 34
                plate = CGRect(x: left + ((grid.size.width - w) / 2).rounded(), y: top + ((grid.size.height - h) / 2).rounded(), width: w, height: h)
            } else {
                let mine = message.isOutgoing || message.channelPost != true
                label = self.texts.shape("pml\(key)", [TextPiece(mine ? "\(star) \(count)" : self.strings("PaidMedia.Status.Purchased", fallback: "Purchased"), LoomShapedFont.systemFont(ofSize: 11), .white)], maxWidth: 1000)
                let w = label.size.width + 12, h = label.size.height + 6
                plate = CGRect(x: left + grid.size.width - w - 8, y: top + 8, width: w, height: h)
            }
            // The plate lies over the cells: a cell of its own with a dark ground.
            let r = plate.height / 2
            drawing.cells.append(self.plainCell("price\(message.id)", plate, PictureCorners(tl: r, tr: r, bl: r, br: r), image: "media:cards:veil"))
            drawing.parts.append(.record(["k": .string("price"), "s": label.spans, "x": .num(plate.minX + ((plate.width - label.size.width) / 2).rounded()),
                                          "y": .num(plate.minY + ((plate.height - label.size.height) / 2).rounded()), "f": .record([:])]))
            return drawing
        }
    }
}

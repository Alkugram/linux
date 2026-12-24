import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUICore
import TDClient

/// The mark before it is tinted, at 2x.
nonisolated(unsafe) private let quoteIcons = IconStore(palette: Palette.builtIn("day")!, scale: 2)
nonisolated(unsafe) private var quoteImages: [String: LoomCGImage] = [:]

/// Quotes in the history: the mark on a reply that answers a part of a message, and that part lit up when the reply is
/// clicked (ReplyModel.quoteIcon; ChatLoomDrawnRowNative.highlightQuote).
extension ChatHistoryLibrary {
    /// The room for the mark at the right of the reply's name.
    static let quoteMark: CGFloat = 14

    /// The mark in the reply's colour, 10 points at the block's top right corner (2 from both edges).
    func quoteMark(_ message: HistoryMessage, in frame: CGRect, color: RGBA) -> Value? {
        guard message.replyQuote != nil else { return nil }
        let name = Value.string("media:quote:mark:\(color.hex)")
        return .record(["id": .string("quote"), "name": name, "n": name,
                        "x": .num(frame.maxX - 12), "y": .num(frame.minY + 2), "w": .num(10), "h": .num(10)])
    }

    /// The replied message as its reply shows it: only the quoted part.
    func quotedPart(_ quote: HistoryMessage.ReplyQuote?, of message: HistoryMessage) -> HistoryMessage {
        guard let quote else { return message }
        var shown = HistoryMessage(TDObject("message", ["id": message.id, "chat_id": message.chatId, "content": ["@type": "messageText", "text": quote.text.td] as [String: Any]]))
        shown.text = quote.text.text.replacingOccurrences(of: "\n", with: " ")
        return shown
    }

    /// The rows' states that light up a part of a message for a while; empty when the text no longer has it.
    public func quoteStates(_ id: Int64, _ quote: String, near position: Int?) -> [String: [String: Value]] {
        for row in textRows {
            for text in selectables[row] ?? [] where text.message.id == id {
                guard let range = HistoryMessage.range(of: quote, near: position, in: text.message.text) else { continue }
                let rects = text.geometry.rects(text.geometry.shown(range)).map { $0.offsetBy(dx: text.origin.x, dy: text.origin.y) }
                guard let first = rects.first else { continue }
                let frame = rects.dropFirst().reduce(first) { $0.union($1) }.integral
                let places = rects.map { "\(Double($0.minX - frame.minX)),\(Double($0.minY - frame.minY)),\(Double($0.width)),\(Double($0.height))" }.joined(separator: ";")
                let name = "media:quote:part:\(palette["focusAnimationColor"].hex):\(Int(frame.width))x\(Int(frame.height)):\(places)"
                return ["\(row)": ["qh": .list([.record(["i": .string(name), "x": .num(frame.minX), "y": .num(frame.minY), "w": .num(frame.width), "h": .num(frame.height)])])]]
            }
        }
        return [:]
    }

    /// Images named "media:quote:…".
    func quoteImage(_ name: String) -> LoomCGImage? {
        if let image = quoteImages[name] { return image }
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count >= 4, let color = RGBA(parts[3]) else { return nil }
        var made: LoomCGImage?
        if parts[2] == "mark" || parts[2] == "cocoon" {
            guard var icon = quoteIcons.pixels(parts[2] == "mark" ? "icon.replyQuote" : "icon.menuCocoon") else { return nil }
            for i in stride(from: 0, to: icon.pixels.count, by: 4) {
                let alpha = Double(icon.pixels[i + 3]) * color.a
                icon.pixels[i] = UInt8(color.b * alpha); icon.pixels[i + 1] = UInt8(color.g * alpha); icon.pixels[i + 2] = UInt8(color.r * alpha)
                icon.pixels[i + 3] = UInt8(alpha)
            }
            made = LoomCGImage.bgra(icon.pixels, width: icon.width, height: icon.height)
        } else if parts.count == 6 {
            let size = parts[4].split(separator: "x").compactMap { Int($0) }
            let rects = parts[5].split(separator: ";").map { $0.split(separator: ",").compactMap { Double($0) } }.filter { $0.count == 4 }
                .map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }
            guard size.count == 2 else { return nil }
            let context = LoomCGContext(width: size[0] * scale, height: size[1] * scale)
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            context.translateBy(x: 0, y: CGFloat(size[1]))
            context.scaleBy(x: 1, y: -1)
            context.addPath(LoomSelectionShape.path(rects, radius: 4))
            context.setFillColor(color.loom)
            context.fillPath()
            made = context.makeImage()
        }
        if let made {
            if quoteImages.count > 40 { quoteImages.removeAll() }
            quoteImages[name] = made
        }
        return made
    }
}

extension MessageText {
    /// What of a one-line text keeps its look in a reply: custom emoji, and in a quote also bold, italic and the like.
    static func quoted(_ message: HistoryMessage, all: Bool, limit: Int) -> [TDObject] {
        all ? entities(message, shown: message.text).filter { Int(($0.int("offset") ?? 0) + ($0.int("length") ?? 0)) <= limit } : customEmoji(message, limit: limit)
    }
}

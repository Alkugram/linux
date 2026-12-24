import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import LoomUICore

/// The reactions under a message (ChatReactionsLayout): chips 26 tall with a 16-point icon, 5 apart.
extension ChatHistoryLibrary {
    struct Chips {
        var chips: [(record: [String: Value], x: CGFloat, y: CGFloat)]
        var width: CGFloat
        var height: CGFloat
        var lastLine: CGFloat
        var oneLine: Bool

        func records(x: CGFloat, y: CGFloat) -> [Value] {
            chips.map { chip in
                var record = chip.record
                record["x"] = .num(x + chip.x); record["y"] = .num(y + chip.y)
                return .record(record)
            }
        }
    }

    /// The order on the Mac (Message.reactionsAttribute): the stars, then the most used by others, the user's own first among equals.
    static func sortedReactions(_ reactions: [HistoryMessage.Reaction]) -> [(index: Int, reaction: HistoryMessage.Reaction)] {
        func count(_ r: HistoryMessage.Reaction) -> Int { r.count - (r.chosen ? 1 : 0) }
        return reactions.enumerated().map { ($0.offset, $0.element) }.sorted { a, b in
            if (a.reaction.paid == true) != (b.reaction.paid == true) { return a.reaction.paid == true }
            if count(a.reaction) != count(b.reaction) { return count(a.reaction) > count(b.reaction) }
            if a.reaction.chosen != b.reaction.chosen { return a.reaction.chosen }
            return a.index < b.index
        }
    }

    /// Whose photos a chip shows instead of its count: only when a message has three reactions or fewer in all and TDLib names
    /// everyone who put this one; the two people of a private chat are known without that.
    func reactors(_ reaction: HistoryMessage.Reaction, of message: HistoryMessage, total: Int) -> [Int64] {
        let chat = account.store.chats[message.chatId]
        guard reaction.paid != true, total <= 3, !Self.isBroadcast(chat), !isSaved(message.chatId) else { return [] }
        if reaction.senders.isEmpty, let peer = chat?.userId, let me = account.store.myId {
            return reaction.chosen ? (reaction.count > 1 ? [me, peer] : [me]) : [peer]
        }
        return reaction.senders.count < reaction.count ? [] : Array(reaction.senders.prefix(3))
    }

    /// blendedOutgoingColors: a gradient's middle.
    static func blended(_ colors: [RGBA]) -> RGBA {
        let n = Double(max(1, colors.count))
        return RGBA(colors.reduce(0) { $0 + $1.r } / n, colors.reduce(0) { $0 + $1.g } / n, colors.reduce(0) { $0 + $1.b } / n)
    }

    /// `outside` a bubble the chips stand on the wallpaper. Colours: ChatReactionsLayout.Theme.Current.
    func reactionChips(_ message: HistoryMessage, incoming: Bool, maxWidth: CGFloat, outside: Bool = false) -> Chips? {
        guard !message.reactions.isEmpty else { return nil }
        let accent = palette["accent"], grayOut = palette["grayTextBubble_outgoing"]
        let plain = outside && !overWallpaper
        let bg = plain ? palette["grayIcon"].withAlpha(0.3) : outside ? RGBA(0, 0, 0, palette.isDark ? 0.5 : 0.25) : (incoming ? accent : grayOut).withAlpha(0.15)
        let fg = outside && !plain ? serviceText : incoming || plain ? (palette.isDark ? palette["text"] : accent) : grayOut
        let selection = outside || incoming ? accent : grayOut
        let selectedFg = outside || incoming ? Palette.onFillColor(accent) : Self.blended(palette.outgoingBubble)
        let gold = RGBA(hex: palette.isDark ? 0xF5C555 : 0xD2720B)
        let countFont = LoomShapedFont.systemFont(ofSize: 13), tags = isSaved(message.chatId)
        let h: CGFloat = 26, outer: CGFloat = 10, inner: CGFloat = 5, icon: CGFloat = 16, textX = outer + icon + inner
        let total = message.reactions.reduce(0) { $0 + $1.count }

        var line: [(record: [String: Value], w: CGFloat)] = [], lines: [[(record: [String: Value], w: CGFloat)]] = [], current: CGFloat = 0
        for (index, reaction) in Self.sortedReactions(message.reactions) {
            let stars = reaction.paid == true, golden = stars && (incoming && !outside || plain)
            let ink = tags ? selectedFg : reaction.chosen ? (golden ? Palette.onFillColor(gold) : stars ? .white : selectedFg) : golden ? gold : fg
            var record: [String: Value] = [
                "id": .string("r\(index):" + reaction.emoji), "h": .num(h),
                "ix": .num(outer), "iy": .num(floor((h - icon) / 2)), "iw": .num(icon),
                "bg": .string((golden ? gold.withAlpha(0.2) : bg).hex), "fg": .string(ink.hex), "tx": .num(textX),
                "fallback": .string(""), "label": .string(reaction.emoji),
            ]
            if stars {
                record["image"] = .string("icon.starCurrency")
            } else if let id = MessageReactions.customId(reaction.emoji) {
                record["emoji"] = .string(CustomEmoji.name(id, color: ink.hex)); record["label"] = .string("")
            } else {
                record["emoji"] = .string(reaction.emoji)
            }
            var w = outer + icon, text = ""
            let faces = reactors(reaction, of: message, total: total)
            if tags {
                text = account.topics.tagLabel(reaction.key ?? "")
                record["tag"] = .bool(true)
            } else if faces.isEmpty {
                text = Self.pretty(reaction.count)
                record["count"] = .bool(true)
            } else {
                let single: CGFloat = reaction.customEmojiId == nil && MessageReactions.customId(reaction.emoji) == nil ? 14 : 17
                w += inner + (faces.count == 1 ? single : 12 * CGFloat(faces.count) + 4) + outer
                record["avatars"] = .list(faces.enumerated().reversed().map { i, id in
                    var face: [String: Value] = ["id": .string(avatarName(id, size: 20)), "x": .num(textX + CGFloat(i) * 12)]
                    if i > 0 { face["mask"] = .string("media:look:cut:o:20") }
                    return .record(face)
                })
                record["avatarSize"] = .num(20); record["avatarY"] = .num(floor((h - 20) / 2))
            }
            if !text.isEmpty {
                let shaped = LoomTextLine(text, style: LoomTextStyle(font: countFont)), width = ceil(shaped.trimmedWidth)
                w += inner + width + outer
                record["text"] = .string(text)
                record["ty"] = .num(floor((h - floor(countFont.ascent + countFont.descent)) / 2)); record["tw"] = .num(width + 2)
            }
            if tags {
                w += text.isEmpty ? 22 : 16
                record["tagImage"] = .string("tagShape:reactionTag:\(Int(w))x\(Int(h)):\(selection.hex)")
            }
            record["tip"] = .string(faces.isEmpty ? text : faces.map { account.store.users[$0]?.name ?? account.store.chats[$0]?.title ?? "" }.joined(separator: ", "))
            if reaction.chosen, !tags { record["selected"] = .bool(true); record["selection"] = .string((stars ? gold : selection).hex) }
            record["w"] = .num(w)

            // ChatReactionsLayout.measure: a line is broken where it is full, and where it holds as many as the one above.
            current += w
            if !line.isEmpty, current > maxWidth || lines.last?.count == line.count {
                lines.append(line)
                line = []
                current = w
            }
            line.append((record, w))
            current += inner
        }
        lines.append(line)

        var chips: [(record: [String: Value], x: CGFloat, y: CGFloat)] = [], width: CGFloat = 0, last: CGFloat = 0
        for (number, line) in lines.enumerated() {
            var x: CGFloat = 0
            for (record, w) in line { chips.append((record, x, CGFloat(number) * (h + inner))); x += w + inner }
            last = x - inner
            width = max(width, last)
        }
        return Chips(chips: chips, width: width, height: CGFloat(lines.count) * (h + inner) - inner, lastLine: last, oneLine: lines.count == 1)
    }

    /// A 20-point disc without what the disc 12 to its left covers, and a point around that.
    static func cutCircle(scale: Int) -> LoomCGImage? {
        let side = 20 * scale, s = Double(scale)
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let px = (Double(x) + 0.5) / s, py = (Double(y) + 0.5) / s
                let inside = max(0, min(1, (10 - hypot(px - 10, py - 10)) * s + 0.5)), cut = max(0, min(1, (11 - hypot(px + 2, py - 10)) * s + 0.5))
                let a = UInt8((inside * (1 - cut) * 255).rounded()), i = (y * side + x) * 4
                for k in 0..<4 { pixels[i + k] = a }
            }
        }
        return LoomCGImage.bgra(pixels, width: side, height: side)
    }
}

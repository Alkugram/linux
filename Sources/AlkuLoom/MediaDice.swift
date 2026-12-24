import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// ChatDiceContentView and SlotsMediaContentView: dice, darts, balls and the slot machine.
extension ChatHistoryLibrary {
    /// 128 points: the rolling animation until TDLib knows the value, then the value's once, resting on its last frame.
    /// What was thrown before this session rests at once. The slot machine is five animations in one place.
    /// Clicks: "dice:<emoji>".
    func diceRow(_ message: HistoryMessage, _ content: TDObject, _ context: MediaRowContext) -> (CGFloat, Value) {
        let emoji = content.string("emoji") ?? "🎲"
        let tag = "dice\(message.chatId):\(message.id)"
        let rolling = message.delivery == .pending || (content.int("value") ?? 0) == 0
        if rolling { fresh.insert(tag) }
        let state = content.object(rolling ? "initial_state" : "final_state") ?? content.object("initial_state")
        let stickers = Self.diceParts(state)
        var paths = stickers.compactMap { animationPath($0.object("sticker")) }
        if !loadsFromServer, let clip = Self.demoClip("sticker.tgs") { paths = [clip] }
        guard !stickers.isEmpty || !paths.isEmpty, paths.count == max(1, stickers.count) else {
            // Not here yet, or a dice without animations: the emoji itself.
            var dice = message
            dice.text = emoji
            let row = emojiRow(dice, showsAvatar: context.showsAvatar, group: context.group, showsName: context.showsName)
            pendingHits.append(HistoryHit(rect: CGRect(x: 0, y: 0, width: width, height: row.0), target: "dice:" + emoji))
            return row
        }
        let isNew = rolling || isFresh(message, tag)
        // A win thrown now: confetti after the frame TDLib names, for the slot machine only the user's own.
        let win = Int(content.int("success_animation_frame_number") ?? 0), last = "\(tag)#\(paths.count - 1)"
        if !rolling, isNew, win > 0, stickers.count < 2 || !message.isIncoming, !AnimatedMediaLayer.played.contains(last), celebrated.insert(tag).inserted {
            AnimatedMediaLayer.marks[last] = win
        }
        let incoming = message.isIncoming, side: CGFloat = 128
        let head = listHead(message, showsName: context.showsName)
        let x = head?.origin.x ?? (incoming ? Self.freeInset + (context.group ? avatarRoom : 0) : width - Self.freeInset - side), y = head?.origin.y ?? 2
        let time = visualStamp(message, "vst\(message.chatId):\(message.id)")
        pendingHits.append(HistoryHit(rect: CGRect(x: x, y: y, width: side, height: side), target: "dice:" + emoji))
        let stamp = freePill(message, time, right: x + side - 12, y: y + side - 10, hit: head == nil)
        var record: [String: Value] = [
            "sticker": .bool(true), "sx": .num(0), "ax": .num(0),
            "pill": stamp.pill,
            "media": .list(paths.enumerated().map { index, path in
                let once = "\(tag)#\(index)"
                if !rolling, !isNew { AnimatedMediaLayer.played.insert(once) }
                return .record(["s": .string(rolling ? "anim:fit:" + path : "anim:once:\(once)|" + path),
                                "x": .num(x), "y": .num(y), "w": .num(side), "h": .num(side)])
            }),
            "dim": .bool(message.isDimmed),
        ]
        if context.showsAvatar { record["chrome"] = visualAvatar(message, bottom: y + side) }
        return freeRow(message, head, content: CGRect(x: x, y: y, width: side, height: side), (stamp.frame.maxY + 12, .record(record)))
    }

    /// Bottom to top.
    static func diceParts(_ state: TDObject?) -> [TDObject] {
        switch state?.type {
        case "diceStickersRegular": return [state?.object("sticker")].compactMap { $0 }
        case "diceStickersSlotMachine": return ["background", "lever", "left_reel", "center_reel", "right_reel"].compactMap { state?.object($0) }
        default: return []
        }
    }

    /// What came while the app was looking (or was seen rolling) moves; older messages rest.
    func isFresh(_ message: HistoryMessage, _ tag: String) -> Bool {
        if fresh.contains(tag) { return true }
        guard Int(Date().timeIntervalSince1970) - message.date < 15 else { return false }
        fresh.insert(tag)
        return true
    }
}

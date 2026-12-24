import AlkuCore
import Foundation
import LoomCore

/// The "Unread messages" row above the first unread message, as Telegram for macOS draws it (ChatLoomUnreadRowItem
/// through ChatLoomDrawnService.unread): a 32-point row (chat.history.metrics.loom unreadRowHeight) with a
/// grayBackground fill inset 10 by 6 (radius 10) and Messages.UnreadMark centred in grayText at 13 points. Like the
/// Mac, the row stays where it was when the chat was opened: it is placed by the chat's last_read_inbox_message_id at
/// that moment, not moved as messages are read.
extension ChatHistoryLibrary {
    /// The open chat and its last read incoming message when it was opened (0: nothing unread).
    nonisolated(unsafe) private static var unreadMark: (chat: Int64, lastRead: Int64)?

    /// The first incoming message newer than the chat's last read one when it was opened, if it is loaded.
    func firstUnread(_ messages: [HistoryMessage], chat: ChatSummary?) -> Int64? {
        guard let chat else { return nil }
        if Self.unreadMark?.chat != chat.id {
            Self.unreadMark = (chat.id, chat.unreadCount > 0 ? chat.lastReadInboxId : 0)
        }
        // Only where the loaded history reaches back to a read message: otherwise the first unread one is older.
        guard let mark = Self.unreadMark, mark.lastRead > 0, let oldest = messages.first, oldest.id <= mark.lastRead else { return nil }
        return messages.first { !$0.isOutgoing && !$0.isService && $0.id > mark.lastRead }?.id
    }

    /// The same in a topic: after what was read of it when it was opened.
    func firstUnreadInThread(_ messages: [HistoryMessage]) -> Int64? {
        guard let thread, thread.unreadAfter > 0, let oldest = messages.first(where: { !thread.rootIds.contains($0.id) }), oldest.id <= thread.unreadAfter else { return nil }
        return messages.first { !$0.isOutgoing && !$0.isService && $0.id > thread.unreadAfter }?.id
    }

    func unreadRow() -> (CGFloat, Value) {
        let height: CGFloat = 32
        let text = strings("Messages.UnreadMark", fallback: "Unread messages")
        let shaped = texts.shape("unread", [TextPiece(text, bodyFont, palette["grayText"])], maxWidth: max(60, width - 40))
        let layers: [Value] = [
            .record(["t": .string("fill"), "k": .string("fill"), "x": .num(10), "y": .num(6), "w": .num(Double(max(0, width - 20))), "h": .num(Double(height - 12)),
                     "c": .string(palette["grayBackground"].hex), "r": .num(10)]),
            .record(["t": .string("text"), "k": .string("text"), "s": shaped.spans,
                     "x": .num(Double(round((width - shaped.size.width) / 2))), "y": .num(Double(round((height - shaped.size.height) / 2)))]),
        ]
        return (height, .record(["svc": .bool(true), "kind": .string("unread"), "layers": .list(layers)]))
    }
}

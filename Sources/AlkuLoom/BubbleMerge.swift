import AlkuCore
import Foundation

/// Which messages stand together as one series, with one name, one photo and one tail (shouldMergeBubbles in ChatHistoryModel's
/// BubbleMerge, and ChatHistoryEntry's day and unread boundaries).
extension ChatHistoryLibrary {
    /// Whether `lower` goes on what `upper` began; `unreadAt`: the first unread message, over which its line stands.
    func merges(_ upper: HistoryMessage, _ lower: HistoryMessage, unreadAt: Int64?) -> Bool {
        guard lower.id != unreadAt, Self.sameSeries(upper, lower) else { return false }
        let chat = account.store.chats[upper.chatId]
        if Self.isGroup(chat), upper.senderId == upper.chatId {
            // Anonymous admins are told apart by their titles; the group's own messages stand alone.
            if upper.signature != lower.signature || !upper.isIncoming { return false }
        }
        if upper.paidStars != nil, lower.paidStars != nil {
            let group = chat?.raw.object("type")?.int("supergroup_id").flatMap { account.store.supergroups[$0] }
            if group?.bool("is_direct_messages_group") != true { return false }
        }
        return true
    }

    /// Messages from one sender within ten minutes of each other and of one day.
    static func sameSeries(_ a: HistoryMessage, _ b: HistoryMessage) -> Bool {
        guard !a.isService, !b.isService, a.senderId == b.senderId, a.senderName == b.senderName, a.isIncoming == b.isIncoming, abs(b.date - a.date) < 600,
              a.topic == b.topic, a.markupJSON == nil, !breaksSeries(a), !breaksSeries(b) else { return false }
        // Forwarded from the same person of the same chat, or neither.
        let (x, y) = (a.forward, b.forward)
        if (x?.hasSourceAuthor == true) != (y?.hasSourceAuthor == true) { return false }
        if let x, let y, x.hasSourceAuthor, x.sourceUserId != y.sourceUserId || x.sourceChatId != y.sourceChatId || x.sourceName != y.sourceName { return false }
        return Calendar.current.isDate(Date(timeIntervalSince1970: TimeInterval(a.date)), inSameDayAs: Date(timeIntervalSince1970: TimeInterval(b.date)))
    }

    /// mediaBreaksBubbleMerge: a round video, a mention in a story, and what has expired stand alone.
    private static func breaksSeries(_ message: HistoryMessage) -> Bool {
        switch message.contentType {
        case "messageVideoNote", "messageExpiredPhoto", "messageExpiredVideo", "messageExpiredVideoNote", "messageExpiredVoiceNote": return true
        case "messageStory": return message.content?.bool("via_mention") == true
        default: return false
        }
    }
}

import AlkuCore
import Foundation
import LoomCore

/// The mention and reaction buttons' places over the scroll-to-bottom button (chat.screen.layout.loom): each stands 56
/// points over the one below it when that one has a badge, else 50, and takes its place when it is not there.
public struct ChatNavigation {
    public struct Button: Equatable {
        public var id: String
        public var icon: String
        public var count: String
        public var label: String
        public var x: CGFloat
        public var y: CGFloat

        public var record: Value {
            .record(["id": .string(id), "icon": .string(icon), "iw": .num(30), "ih": .num(30), "count": .string(count), "label": .string(label),
                     "x": .num(Double(x)), "y": .num(Double(y))])
        }
    }

    public static func buttons(mentions: Int, reactions: Int, unread: Int, scrollerShown: Bool, toUnread: Bool = false, x: CGFloat, scrollerY: CGFloat, strings: Strings) -> [Button] {
        var result: [Button] = []
        var y = scrollerY - (scrollerShown ? (unread > 0 ? 56 : 50) : 0)
        if mentions > 0 {
            result.append(Button(id: "mentions", icon: "icon.chatMention", count: text(mentions), label: strings("VoiceOver.Common.Mentions"), x: x, y: y))
            y -= 56
        }
        if reactions > 0 {
            result.append(Button(id: "reactions", icon: "icon.chatReactionsBadge", count: text(reactions), label: strings("VoiceOver.Common.UnreadReactions"), x: x, y: y))
            y -= 56
        }
        // AlkuGram's button back to the first unread message.
        if toUnread { result.append(Button(id: "unread", icon: "up", count: "", label: alkuL("К непрочитанным", "To Unread Messages"), x: x, y: y)) }
        return result
    }

    static func text(_ count: Int) -> String { Numbers.short(count) }
}

extension ChatHistoryLibrary {
    /// The "Unread messages" row's key, once it was drawn.
    public var unreadRowKey: Int? { keys["unread"] }
}

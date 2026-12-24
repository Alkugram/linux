import AlkuCore
import Foundation
import TDClient

/// The history's rows and where its scroll view stands: which messages the user can see.
public struct HistoryViewport: Equatable {
    public struct Row: Equatable {
        public var key: Int
        public var message: Int64?
        public var height: CGFloat
        public init(key: Int, message: Int64?, height: CGFloat) {
            self.key = key
            self.message = message
            self.height = height
        }
    }

    public var rows: [Row]
    /// The scroll offset and the scroll view's height.
    public var offset: CGFloat
    public var height: CGFloat
    /// What the header and the composer cover.
    public var top: CGFloat
    public var bottom: CGFloat

    public init(rows: [Row], offset: CGFloat, height: CGFloat, top: CGFloat, bottom: CGFloat) {
        self.rows = rows
        self.offset = offset
        self.height = height
        self.top = top
        self.bottom = bottom
    }

    public var contentHeight: CGFloat { rows.reduce(0) { $0 + $1.height } }

    /// Puts the scroll offset where row `key` stands `y` points under the scroll view's top. Rows that do not fill the
    /// view stay at its bottom.
    public mutating func anchor(key: Int, at y: CGFloat) {
        guard contentHeight > height, let index = rows.firstIndex(where: { $0.key == key }) else { return }
        offset = rows[..<index].reduce(0) { $0 + $1.height } - y
    }

    /// Each message's top and bottom in the scroll view's coordinates, oldest first (a captioned photo has two rows).
    /// Rows that do not fill the view sit at its bottom.
    public func messageFrames() -> [(id: Int64, minY: CGFloat, maxY: CGFloat)] {
        var y = max(0, height - contentHeight) - offset
        var result: [(id: Int64, minY: CGFloat, maxY: CGFloat)] = []
        for row in rows {
            if let id = row.message {
                if result.last?.id == id { result[result.count - 1].maxY = y + row.height }
                else { result.append((id, y, y + row.height)) }
            }
            y += row.height
        }
        return result
    }

    /// Whether a row is the first one under the header, or as high as the history's end lets it be.
    public func stands(at key: Int) -> Bool {
        guard let index = rows.firstIndex(where: { $0.key == key }) else { return false }
        let y = max(0, height - contentHeight) - offset + rows[..<index].reduce(0) { $0 + $1.height }
        return abs(y - top) < 4 || (y >= top && offset >= contentHeight - height - 2)
    }

    /// The messages between the header and the composer, and the newest one that counts as read
    /// (ChatController+ScrollHandling): the newest shown whole (to 10 points), else the newest whose end is above the
    /// composer.
    public func seen() -> (visible: [Int64], read: Int64?) {
        let low = top, high = height - bottom
        let visible = messageFrames().filter { $0.maxY > low && $0.minY < high }
        let whole = visible.last { min($0.maxY, high) - max($0.minY, low) >= $0.maxY - $0.minY - 10 }
        return (visible.map(\.id), (whole ?? visible.last { $0.maxY <= high })?.id)
    }
}

/// Marks the open chat's messages read while they are on screen, with Telegram for macOS's rules
/// (ChatController+Reading, +ScrollHandling): only in a focused window with nothing over the chat, not in Spy Mode or
/// with the chat's "Don't Send Read Receipts", and never past the newest message really seen. TDLib's viewMessages
/// reads mentions and reactions in the same messages and counts a channel post's view; a voice or round message's
/// mention waits until it is played (openMessageContent).
public final class ReadingController {
    let account: Account
    let rules: ChatRules
    /// Whether the user is looking at the chat: the window is focused and no dialog or page covers it.
    public var isWatching: () -> Bool = { false }
    /// The open chat (or discussion thread) and what of it is on screen.
    public var viewport: () -> (chat: Int64, thread: HistoryThread?, viewport: HistoryViewport)? = { nil }
    /// Set while a chat is being opened at its first unread message: what is on screen meanwhile was not read.
    public var isHeld = false
    /// An AI tool opened what is on screen (docs/mcp.md): nothing of it was read until the user does something in the window.
    public private(set) var awaitsUser = false
    public func awaitUser() { awaitsUser = true }
    public func userActed() {
        guard awaitsUser else { return }
        awaitsUser = false
        setNeedsUpdate()
    }

    /// Messages already sent as viewed since the chat was opened, and the newest of them.
    private var viewed: Set<Int64> = []
    public private(set) var readUpTo: Int64 = 0
    private var place: (chat: Int64, topic: SendOptions.Topic?)?
    private var scheduled = false

    public init(account: Account, rules: ChatRules) {
        self.account = account
        self.rules = rules
    }

    /// Checks soon; many scroll steps make one check.
    public func setNeedsUpdate() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.scheduled = false
            self?.update()
        }
    }

    public func update() {
        guard account.client.tellsOthers, !isHeld, !awaitsUser, isWatching(), let (chat, thread, viewport) = viewport() else { return }
        if place?.chat != chat || place?.topic != thread?.topic { place = (chat, thread?.topic); viewed = []; readUpTo = 0 }
        guard rules.sendsReads(thread?.channelId ?? chat), rules.sendsReads(chat) else { return }
        let seen = viewport.seen()
        guard let read = seen.read else { return }
        let messages = Dictionary(account.history.messages(chat).map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        // The post above its comments is the channel's: it is not a part of the thread to TDLib.
        let visible = seen.visible.filter { thread?.rootIds.contains($0) != true }
        let ids = visible.filter { id in
            guard id <= read, let message = messages[id], message.deletedAt == nil, message.isIncoming else { return false }
            return !viewed.contains(id) || message.hasUnreadReaction || (message.hasUnreadMention && !message.isPlayable)
        } + visible.filter { id in
            // A reaction to the user's own message is read by seeing it.
            guard id <= read, let message = messages[id], !message.isIncoming else { return false }
            return message.hasUnreadReaction
        }
        guard !ids.isEmpty else { return }
        viewed.formUnion(ids)
        readUpTo = max(readUpTo, read)
        // With all of a forum's messages shown (or of everyone writing to a channel), each topic is read for itself.
        let byTopic = thread == nil && [.forum, .directMessages].contains(account.topics.kind(chat))
        let groups = Dictionary(grouping: ids) { byTopic ? messages[$0]?.topic : thread?.topic }
        for (topic, ids) in groups.sorted(by: { $0.value.min() ?? 0 < $1.value.min() ?? 0 }) {
            account.client.send(TDObject("viewMessages", [
                "chat_id": chat, "message_ids": ids.sorted(), "force_read": false,
                "source": ["@type": Self.source(topic)],
            ]))
        }
    }

    /// What TDLib marks read: the chat, or one topic of it (its messages must all be of that topic).
    static func source(_ topic: SendOptions.Topic?) -> String {
        switch topic {
        case .thread?: return "messageSourceMessageThreadHistory"
        case .forum?: return "messageSourceForumTopicHistory"
        case .directMessages?: return "messageSourceDirectMessagesChatTopicHistory"
        case .savedMessages?, nil: return "messageSourceChatHistory"
        }
    }

    /// A voice or round message starts playing: its sender sees it was listened to.
    public func played(chatId: Int64, messageId: Int64) {
        guard rules.sendsReads(chatId),
              let message = account.history.messages(chatId).first(where: { $0.id == messageId }),
              message.isPlayable, !message.isOutgoing, message.isContentUnread || message.hasUnreadMention else { return }
        account.client.send(TDObject("openMessageContent", ["chat_id": chatId, "message_id": messageId]))
    }
}

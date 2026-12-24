import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// Communities shown as one chat ("Show as one chat"): their chats stand in one row of the main list, and a click shows
/// them in place of the list, as the archive's are (the Mac's collapsed community and chatlist.community.loom's first section).
extension ChatListLibrary {
    static func communityKey(_ id: Int64) -> String { "g\(id)" }

    static func communityId(_ value: Value) -> Int64? {
        let text = value.text
        return text.hasPrefix("g") ? Int64(text.dropFirst()) : nil
    }

    struct Fold { var id: Int64, chats: [Int64] }

    /// The main list without the chats that stand in a community's row, and those rows' chats in the list's order.
    func foldedList(_ ids: [Int64]) -> (ids: [Int64], folds: [Fold]) {
        guard list == .main, let folded = communities?.folded, !folded.isEmpty else { return (ids, []) }
        var rest: [Int64] = [], folds: [Fold] = []
        for id in ids {
            guard let community = folded.first(where: { $0.value.contains(id) })?.key else { rest.append(id); continue }
            if let at = folds.firstIndex(where: { $0.id == community }) { folds[at].chats.append(id) } else { folds.append(Fold(id: community, chats: [id])) }
        }
        return (rest, folds)
    }

    private func date(_ chat: Int64) -> Int64 { account.store.chats[chat]?.lastMessage?.int("date") ?? 0 }

    /// Puts the communities' rows among the chats that are not pinned, by their newest message.
    func place(_ folds: [Fold], in rows: inout [Value]) {
        for fold in folds {
            guard let row = communityRow(fold) else { continue }
            let newest = fold.chats.map(date).max() ?? 0
            let at = rows.firstIndex { row in
                guard case let .record(fields) = row, let id = fields["id"].flatMap(ChatListLibrary.chatId) else { return false }
                return date(id) < newest
            }
            rows.insert(row, at: at ?? rows.count)
        }
    }

    func communityRow(_ fold: Fold) -> Value? {
        let store = account.store
        guard let community = communities?.communities[fold.id], let latest = fold.chats.max(by: { date($0) < date($1) }), let chat = store.chats[latest],
              case var .record(fields) = record(chat, pinned: false, next: "") else { return nil }
        let chats = fold.chats.compactMap { store.chats[$0] }, title = community.string("name") ?? ""
        // The chat's own marks do not belong to the community; its topics' line gives way to "Sender › Chat".
        for (name, value) in ["status": .string(""), "mark": .string(""), "ring": .string(""), "timer": .string(""), "topicIcon": .string(""), "online": .bool(false), "community": .bool(false),
                              "monoforum": .null, "call": .bool(false), "live": .bool(false), "star": .bool(false), "miniApp": .bool(false), "miniAppButton": .null, "tags": .list([]), "tagLayout": .null, "forum": .bool(false), "topics": .bool(false), "swipeLeading": .list([]), "swipeTrailing": .list([]), "canMove": .bool(false),
                              "secret": .bool(false)] as [String: Value] { fields[name] = value }
        fields["id"] = .string(Self.communityKey(fold.id))
        fields["peerId"] = .string("")
        fields["stack"] = .bool(true)
        fields["avatar"] = .string(avatars.communityName(title: title, photo: community.object("photo"), size: 50))
        fields["title"] = .string(ColorEmoji.drawn(title))
        let unread = chats.reduce(0) { $0 + $1.unreadCount }, quiet = chats.allSatisfy { $0.muted || $0.unreadCount == 0 }
        let badge = Self.badgeText(unread: unread, mentions: chats.reduce(0) { $0 + $1.unreadMentionCount }, marked: chats.contains { $0.raw.bool("is_marked_as_unread") })
        fields["badge"] = .string(badge)
        fields["badgeWidth"] = .double(Self.badgeWidth(badge))
        fields["muted"] = .bool(chats.allSatisfy(\.muted))
        fields["badgeMuted"] = .bool(quiet)
        fields["mention"] = .bool(chats.contains { $0.unreadMentionCount > 0 })
        fields["reaction"] = .bool(chats.contains { $0.unreadReactionCount > 0 })
        fields["label"] = .string(badge.trimmingCharacters(in: .whitespaces).isEmpty ? title : "\(title), \(badge)")
        let isDraft = !ChatDraft(chat.draft).text.isEmpty
        let sender = isDraft ? [] : chat.lastMessage.map { senderSpans(chat, $0, compact: true) } ?? []
        fields["sender"] = .list(sender)
        if sender.isEmpty || chat.raw.object("type")?.bool("is_channel") == true {
            fields["sender"] = .list([.record(["text": .string(ColorEmoji.drawn(chat.title))])])
            fields["topic"] = .string("")
        } else {
            let limits = nameLimits(name: Self.plain(sender), hasAvatar: sender.count > 1, badge: badge, marks: [chats.contains { $0.unreadMentionCount > 0 }, chats.contains { $0.unreadReactionCount > 0 }].filter { $0 }.count,
                                    state: chat.lastMessage.map { outgoingState(chat, $0) } ?? "")
            fields["topic"] = .string(ColorEmoji.drawn(chat.title))
            fields["senderMax"] = .double(limits.sender)
            fields["topicMax"] = .double(limits.topic)
        }
        return .record(fields)
    }

    /// The open community's chats in place of the list; nil without one.
    func communityRows() -> Value? {
        guard list == .main, let community, let chats = communities.map({ Set($0.chats(community).map(\.chatId)) }) else { return nil }
        let ids = account.store.list(.main).filter(chats.contains)
        let rows = ids.enumerated().compactMap { index, id in
            account.store.chats[id].map { record($0, pinned: false, next: index + 1 < ids.count ? ChatListLibrary.key(ids[index + 1]) : "") }
        }
        return .record(["head": .list([]), "pinned": .list([]), "rest": .list(rows)])
    }

    /// The dragged rows' places among all the pinned chats: some may stand in a community's row.
    func reorder(_ from: Int, _ to: Int) {
        let all = account.store.list(list).filter { account.store.isPinned($0, in: list) }
        guard pinnedShown.indices.contains(from), pinnedShown.indices.contains(to), let old = all.firstIndex(of: pinnedShown[from]), let new = all.firstIndex(of: pinnedShown[to]) else { return }
        onReorder?(old, new)
    }
}

/// `Media("chatlist-stack")`: the cards behind a community's picture. The front card of the art is as large as the slot.
public final class CommunityStackLayer: LoomHostedLayer {
    public static let name = "chatlist-stack"
    static let card: CGFloat = 2.0 / 3.0
    private let content = LoomCALayer(), stack = LoomCALayer()
    private let image: () -> LoomCGImage?
    public var layer: LoomCALayer { content }

    public init(_ image: @escaping () -> LoomCGImage?) {
        self.image = image
        content.masksToBounds = false
        stack.contentsGravity = .resize
        content.addSublayer(stack)
    }

    public func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        stack.contents = image()
        let w = size.width / Self.card, h = size.height / Self.card
        stack.frame = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }
}

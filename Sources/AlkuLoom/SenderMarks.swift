import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUICore
import TDClient

/// What stands on the line of a sender's name in a group (ChatCompactChrome.Header): a bot's verification before it, the emoji
/// status, check or Premium star after it, and at the bubble's right the admin's title or member's tag and the boosts.
struct SenderMarks {
    struct Status {
        var icon = "", emoji = ""
        var size = CGSize.zero
    }

    var status: Status?
    /// The verification's custom emoji; 0 for none.
    var verifier: Int64 = 0
    var badge: HostTexts.Shaped?
    /// The colour of the rounded box behind the badge; a member's own tag has none.
    var box: RGBA?
    /// "tag:<chat>:<user>:<owner, admin or member>:<tag>": what a click on the badge tells of.
    var badgeTarget: String?
    var boosts: HostTexts.Shaped?
    var boostIcon = ""
    /// A space of the badge's font before the boosts' icon.
    var boostLead: CGFloat = 0
    var color: RGBA

    static let boostSide: CGFloat = 14
    var verificationInset: CGFloat { verifier == 0 ? 0 : 20 }
    var statusWidth: CGFloat { status?.size.width ?? 0 }
    var badgeWidth: CGFloat { badge?.size.width ?? 0 }
    var boostWidth: CGFloat { boosts.map { boostLead + Self.boostSide + $0.size.width } ?? 0 }
    /// All but the name itself.
    var width: CGFloat { verificationInset + statusWidth + badgeWidth + boostWidth }
}

/// Who administers a group, for the badges beside their messages (getChatAdministrators).
public final class ChatAdmins {
    enum Rank: Equatable { case admin(String), owner(String) }
    private var ranks: [Int64: [Int64: Rank]] = [:]
    private var asked: [Int64: Date] = [:]

    func rank(_ user: Int64, in chat: Int64) -> Rank? { ranks[chat]?[user] }

    /// Asks for a group's administrators when it is opened, at most once a minute; `done` when they changed.
    func load(_ chat: Int64, _ account: Account, done: @escaping () -> Void) {
        if let last = asked[chat], Date().timeIntervalSince(last) < 60 { return }
        asked[chat] = Date()
        account.client.send(TDObject("getChatAdministrators", ["chat_id": chat])) { [weak self] result in
            guard let self else { return }
            guard result.type == "chatAdministrators" else { self.asked[chat] = nil; return }
            var found: [Int64: Rank] = [:]
            for admin in result.objects("administrators") {
                guard let user = admin.int("user_id") else { continue }
                let title = admin.string("custom_title") ?? ""
                found[user] = admin.bool("is_owner") ? .owner(title) : .admin(title)
            }
            guard found != self.ranks[chat] else { return }
            self.ranks[chat] = found
            done()
        }
    }
}

extension ChatHistoryLibrary {
    static let badgeFont = LoomShapedFont.systemFont(ofSize: 12)

    /// The marks of an incoming message's sender; nil where the Mac shows none (outside groups).
    func senderMarks(_ message: HistoryMessage, color: RGBA) -> SenderMarks? {
        guard message.isIncoming, message.senderName == nil, Self.isGroup(account.store.chats[message.chatId]) else { return nil }
        let peer = PeerMarks(message.senderId, account.store), gray = palette["grayTextBubble_incoming"]
        var marks = SenderMarks(color: color)
        if !peer.status.isEmpty {
            // Only the emoji is drawn, in the room of the check too.
            let id = String(peer.status.dropFirst(CustomEmoji.statusPrefix.count))
            marks.status = .init(emoji: id + color.hex, size: CGSize(width: peer.width, height: 16))
        } else if !peer.icon.isEmpty {
            let star = peer.icon == "icon.peerPremium"
            marks.status = .init(icon: star ? "\(peer.icon)@\(color.hex)" : peer.icon, size: CGSize(width: peer.width, height: 16))
        }
        if message.senderId != message.chatId { marks.verifier = peer.verifier }

        var rank = "", box: RGBA?, kind = "member"
        if let user = message.senderUserId {
            switch admins.rank(user, in: message.chatId) {
            case let .owner(title)?:
                (rank, box, kind) = (title.isEmpty ? strings("Chat.OwnerBadge", fallback: "owner") : title, RGBA(hex: 0x976fff), "owner")
            case let .admin(title)?:
                (rank, box, kind) = (title.isEmpty ? strings("Chat.AdminBadge", fallback: "admin") : title, palette["greenUI"], "admin")
            case nil:
                if let topic = message.topic, account.topics.creator(message.chatId, topic) == user {
                    (rank, box) = (strings("Chat.TopicBadge", fallback: "topic creator"), palette["greenUI"])
                    kind = ""
                }
            }
        }
        if rank.isEmpty { rank = message.senderTag ?? "" }
        let id = "\(message.chatId):\(message.id)"
        if !rank.isEmpty {
            marks.badge = texts.shape("bd" + id, [TextPiece(" " + Self.oneLine(rank, Self.badgeFont, 160), Self.badgeFont, box ?? gray)], maxWidth: 400)
            marks.box = box
            if !kind.isEmpty { marks.badgeTarget = "tag:\(message.chatId):\(message.senderId):\(kind):\(rank)" }
        }
        if let count = message.senderBoosts, count > 0 {
            marks.boosts = texts.shape("bs" + id, [TextPiece("\(count)", Self.badgeFont, color)], maxWidth: 200)
            marks.boostIcon = "icon.boost\(count > 1 ? "Multiple" : "Single")@\(color.hex)"
            marks.boostLead = ceil(ChatPaneLibrary.width(" ", Self.badgeFont))
        }
        return marks.width > 0 ? marks : nil
    }

    /// Leaves the marks for `put` to add to the row. `name`: where the name's line begins, before a verification; `right`: the
    /// inner edge of the bubble, or nil without bubbles, where everything follows the name.
    /// The verification and the status open the sender's profile as the name does, the badge tells what it is.
    func placeMarks(_ marks: SenderMarks, sender: Int64, name: CGPoint, nameSize: CGSize, right: CGFloat?) {
        let left = name.x + marks.verificationInset
        if marks.verifier != 0 {
            pendingHits.append(HistoryHit(rect: CGRect(x: name.x, y: name.y, width: 16, height: nameSize.height), target: "peer:\(sender)"))
            let tint = palette[right == nil ? "link" : "linkBubble_incoming"]
            chromeExtras.badge("verifier", emoji: "\(marks.verifier)\(tint.hex)", CGRect(x: name.x, y: name.y + floor((nameSize.height - 16) / 2), width: 16, height: 16))
        }
        if let status = marks.status {
            pendingHits.append(HistoryHit(rect: CGRect(x: left + nameSize.width, y: name.y, width: status.size.width + 1, height: nameSize.height), target: "peer:\(sender)"))
            let frame = CGRect(origin: CGPoint(x: left + nameSize.width + 1, y: name.y), size: status.size)
            if !status.emoji.isEmpty {
                chromeExtras.badge("status", emoji: status.emoji, CGRect(x: frame.minX, y: frame.minY, width: 16, height: 16))
            } else {
                chromeExtras.mark(status.icon, frame)
            }
        }
        let boost: CGPoint, badge: CGPoint
        if let right {
            boost = CGPoint(x: right - marks.boostWidth, y: name.y)
            badge = CGPoint(x: right - marks.badgeWidth - marks.boostWidth, y: name.y)
        } else {
            let end = left + nameSize.width
            boost = CGPoint(x: end + max(0, marks.statusWidth - 2), y: name.y + 1)
            badge = CGPoint(x: end + 6 + max(0, marks.statusWidth - 2) + marks.boostWidth, y: name.y + 1)
        }
        if let shaped = marks.boosts {
            chromeExtras.mark(marks.boostIcon, CGRect(x: boost.x + marks.boostLead + 1, y: boost.y + floor((shaped.size.height - 14) / 2), width: 12, height: 14))
            chromeExtras.part(shaped, CGPoint(x: boost.x + marks.boostLead + SenderMarks.boostSide, y: boost.y))
        }
        if let shaped = marks.badge {
            if let target = marks.badgeTarget {
                pendingHits.append(HistoryHit(rect: CGRect(x: badge.x - 1, y: badge.y - 1, width: shaped.size.width + 5, height: shaped.size.height + 2), target: target))
            }
            if let color = marks.box {
                let box = CGRect(x: badge.x - 1, y: badge.y - 1, width: shaped.size.width + 5, height: shaped.size.height + 2)
                chromeExtras.boxes.append(.record(["x": .num(box.minX), "y": .num(box.minY), "w": .num(box.width), "h": .num(box.height),
                                                   "c": .string(color.withAlpha(0.2).hex), "r": .num(box.height / 2)]))
            }
            chromeExtras.part(shaped, badge)
        }
    }
}

/// Pieces a row's builder leaves for its `chrome` (DrawnRowChrome), whatever kind of row it is.
struct ChromeExtras {
    var boxes: [Value] = [], parts: [Value] = [], marks: [Value] = [], badges: [Value] = []
    var isEmpty: Bool { boxes.isEmpty && parts.isEmpty && marks.isEmpty && badges.isEmpty }

    mutating func part(_ text: HostTexts.Shaped, _ at: CGPoint) {
        parts.append(.record(["s": text.spans, "x": .num(at.x), "y": .num(at.y)]))
    }
    mutating func mark(_ image: String, _ frame: CGRect) {
        marks.append(.record(["n": .string(image), "x": .num(frame.minX), "y": .num(frame.minY), "w": .num(frame.width), "h": .num(frame.height)]))
    }
    mutating func badge(_ id: String, emoji: String, _ frame: CGRect) {
        badges.append(.record(["id": .string(id), "emoji": .string(emoji), "x": .num(frame.minX), "y": .num(frame.minY), "w": .num(frame.width), "h": .num(frame.height)]))
    }

    /// Adds them to what the chrome has.
    func join(_ chrome: inout [String: Value]) {
        for (name, more) in [("boxes", boxes), ("parts", parts), ("marks", marks), ("badges", badges)] where !more.isEmpty {
            if case let .list(own)? = chrome[name] { chrome[name] = .list(own + more) } else { chrome[name] = .list(more) }
        }
    }
}

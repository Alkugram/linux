import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// A forum's row in the chat list (ChatListRowsLoomLibrary.addTopicPreview): the topic of the last message with its icon and
/// the message under it, in a grey block that opens the topic while it has unread messages; the other topics after it.
extension ChatListLibrary {
    /// The chat's topics by their last messages, the one of the chat's own last message first; at most five.
    func previewTopics(_ chat: ChatSummary) -> [TopicSummary] {
        guard let message = chat.lastMessage, let topic = SendOptions.Topic(message.object("topic_id")) else { return [] }
        let all = account.topics.latest(chat.id)
        guard let first = all.first(where: { $0.topic == topic }) else { return [] }
        return [first] + all.filter { $0.topic != topic }.prefix(4)
    }

    static let topicFont = LoomShapedFont.systemFont(ofSize: 13)

    /// Changes a forum's row; nothing while its topics are not known (they are asked for once).
    func fillTopics(_ fields: inout [String: Value], _ chat: ChatSummary, pinned: Bool) {
        guard chat.id != account.store.myId, let kind = account.topics.kind(chat.id), let message = chat.lastMessage else { return }
        if case .list(let tags)? = fields["tags"], !tags.isEmpty { return }
        askTopics?(chat.id)
        let topics = previewTopics(chat)
        guard let first = topics.first else { return }
        let supergroup = chat.raw.object("type")?.int("supergroup_id").flatMap { account.store.supergroups[$0] }
        let block = kind == .forum && first.unread > 0 && supergroup?.bool("has_forum_tabs") != true

        // What the badges leave of the row.
        var reserved = 0.0
        if case .string(let badge)? = fields["badge"], !badge.isEmpty { reserved = (fields["badgeWidth"]?.asDouble ?? 20) + 5 } else if pinned { reserved = 20 }
        if chat.unreadMentionCount > 0 { reserved += 24 }
        if chat.unreadReactionCount > 0 { reserved += 24 }
        let width = max(200, Double(rowWidth())) - 27 - reserved - 50, textWidth = max(1, width - 20)

        func icon(_ topic: TopicSummary) -> Value {
            let name = topic.peer == .none ? TopicIcons.spec(topic) : avatars.name(for: topic, account.store, size: 16)
            if name.hasPrefix("emoji:"), let id = Int64(name.dropFirst(6)) { return CustomEmoji.span(id, alt: "", size: 13) }
            return .record(["text": .string("🤡"), "emoji": .string(CustomEmoji.picturePrefix + name)])
        }
        let iconWidth = Double(ChatPaneLibrary.width("🤡", Self.topicFont))
        // The icon is a little wider than its glyph here.
        let title = "  " + ChatHistoryLibrary.oneLine(self.title(first), Self.topicFont, CGFloat(max(10, width - 10 - iconWidth - 8)))
        let titleWidth = iconWidth + Double(ChatPaneLibrary.width(title, Self.topicFont))

        // "Sender: text", or the draft with its word.
        var author = ""
        let isDraft = fields["dateContext"].map { if case .record = $0 { return true } else { return false } } ?? false
        if !isDraft, !ServiceText.isService(message) {
            if message.bool("is_outgoing") { author = strings("ChatList.You") + ": " }
            else if let sender = message.object("sender_id") {
                let name = sender.int("user_id").flatMap { account.store.users[$0] }.map { $0.firstName.isEmpty ? $0.name : $0.firstName }
                    ?? sender.int("chat_id").flatMap { account.store.chats[$0]?.title }
                if let name { author = name + ": " }
            }
        }
        let preview = fields["text"]?.asList ?? []
        var line = author
        for case let .record(span) in preview { line += span["text"]?.asString ?? "" }
        let lineWidth = min(textWidth, Double(ChatPaneLibrary.width(line, Self.topicFont)))

        func spans(active: Bool) -> Value {
            let color: [String: Value] = active ? [:] : ["color": .string("text")]
            func text(_ text: String) -> Value { .record(LoomRecord(color.merging(["text": .string(text)]) { $1 })) }
            let quiet = preview.map { span -> Value in
                guard active, case let .record(fields) = span else { return span }
                return .record(["text": fields["text"] ?? .string(""), "emoji": fields["emoji"] ?? .null])
            }
            return .list([icon(first), text(title), text("\n")] + (author.isEmpty ? [] : [text(author)]) + quiet)
        }
        fields["topics"] = .bool(true)
        fields["topic"] = .string("")
        fields["sender"] = .list([])
        fields["chips"] = spans(active: false)
        fields["chipsActive"] = spans(active: true)
        fields["chipsBlock"] = .bool(block)
        fields["chipsSelectedTruncation"] = .bool(first.peer != .none || supergroup?.bool("has_forum_tabs") == true)
        fields["chipsWidth"] = .double(textWidth)
        fields["chipsTop"] = .double(1)
        fields["chipsMore"] = .list([])
        if block {
            // ChatListTopicBlock.rects: two lines of nearly one width are made equal.
            var widths = [titleWidth, lineWidth]
            if abs(widths[0] - widths[1]) < 40 { widths = Array(repeating: widths.max()!, count: 2) }
            fields["chipsBlockImage"] = .record([
                "name": .string(TopicBlockImage.name(widths.map { $0 + 10 }, color: topicBlockColor)), "width": .double((widths.max() ?? 0) + 10), "height": .double(36), "hitHeight": .double(36),
                "label": .string(self.title(first) + ", " + line),
            ])
        }
        let rest = topics.dropFirst()
        if !rest.isEmpty, width - titleWidth > 40 {
            func more(active: Bool) -> Value {
                .list(rest.flatMap { topic -> [Value] in
                    let name = "  " + self.title(topic) + " "
                    return [icon(topic), topic.unread > 0 && !active ? .record(["text": .string(name), "color": .string("text")]) : .record(["text": .string(name)])]
                })
            }
            fields["chipsMore"] = more(active: false)
            fields["chipsMoreActive"] = more(active: true)
            fields["chipsMoreWidth"] = .double(width - 15 - titleWidth)
            fields["chipsMoreX"] = .double(titleWidth + 6)
            fields["chipsMoreY"] = .double(0)
        }
    }

    /// The unread topic a click on its block opens (`chatList.openTopic`).
    public func unreadTopic(_ key: String) -> (chat: Int64, topic: SendOptions.Topic)? {
        guard let id = Self.chatId(.string(key)), let chat = account.store.chats[id], let first = previewTopics(chat).first else { return nil }
        return (id, first.topic)
    }

    // MARK: New chats of a shared folder

    public static let folderUpdatesKey = "folderUpdates"

    func folderUpdatesRow() -> Value? {
        guard case let .folder(id) = list, let count = newFolderChats?(id), count > 0 else { return nil }
        let title = strings.plural("ChatList.FolderUpdates.Title", count)
        return .record(["id": .string(Self.folderUpdatesKey), "kind": .string("notice"), "folderUpdate": .bool(true), "next": .string(""), "title": .string(title), "titleColor": .string("accent"),
                        "label": .string(title), "fill": .string("background"), "pressFill": .string("grayTransparent"), "height": .double(37)])
    }
}

/// The grey block behind the topic's two lines (ChatListTopicBlock.image): "chatlist-topic-block:<#colour>:<width>;<width>".
public enum TopicBlockImage {
    public static let key = "chatlist-topic-block"

    static func name(_ widths: [Double], color: String) -> String { "\(key):\(color):" + widths.map { "\(Int($0.rounded(.up)))" }.joined(separator: ";") }

    public static func image(_ name: String, scale: Double) -> LoomCGImage? {
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count == 3, let color = RGBA(parts[1]) else { return nil }
        let widths = parts[2].split(separator: ";").compactMap { Double($0) }
        guard widths.count == 2, widths.allSatisfy({ (1...4096).contains($0) }) else { return nil }
        let k = scale, width = widths.max()!, height = 36.0
        guard let canvas = Canvas(width: Int((width * k).rounded()), height: Int((height * k).rounded())) else { return nil }
        // Upside down: the document flips the picture.
        func at(_ x: Double, _ y: Double) -> (Double, Double) { (x * k, (height - y) * k) }
        let path = PathBuilder(), outer = 10.0, inner = 4.0, c = 0.4477
        func move(_ x: Double, _ y: Double) { let p = at(x, y); path.moveTo(p.0, p.1) }
        func line(_ x: Double, _ y: Double) { let p = at(x, y); path.lineTo(p.0, p.1) }
        /// A rounded corner at (x, y), from the side (ax, ay) points away to the side (bx, by) away.
        func corner(_ x: Double, _ y: Double, _ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) {
            line(x + ax, y + ay)
            let p = at(x + ax * c, y + ay * c), q = at(x + bx * c, y + by * c), r = at(x + bx, y + by)
            path.cubicTo(p.0, p.1, q.0, q.1, r.0, r.1)
        }
        let (a, b) = (widths[0], widths[1])
        move(outer, 0)
        corner(a, 0, -outer, 0, 0, outer)
        if a > b {
            let y = 20.0
            corner(a, y, 0, -outer, -outer, 0)
            corner(b, y, inner, 0, 0, inner)
        } else if b > a {
            let y = 16.0
            corner(a, y, 0, -inner, inner, 0)
            corner(b, y, -outer, 0, 0, outer)
        }
        corner(b, height, 0, -outer, -outer, 0)
        corner(0, height, outer, 0, 0, -outer)
        corner(0, 0, 0, outer, outer, 0)
        path.close()
        canvas.fillPath(path, false, color.canvas)
        return LoomCGImage.bgra(canvas.pixels(), width: Int((width * k).rounded()), height: Int((height * k).rounded()))
    }
}

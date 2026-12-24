import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUICore

/// What stands around a message without a bubble (a sticker, a dice, a round video, big emoji): in bubbles its forward line and
/// its reply on plates beside it, without bubbles the name, the forward line and the reply over it and the time at the right
/// (ChatCompactStickerItem, ChatCompactMediaAudioItem's round kind).
extension ChatHistoryLibrary {
    /// What a message has over it in a list, and where its content starts.
    struct ListHead {
        var header: RowHeader?
        var reply: Reply?
        var headerHeight: CGFloat = 0
        var origin: CGPoint
    }

    func listHead(_ message: HistoryMessage, showsName: Bool) -> ListHead? {
        guard message.listed == true else { return nil }
        let room = blockWidth(message, inGroup: true)
        var head = ListHead(header: rowHeader(message, showsName: showsName, media: true, mergedAbove: !showsName, maxWidth: room),
                            reply: replyBlock(message, incoming: true, maxWidth: room),
                            origin: CGPoint(x: listX, y: 6))
        head.headerHeight = head.header.map { $0.height + ($0.name == nil ? 0 : 2) } ?? 0
        head.origin.y += head.headerHeight
        if head.reply != nil { head.origin.y += Reply.contentInset + (head.header?.name == nil ? 0 : 5) }
        return head
    }

    /// Finishes such a row: `content` is the picture's place, `row` what draws it. `round`: a round video's forward line stands
    /// under its reply, a sticker's over it.
    func freeRow(_ message: HistoryMessage, _ head: ListHead?, content: CGRect, _ row: (CGFloat, Value), round: Bool = false) -> (CGFloat, Value) {
        guard let head else { return plates(message, content: content, row, round: round) }
        guard case var .record(fields) = row.1 else { return row }
        if let header = head.header {
            for case let .record(part) in placeHeader(header, message, x: head.origin.x, top: 6, right: nil) { chromeExtras.parts.append(.record(part)) }
        }
        if let reply = head.reply {
            fields["reply"] = placeReply(reply, message, CGRect(x: head.origin.x, y: Reply.top(headerHeight: head.headerHeight) - 4, width: reply.width, height: Reply.height))
        }
        let stamp = bubbleStamp(message), placed = placeStamp(stamp, CGPoint(x: width - stamp.right.width - 12, y: 6))
        chromeExtras.parts += placed.parts
        chromeExtras.marks += placed.marks
        fields["pill"] = .null
        return (max(24, content.maxY + 6), .record(fields))
    }

    /// The plates beside it, of the incoming bubbles' colour (ChatCompactReply.measureSide, bubbleForwardFrame).
    private func plates(_ message: HistoryMessage, content: CGRect, _ row: (CGFloat, Value), round: Bool) -> (CGFloat, Value) {
        guard case var .record(fields) = row.1 else { return row }
        let incoming = message.isIncoming
        let room = incoming ? width - 12 - content.maxX : content.minX - 13
        var height = row.0, forward: RowHeader?
        if room > 40, message.forward != nil {
            // (The plate's text is an incoming one's.)
            var shown = message
            shown.isOutgoing = false
            forward = rowHeader(shown, showsName: false, media: true, mergedAbove: true, maxWidth: min(room - 10, 250))
        }
        let forwardSize = forward?.forward.map { CGSize(width: $0.size.width + 10, height: $0.size.height + 10) }
        var y = content.minY - 1
        if let size = forwardSize, !round { y += size.height - 10 + 7 }
        if room > 40, let reply = replyBlock(message, incoming: incoming, maxWidth: min(max(40, content.width - 22), room - 6), side: true) {
            let top = y + 4 + (forwardSize != nil && !round ? 6 : 0)
            let frame = CGRect(x: incoming ? content.maxX + 6 : content.minX - 6 - reply.width, y: top, width: reply.width, height: Reply.height)
            if case var .record(plate) = placeReply(reply, message, frame) {
                plate["outer"] = .string(palette["bubbleBackground_incoming"].hex)
                plate["radius"] = .num(5)
                fields["reply"] = .record(plate)
            }
            height = max(height, 48, frame.maxY + 2)
            if round { y = max(content.minY, frame.maxY + 7) }
        } else if round {
            y = content.minY
        }
        if let forward, let size = forwardSize {
            let frame = CGRect(x: incoming ? content.maxX : content.minX - size.width, y: round ? y : content.minY - 1, width: size.width, height: size.height)
            chromeExtras.boxes.append(.record(["x": .num(frame.minX), "y": .num(frame.minY), "w": .num(frame.width), "h": .num(frame.height),
                                               "r": .num(5), "c": .string(palette["bubbleBackground_incoming"].hex)]))
            chromeExtras.parts += placeHeader(forward, message, x: frame.minX + 5, top: frame.minY + 8, right: frame.maxX)
        }
        return (height, .record(fields))
    }
}

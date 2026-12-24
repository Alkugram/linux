import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// ChatCompactTodoCard + ChatLoomDrawnTodo.
extension ChatHistoryLibrary {
    /// The title in 13 medium, "Checklist" or "Group Checklist" in 12 grey, one row per task (the text 46 in, the mark 13
    /// in, a hairline under it; in a group list also who did it, with their picture over the mark's right edge), and how
    /// many are done, centred.
    /// Clicks: "todo:<chat>:<message>:<task id>".
    func checklistRow(_ message: HistoryMessage, _ context: MediaRowContext, _ list: Checklist) -> (CGFloat, Value) {
        let incoming = message.isIncoming
        let side = incoming ? "incoming" : "outgoing"
        let key = "\(message.chatId):\(message.id)"
        let textColor = palette["textBubble_\(side)"], gray = palette["grayTextBubble_\(side)"], activity = palette["webPreviewActivityBubble_\(side)"]
        let width = min(cardBlockWidth(message, context), 320)
        let inner: CGFloat = 7, leftOption: CGFloat = 46, between: CGFloat = 5
        let smallFont = LoomShapedFont.systemFont(ofSize: 12)
        let canFinish = list.isGroup || message.isOutgoing

        func styled(_ id: String, _ value: TDObject?, _ font: LoomShapedFont, _ maxWidth: CGFloat, strike: Bool = false) -> HostTexts.Shaped {
            var pieces = MessageText(palette: palette, incoming: incoming, font: font, copyLabel: "").pieces(value?.string("text") ?? "", entities: value?.objects("entities") ?? [], revealed: true)
            if strike { for index in pieces.indices { pieces[index].strike = true } }
            return texts.shape("\(id)\(key)", pieces.isEmpty ? [TextPiece(" ", font, textColor)] : pieces, maxWidth: maxWidth)
        }
        let title = styled("klq", list.title, nameFont, width - 11)
        let kind = list.isGroup ? strings("Chat.Message.Todo.Title.Group", fallback: "Group Checklist") : strings("Chat.Message.Todo.Title.Single", fallback: "Checklist")
        let type = texts.shape("klt\(key)", [TextPiece(kind, smallFont, gray)], maxWidth: width - 11)
        let names = list.tasks.map { styled("klo\($0.id):", $0.text, bodyFont, width - leftOption, strike: !canFinish && $0.isDone) }
        let authors = list.tasks.map { task -> HostTexts.Shaped? in
            guard list.isGroup, let by = task.completedBy else { return nil }
            let name = ServiceText.context.name(by)
            return name.isEmpty ? nil : texts.shape("kla\(key):\(task.id)", [TextPiece(Self.oneLine(name, LoomShapedFont.systemFont(ofSize: 11), width - leftOption), LoomShapedFont.systemFont(ofSize: 11), gray)], maxWidth: width)
        }
        let heights = names.map { 10 + $0.size.height + between }
        let total = texts.shape("klv\(key)", [TextPiece(ServiceText.fill(strings("Chat.Message.Todo.Total", fallback: "%1$@ of %2$@ completed"),
                                                                        [ServiceText.Piece("\(list.done)"), ServiceText.Piece("\(list.tasks.count)")]).map(\.text).joined(), smallFont, gray)], maxWidth: width - 11)
        let height = title.size.height + inner + type.size.height + inner + heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * between + inner + total.size.height
        // The last line is centred in the bubble's inside (the content and 6 on the tail side).
        let lastWidth = (width + 28 - 6 + total.size.width) / 2 - 11

        return cardBubble(message, context, contentWidth: width, contentHeight: height, lastLine: lastWidth) { origin, bubble, d in
            let x0 = bubble.minX + (incoming ? 6 : 0), w = bubble.width - 6
            func links(_ text: HostTexts.Shaped, _ x: CGFloat, _ y: CGFloat) {
                for link in text.links { pendingHits.append(HistoryHit(rect: link.rect.offsetBy(dx: x, dy: y), target: link.target)) }
            }
            var y = origin.y
            d.text(title, origin.x, y)
            links(title, origin.x, y)
            y += title.size.height + inner
            d.text(type, origin.x, y)
            y += type.size.height + inner
            for (index, task) in list.tasks.enumerated() {
                let h = heights[index], name = names[index], top = y - (index > 0 ? between : 0)
                let nameY = top + ((h - name.size.height) / 2).rounded() + (authors[index] != nil ? -8 : 0)
                d.box(CGRect(x: x0 + leftOption, y: top + h - 1, width: w - leftOption, height: 1), gray.withAlpha(0.2))
                let mark = CGRect(x: x0 + 13, y: top + ((h - 22) / 2).rounded(), width: 22, height: 22)
                if canFinish {
                    if let by = task.completedBy, list.isGroup {
                        d.image(avatarName(by, size: 17), CGRect(x: x0 + 23, y: top + ((h - 17) / 2).rounded(), width: 17, height: 17))
                    }
                    d.image(task.isDone ? "media:cards:chosen:\(activity.hex):ring" : "media:cards:ring:\(gray.withAlpha(0.3).hex)", mark)
                } else if task.isDone {
                    d.image("media:cards:check:\(activity.hex)", mark.insetBy(dx: 5, dy: 5))
                } else {
                    d.box(mark.insetBy(dx: 8, dy: 8), activity, radius: 3)
                }
                d.text(name, x0 + leftOption, nameY)
                links(name, x0 + leftOption, nameY)
                if let author = authors[index] { d.text(author, x0 + leftOption, nameY + name.size.height) }
                pendingHits.append(HistoryHit(rect: CGRect(x: x0, y: top, width: w, height: h), target: "todo:\(key):\(task.id)"))
                y += h + between
            }
            y += inner - between
            d.text(total, x0 + ((w - total.size.width) / 2).rounded(.down), y)
        }
    }
}

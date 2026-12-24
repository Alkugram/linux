import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUICore

/// The buttons under a bot's message (ReplyMarkupNode and ChatCompactChromeMarkup.swift), in a row of their own under
/// the message's last one, drawn by the Mac's chat.history.drawn.markup.loom.
enum HistoryMarkup {
    static let buttonHeight: CGFloat = 34
    static let padding: CGFloat = 2
    static let inset: CGFloat = 4
    static let radius: CGFloat = 5
    static let outerRadius: CGFloat = 12

    /// The Mac's corner icon for a button.
    static func icon(_ action: ReplyMarkup.Action, stars: Bool) -> (name: String, size: CGSize)? {
        switch action {
        case .url, .login: return ("url", CGSize(width: 8, height: 8))
        case .pay: return stars ? nil : ("invoice", CGSize(width: 13, height: 9))
        case .switchInline: return ("share", CGSize(width: 10, height: 10))
        case .user: return ("profile", CGSize(width: 10, height: 10))
        case .webApp: return ("web", CGSize(width: 10, height: 10))
        case .copy: return ("copy", CGSize(width: 8, height: 8))
        default: return nil
        }
    }

    /// The button's place in the row: `floor(width / n)` each, the last takes the rest.
    static func frames(_ rows: [Int], width: CGFloat, x: CGFloat, y: CGFloat, scale: CGFloat) -> [[CGRect]] {
        rows.enumerated().map { index, count in
            let single = floor((width - padding * CGFloat(count - 1)) / CGFloat(count) * scale) / scale
            return (0..<count).map { column in
                let left = CGFloat(column) * (single + padding)
                return CGRect(x: x + left, y: y + CGFloat(index) * (buttonHeight + padding), width: column == count - 1 ? width - left : single, height: buttonHeight)
            }
        }
    }

    static func height(_ rows: Int) -> CGFloat { CGFloat(rows) * buttonHeight + CGFloat(rows - 1) * padding }

    /// "markup:<message>:<row>:<column>", a button's click target.
    static func parse(_ target: String) -> (message: Int64, row: Int, column: Int)? {
        let parts = target.split(separator: ":")
        guard parts.count == 4, parts[0] == "markup", let message = Int64(parts[1]), let row = Int(parts[2]), let column = Int(parts[3]) else { return nil }
        return (message, row, column)
    }
}

extension ChatHistoryLibrary {
    static let markupFont = LoomShapedFont.systemFont(ofSize: 12, weight: .semibold)

    /// Text bubbles with buttons are as wide as they may get when their text is shorter than 200 points
    /// (ChatCompactRowGeometry `widensForMarkup`).
    func markupWidth(_ message: HistoryMessage, text: CGFloat, block: CGFloat) -> CGFloat {
        (message.markupJSON != nil || suggestionMarkup(message) != nil) && text < 200 ? block + 28 : 0
    }

    /// Adds the buttons' row under the message's last row, as wide as its bubble.
    func appendMarkup(_ message: HistoryMessage, to rows: inout [Value]) {
        guard message.delivery == .sent, thread?.scheduled != true else { return }
        let suggested = suggestionMarkup(message)
        guard let markup = suggested?.markup ?? (message.markupJSON == nil ? nil : message.inlineMarkup), !markup.rows.isEmpty else { return }
        let above = self.rows(forMessage: message.id).last.flatMap { presentations[$0] }
        var x: CGFloat = 0, w: CGFloat = 0, bubble = true
        if case let .record(fields)? = above {
            x = CGFloat(fields["x"]?.asDouble ?? 0)
            w = CGFloat(fields["w"]?.asDouble ?? 0)
        }
        if w <= 0 { // big emoji and stickers have no bubble
            bubble = false
            w = min(210, width - 26)
            x = message.isIncoming ? 13 : width - 13 - w
        } else {
            w -= 6 // the tail's side
            if message.isIncoming { x += 6 }
        }
        let k = key("m\(message.id)mk")
        let paid = (message.content?.int("receipt_message_id") ?? 0) != 0
        let stars = message.content?.string("currency") == "XTR"
        let frames = HistoryMarkup.frames(markup.rows.map(\.count), width: w, x: x, y: 2, scale: CGFloat(scale))
        let last = markup.rows.count - 1, outer = bubble ? HistoryMarkup.outerRadius : HistoryMarkup.radius
        var buttons: [Value] = [], titles: [Value] = []
        for (r, row) in markup.rows.enumerated() {
            for (c, button) in row.enumerated() {
                let frame = frames[r][c]
                let fill: RGBA, ink: RGBA
                switch button.style {
                case .normal: (fill, ink) = overWallpaper ? (serviceFill, serviceText) : (palette["grayForeground"], palette["text"])
                case .primary, .danger, .success:
                    fill = palette[button.style == .primary ? "accent" : button.style == .danger ? "redUI" : "greenUI"]
                    ink = (max(fill.r, fill.g, fill.b) + min(fill.r, fill.g, fill.b)) / 2 > 0.8 ? RGBA(0, 0, 0) : RGBA(1, 1, 1)
                }
                let name = paid && button.action == .pay ? strings("Message.ReplyActionButtonShowReceipt", fallback: "Show Receipt") : button.text
                var pieces = [TextPiece(Self.oneLine(name, Self.markupFont, max(10, frame.width - 8 - (button.emoji == nil ? 0 : 20))), Self.markupFont, ink)]
                if let emoji = button.emoji { pieces.insert(TextPiece("🤡 ", Self.markupFont, ink, emoji: CustomEmoji.name(emoji, alt: "🤡")), at: 0) }
                if let suggested { pieces.insert(TextPiece("🤡", Self.markupFont, ink, emoji: CustomEmoji.picturePrefix + "markup:\(ink.hex):" + suggested.actions[r][c].icon), at: 0); pieces.insert(TextPiece("  ", Self.markupFont, ink), at: 1) }
                let title = texts.shape("mk\(message.chatId):\(message.id):\(r):\(c)", pieces, maxWidth: 10_000)
                var record: [String: Value] = [
                    "k": .string("markupButton"), "i": .string("mk\(r)_\(c)"), "textIndex": .num(Double(titles.count)),
                    "x": .num(frame.minX), "y": .num(frame.minY), "w": .num(frame.width), "h": .num(frame.height), "r": .num(HistoryMarkup.radius),
                    "c": .string((button.style == .normal ? fill : fill.withAlpha(0.8)).hex),
                    "tx": .num(((frame.width - title.size.width) / 2).rounded()), "ty": .num(((frame.height - title.size.height) / 2).rounded()),
                ]
                let left = r == last && c == 0, right = r == last && c == row.count - 1
                if left || right {
                    record["u"] = .bool(true)
                    record["tl"] = .num(HistoryMarkup.radius); record["tr"] = .num(HistoryMarkup.radius)
                    record["bl"] = .num(left ? outer : HistoryMarkup.radius); record["br"] = .num(right ? outer : HistoryMarkup.radius)
                }
                if let icon = HistoryMarkup.icon(button.action, stars: stars) {
                    record["icon"] = .string("markup:\(ink.hex):\(icon.name)")
                    record["iw"] = .num(icon.size.width); record["ih"] = .num(icon.size.height)
                }
                titles.append(title.spans)
                buttons.append(.record(record))
                pendingHits.append(HistoryHit(rect: frame, target: suggested.map { "suggest:\(message.id):" + $0.actions[r][c].rawValue } ?? "markup:\(message.id):\(r):\(c)"))
            }
        }
        let height = HistoryMarkup.height(markup.rows.count) + HistoryMarkup.inset
        put(k, .record([
            "x": .num(x), "y": .num(2), "w": .num(w), "h": .num(height - 4), "list": .bool(true), "hb": .bool(true), "text": .list([]), "tf": .null,
            "time": .list([]), "dx": .num(0), "dy": .num(0), "parts": .list([]), "boxes": .list([]), "marks": .list([]), "reactions": .list([]),
            "x5": .list(buttons), "x5t": .list(titles), "dim": .bool(message.isDimmed),
        ]))
        rows.append(row(k, height))
    }
}

extension AppTheme {
    /// "markup:<colour>:<icon>": a button's corner icon in the colour of its text.
    public func markupIcon(_ name: String) -> LoomCGImage? {
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count == 3, let color = RGBA(parts[1]), var icon = icons.pixels("icon.markup." + (parts[2] == "webapp" ? "web" : parts[2])) else { return nil }
                for i in stride(from: 0, to: icon.pixels.count, by: 4) {
            let alpha = Double(icon.pixels[i + 3]) / 255 * color.a
            for (offset, value) in [color.b, color.g, color.r, 1].enumerated() { icon.pixels[i + offset] = UInt8((value * alpha * 255).rounded()) }
        }
        return LoomCGImage.bgra(icon.pixels, width: icon.width, height: icon.height)
    }
}

import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUICore
import TDClient

/// The buttons under a post suggested to a channel.
public enum SuggestedPostAction: String {
    case approve, decline, offer

    var icon: String { self == .approve ? "suggestApprove" : self == .decline ? "suggestDecline" : "suggestEdit" }

    /// "suggest:<message>:<action>", a button's click target.
    public static func parse(_ target: String) -> (message: Int64, action: SuggestedPostAction)? {
        let parts = target.split(separator: ":").map(String.init)
        guard parts.count == 3, parts[0] == "suggest", let id = Int64(parts[1]), let action = SuggestedPostAction(rawValue: parts[2]) else { return nil }
        return (id, action)
    }
}

/// A suggested post in the history, as the Mac's: its terms in a card over the message (SuggestpostHeader,
/// ChatCompactServiceCardItem) and, while nobody has decided, its buttons under it (SuggestedPostMessageAttribute.replyMarkup).
extension ChatHistoryLibrary {
    func suggestionMarkup(_ message: HistoryMessage) -> (markup: ReplyMarkup, actions: [[SuggestedPostAction]])? {
        guard let post = message.suggestedPost, post.state == .pending, message.deletedAt == nil else { return nil }
        var actions: [[SuggestedPostAction]] = [[.decline, .approve].filter { $0 == .approve ? post.canApprove : post.canDecline }, [.offer]]
        actions.removeAll(where: \.isEmpty)
        return (ReplyMarkup(rows: actions.map { row in
            row.map { action in
                let text: String
                switch action {
                case .approve: text = strings("Chat.Message.Suggest.Markup.Approve", fallback: "Approve")
                case .decline: text = strings("Chat.Message.Suggest.Markup.Decline", fallback: "Decline")
                case .offer: text = message.isIncoming ? strings("Chat.Message.Suggest.Markup.SuggestChanges", fallback: "Suggest Changes") : strings("Chat.Message.Suggest.Markup.Edit", fallback: "Edit")
                }
                return ReplyMarkup.Button(text: text, action: .disabled)
            }
        }), actions)
    }

    func appendSuggestionTerms(_ message: HistoryMessage, to rows: inout [Value]) {
        guard let post = message.suggestedPost, !message.isService else { return }
        let id = "sp\(message.chatId):\(message.id)", cardWidth: CGFloat = 160
        let normal = LoomShapedFont.systemFont(ofSize: 13), medium = LoomShapedFont.systemFont(ofSize: 13, weight: .medium)
        // (The Russian pack says "you" for both.)
        var theirs = strings("Chat.Service.SuggestPost.Header.Title", fallback: "%@ suggest to post this message.")
        if !theirs.contains("%@") { theirs = strings("AlkuGram.Suggest.Header", fallback: "%@ suggests a post.") }
        let who = message.isIncoming ? theirs.replacingFirst("%@", with: suggester(message))
            : strings("Chat.Service.SuggestPost.Header.Title.You", fallback: "You suggest to post this message.")
        let header = texts.shape(id, [TextPiece(who.replacingOccurrences(of: "**", with: ""), medium, serviceText)], maxWidth: 140, centered: true)
        let price = post.terms.isFree ? strings("Chat.Service.SuggestPost.Header.Price.Free", fallback: "Free") : ServiceText.price(post.terms.price.map { TDObject($0) })
        let time = post.terms.date == 0 ? strings("Chat.Service.SuggestPost.Header.Time.Anytime", fallback: "Anytime") : cardDate(post.terms.date)
        let lines = [("Price", price), ("Time", time)].map { name, value in
            (texts.shape(id + name, [TextPiece(strings("Chat.Service.SuggestPost.Header.Label." + name, fallback: name), normal, serviceText.withAlpha(0.7 * serviceText.a))], maxWidth: 100),
             texts.shape(id + name + "v", [TextPiece(value, medium, serviceText)], maxWidth: 110))
        }
        let left = lines.map(\.0.size.width).max() ?? 0, right = lines.map(\.1.size.width).max() ?? 0
        let top: CGFloat = palette.bubbled ? 6 : 12
        let height = 5 + header.size.height + 5 + lines.reduce(0) { $0 + max($1.0.size.height, $1.1.size.height) + 6 } + 4
        let x = floor((width - cardWidth) / 2) + topicRoom / 2
        func text(_ key: String, _ shaped: HostTexts.Shaped, _ x: CGFloat, _ y: CGFloat) -> Value {
            .record(["t": .string("text"), "k": .string(key), "s": shaped.spans, "x": .num(x), "y": .num(y)])
        }
        var layers: [Value] = [
            .record(["t": .string("fill"), "k": .string("fill"), "x": .num(x), "y": .num(top), "w": .num(cardWidth), "h": .num(height), "c": .string(serviceFill.hex), "r": .num(20)]),
            text("header", header, x + floor((cardWidth - header.size.width) / 2), top + 5),
        ]
        let column = x + floor((cardWidth - left - 6 - right) / 2)
        var y = top + 5 + header.size.height + 5
        for (index, line) in lines.enumerated() {
            layers.append(text("name\(index)", line.0, column + left - line.0.size.width, y))
            layers.append(text("value\(index)", line.1, column + left + 6, y))
            y += max(line.0.size.height, line.1.size.height) + 6
        }
        let k = key("m\(message.id)sp")
        presentations[k] = .record(["svc": .bool(true), "kind": .string("service"), "layers": .list(layers)])
        rows.append(row(k, top + height + (palette.bubbled ? 9 : 6)))
    }

    /// The channel for its own words, else the one who wrote.
    private func suggester(_ message: HistoryMessage) -> String {
        message.senderUserId.flatMap { account.store.users[$0]?.name } ?? account.store.chats[message.senderId]?.title ?? account.store.chats[message.chatId]?.title ?? ""
    }

    private func cardDate(_ seconds: Int) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: strings.language)
        format.setLocalizedDateFormatFromTemplate("MMMdjmm")
        return format.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }
}

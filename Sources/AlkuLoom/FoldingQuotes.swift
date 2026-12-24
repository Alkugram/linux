import AlkuCore
import AlkuTheme
import Foundation
import LoomUICore

/// Long quotes in messages that fold to three lines and open on a click (FoldingTextView), and the quotes' colours.
extension ChatHistoryLibrary {
    /// TelegramChatColors.blockColor: the colours of the message's author (of a forwarded one, its first author) in an
    /// incoming bubble of a coloured theme; else the theme's one colour, dashed when the author chose several.
    func quoteTones(_ message: HistoryMessage, incoming: Bool) -> BarTones {
        let own = nameTones(message.forward.map { $0.userId ?? $0.chatId ?? 0 } ?? message.senderId)
        if incoming, !palette.isMonochrome, let own { return own }
        let color = palette["chatReplyTitleBubble_\(incoming ? "incoming" : "outgoing")"]
        return BarTones(main: color, secondary: own?.secondary == nil ? nil : color.withAlpha(0.2), tertiary: own?.tertiary == nil ? nil : color.withAlpha(0.2))
    }

    /// A message's text style in the history: the quotes in its author's colours, folding.
    func messageText(_ message: HistoryMessage, incoming: Bool, font: LoomShapedFont) -> MessageText {
        var style = MessageText(palette: palette, incoming: incoming, font: font, copyLabel: strings("Context.Copy"))
        style.quote = quoteTones(message, incoming: incoming)
        style.openQuotes = openQuotes["\(message.chatId):\(message.id)"] ?? []
        style.strokesLinks = palette.bubbled || style.link == style.text
        style.strokesAllLinks = MessageText.strokesAll(message)
        style.date = { [weak self] in self?.writtenDate($0) }
        style.codeTones = CodeTones(palette: palette, incoming: incoming)
        return style
    }

    /// What a click on a message text's place does: the message's own spoilers and quotes are named with it.
    static func textTarget(_ target: String, _ message: HistoryMessage) -> String {
        if target == "spoiler" { return "spoiler:\(message.chatId):\(message.id)" }
        if target.hasPrefix("quote:") { return "quote:\(message.chatId):\(message.id):" + target.dropFirst(6) }
        if target.hasPrefix("date:") { return "date:\(message.chatId):\(message.id):" + target.dropFirst(5) }
        return target
    }

    /// Opens or closes a quote ("<chat>:<message>:<quote>", after "quote:").
    public func toggleQuote(_ value: String) {
        let ids = value.split(separator: ":")
        guard ids.count == 3, let index = Int(ids[2]) else { return }
        openQuotes["\(ids[0]):\(ids[1])", default: []].formSymmetricDifference([index])
        setNeedsUpdate()
    }
}

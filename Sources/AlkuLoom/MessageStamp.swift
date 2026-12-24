import AlkuCore
import AlkuTheme
import Foundation

/// The words before a message's time (ChatCompactChromeEdit, ChatCompactAlkuGram.alkuGramMarked).
extension ChatHistoryLibrary {
    /// "✏️ edited 🗑 #56 · 12:30": the edited mark (with AlkuGram's pencil when its setting is on), the mark of a
    /// message its sender deleted, the number, the time.
    func stampText(_ message: HistoryMessage) -> String {
        var stamp = Self.time(message.date)
        let settings = LocalSettings.shared
        // TDLib's ids of server messages are the server's own, shifted.
        if settings.bool("alkugram.showMessageIds"), message.id > 0, message.id % (1 << 20) == 0 { stamp = "#\(message.id >> 20) · " + stamp }
        if settings.bool("alkugram.showDeletedMark"), message.deletedAt != nil { stamp = "🗑 " + stamp }
        if showsEdited(message) {
            stamp = (settings.bool("alkugram.showEditedMark") ? "✏️ " : "") + strings("Chat.Message.edited", fallback: "edited") + " " + stamp
        }
        return stamp
    }

    /// Not in the chat with oneself, among scheduled messages or in Recent Actions. TDLib leaves the date out of
    /// messages whose edit is hidden.
    func showsEdited(_ message: HistoryMessage) -> Bool {
        message.editDate > 0 && thread?.scheduled != true && thread?.log != true && !isSaved(message.chatId)
    }

    /// An album is edited since the first of its messages was.
    static func editDate(_ group: [HistoryMessage]) -> Int { group.map(\.editDate).filter { $0 > 0 }.min() ?? 0 }
}

extension HistoryMessage {
    /// A message its sender deleted, kept on this device, is drawn dimmed (ChatCompactChrome.alkuGramDims).
    var isDimmed: Bool { deletedAt != nil && LocalSettings.shared.bool("alkugram.dimDeletedMessages") }
}

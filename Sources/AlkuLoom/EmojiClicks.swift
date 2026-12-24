import AlkuCore
import Foundation
import TDClient

/// Emoji that answer a click (EmojiScreenEffect.addAnimation): in a private chat, a click on a single big emoji plays its
/// effect over the chat, and the other side sees it too. Only the user's own click asks TDLib for it
/// (`clickAnimatedEmojiMessage`, which tells the other side); Ghost Mode and the like hold that back (PrivacyGate), and shots
/// and demo mode never send it.
extension MessageEffects {
    /// Effects at once over one message, and the least time between two.
    static let most = 5, pause = 0.2

    /// Whether a click on the message does something: private chats that are not secret.
    static func answersClick(_ message: HistoryMessage, account: Account) -> Bool {
        message.contentType == "messageAnimatedEmoji" && message.delivery == .sent && account.store.chats[message.chatId]?.type == "chatTypePrivate"
    }

    /// A click on "animoji:<chat>:<message>".
    public func tapEmoji(_ target: String) -> Bool {
        guard target.hasPrefix("animoji:") else { return false }
        let ids = target.split(separator: ":").dropFirst().compactMap { Int64($0) }
        guard ids.count == 2, let message = account.history.messages(ids[0]).first(where: { $0.id == ids[1] }), Self.answersClick(message, account: account), mayStart(message) else { return true }
        lastEmoji[message.id] = now()
        guard history.loadsFromServer else {
            if let path = ChatHistoryLibrary.demoClip("sticker.tgs") { start(message, path: path, isEmoji: true) }
            return true
        }
        let emoji = message.content?.string("emoji") ?? ""
        account.client.send(TDObject("clickAnimatedEmojiMessage", ["chat_id": message.chatId, "message_id": message.id])) { [weak self] sticker in
            guard let self else { return }
            if sticker.type == "sticker" { self.answers[emoji] = sticker }
            // Held back: the effect this emoji had before is still shown here.
            guard let sticker = sticker.type == "sticker" ? sticker : self.answers[emoji] else { return }
            self.playEmoji(message, sticker)
        }
        return true
    }

    /// updateAnimatedEmojiMessageClicked: the other side clicked. Once the effect plays here they are told it is seen.
    public func clicked(_ update: TDObject) {
        guard update.type == "updateAnimatedEmojiMessageClicked", let chat = update.int("chat_id"), chat == history.chatId, let id = update.int("message_id"), let sticker = update.object("sticker"),
              let message = account.history.messages(chat).first(where: { $0.id == id }), Self.answersClick(message, account: account), mayStart(message) else { return }
        lastEmoji[id] = now()
        let emoji = message.content?.string("emoji") ?? ""
        playEmoji(message, sticker) { [weak self] in
            self?.account.client.send(TDObject("sendChatAction", ["chat_id": chat, "action": ["@type": "chatActionWatchingAnimations", "emoji": emoji] as [String: Any]]))
        }
    }

    private func mayStart(_ message: HistoryMessage) -> Bool {
        guard PowerSaving.allows("emoji_effects"), LocalSettings.shared.bool("general.bigEmoji") else { return false }
        if let last = lastEmoji[message.id], abs(now().timeIntervalSince(last)) < Self.pause { return false }
        return playing.filter { $0.message == message.id }.count < Self.most
    }

    private func playEmoji(_ message: HistoryMessage, _ sticker: TDObject, played: (() -> Void)? = nil) {
        guard let file = sticker.object("sticker"), let id = file.int("id") else { return }
        func play(_ path: String) {
            // The chat may have been left while the file came.
            guard history.chatId == message.chatId else { return }
            start(message, path: path, isEmoji: true)
            played?()
        }
        if let path = history.animationPath(file) { return play(path) }
        account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 16, "offset": 0, "limit": 0, "synchronous": true])) { file in
            if let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), !path.isEmpty { play(path) }
        }
    }
}

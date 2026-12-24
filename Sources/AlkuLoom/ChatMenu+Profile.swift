import AlkuCore
import Foundation

/// What the profile's buttons need from the chat menu (branch mac3-profile): Mute and Unmute as the menu does them
/// (setChatNotificationSettings, or locally in demo mode), and the menu's confirmed actions (Leave, Delete, Clear…)
/// for a chat other than the open one.
extension ChatMenuController {
    /// Mutes the chat for good (the profile's Mute) or unmutes it.
    public func setMuted(_ chatId: Int64, _ muted: Bool) {
        setMute(chatId, seconds: muted ? Int(Int32.max) : 0)
    }

    /// Runs a chat menu item for a chat, with the menu's confirmation (Leave, Delete chat, Clear history…) at `point`.
    public func perform(_ item: String, chat chatId: Int64, at point: CGPoint, in bounds: CGSize) {
        guard let chat = account.store.chats[chatId] else { log("chat menu \(item): chat \(chatId) is not known"); return }
        pick(item, info: describe(chat), chatId: chatId, at: point, in: bounds)
    }
}

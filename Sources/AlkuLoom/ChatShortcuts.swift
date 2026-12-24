import AlkuCore
import Foundation
import TDClient

/// The chat's keys and the double click (Settings ▸ General, Keyboard Shortcuts).
extension ChatActions {
    private func mayEdit(_ message: HistoryMessage) async -> Bool {
        guard loadsFromServer else { return message.contentType == "messageText" }
        return (try? await account.client.request(TDObject("getMessageProperties", ["chat_id": message.chatId, "message_id": message.id])))?.bool("can_be_edited") ?? false
    }

    /// What a double click does to a message: "reply", "edit", "forward" or "react" (the quick reaction). True when it did.
    @discardableResult
    public func doubleClicked(_ id: Int64, _ action: String) -> Bool {
        guard selected == nil, pane.editing == nil, let chatId = history.chatId,
              let message = account.history.messages(chatId).first(where: { $0.id == id }), !message.isService, message.deletedAt == nil else { return false }
        switch action {
        case "edit":
            guard message.isOutgoing else { return false }
            Task { @MainActor [weak self] in if let self, await self.mayEdit(message) { self.pane.setEdit(message.id) } }
        case "forward": perform("forward", message: message)
        case "react":
            let key = account.store.latest["updateDefaultReactionType"]?.object("reaction_type").flatMap(MessageReactions.key) ?? "❤"
            react(key, big: false, chosen: message.reactions.contains { $0.key == key && $0.chosen }, message: message)
        default: pane.setReply(message.id)
        }
        return true
    }
}

extension ChatPaneLibrary {
    /// Ctrl+↑ and Ctrl+↓: the reply goes to the message before or after the one replied to; past the newest the reply ends.
    /// The message now replied to, nil when there is none.
    public func stepReply(older: Bool) -> Int64? {
        let messages = shownMessages().filter { !$0.isService && $0.deletedAt == nil }
        guard let index = replyTo.flatMap({ id in messages.firstIndex { $0.id == id } }) else {
            guard older, let last = messages.last else { return nil }
            setReply(last.id)
            return last.id
        }
        let next = index + (older ? -1 : 1)
        guard next >= 0 else { return messages[index].id }
        guard next < messages.count else { setReply(nil); return nil }
        setReply(messages[next].id)
        return messages[next].id
    }
}

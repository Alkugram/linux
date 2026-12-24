import AlkuCore
import Foundation
import TDClient

/// Marks tasks of checklists in the history as done and not done (ChatTodoActions.markCompleted on the Mac).
public final class HistoryChecklists {
    let account: Account
    let strings: Strings
    let modals: ModalHost
    private var sending: Set<String> = []

    public init(account: Account, strings: Strings, modals: ModalHost) {
        self.account = account
        self.strings = strings
        self.modals = modals
    }

    /// A click on "todo:<chat>:<message>:<task id>"; false for other targets.
    @discardableResult
    public func tap(_ target: String) -> Bool {
        guard target.hasPrefix("todo:") else { return false }
        let parts = target.split(separator: ":").map(String.init)
        guard parts.count == 4, let chat = Int64(parts[1]), let id = Int64(parts[2]), let taskId = Int(parts[3]),
              let message = account.history.messages(chat).first(where: { $0.id == id }), message.delivery == .sent, message.deletedAt == nil,
              let list = message.checklist, let task = list.tasks.first(where: { $0.id == taskId }) else { return true }
        if let text = restriction(message, list) {
            modals.toast(text)
            return true
        }
        guard sending.insert(target).inserted else { return true }
        // The change comes back as updateMessageContent.
        account.client.send(TDObject("markChecklistTasksAsDone", ["chat_id": chat, "message_id": id, "marked_as_done_task_ids": task.isDone ? [] : [taskId],
                                                                 "marked_as_not_done_task_ids": task.isDone ? [taskId] : []])) { [weak self] result in
            self?.sending.remove(target)
            if result.type == "error" { self?.modals.toast(result.string("message") ?? "") }
        }
        return true
    }

    /// Why the user cannot mark tasks, in the Mac's words; nil when they can.
    func restriction(_ message: HistoryMessage, _ list: Checklist) -> String? {
        if message.forward != nil { return strings("Chat.Message.Todo.EditForwardedError", fallback: "You can't edit forwarded checklist.") }
        if !list.isGroup, !message.isOutgoing {
            return strings("Chat.Message.Todo.EditRestrictedError", fallback: "%1$@ has restricted others from editing this checklist.")
                .replacingOccurrences(of: "%1$@", with: ServiceText.context.name(message.senderId))
        }
        guard account.store.myId.flatMap({ account.store.users[$0]?.isPremium }) == true, list.canMark else {
            return strings("Chat.Message.Todo.CompletePremium", fallback: "Completing checklists is available to Premium users.")
        }
        return nil
    }
}

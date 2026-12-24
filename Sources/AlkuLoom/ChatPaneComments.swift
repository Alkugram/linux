import AlkuCore
import Foundation
import TDClient

/// TDLib leaves `reply_info` out of a channel's posts while it knows too little of the discussion group to say that it can be
/// read (MessagesManager::is_visible_message_reply_info), and says nothing about the posts once it knows more: they stood
/// without their comments until the channel was opened again after the group. So they are read once more when the group's or
/// the channel's data comes.
extension ChatPaneLibrary {
    /// The open channel's discussion group, a supergroup.
    private func discussionGroup(_ chat: ChatSummary) -> Int64? {
        guard isBroadcast(chat), let linked = supergroupId(chat).flatMap({ extras.supergroups[$0] })?.int("linked_chat_id"), linked != 0 else { return nil }
        return account.store.chats[linked].flatMap(supergroupId) ?? (-1_000_000_000_000 - linked)
    }

    /// `supergroup`: whose data came.
    func refreshComments(after supergroup: Int64) {
        guard let chat = chatObject(chatId), let group = discussionGroup(chat), supergroup == group || supergroup == supergroupId(chat) else { return }
        let posts = account.history.messages(chat.id).filter { $0.channelPost == true && $0.id % (1 << 20) == 0 && $0.channel != nil && $0.channel?.replies == nil }
        guard !posts.isEmpty else { return }
        account.client.send(TDObject("getMessages", ["chat_id": chat.id, "message_ids": posts.suffix(100).map(\.id)])) { [weak self] result in
            for message in result.objects("messages") {
                guard let id = message.int("id"), let info = message.object("interaction_info"), info.object("reply_info") != nil else { continue }
                self?.account.history.apply(TDObject("updateMessageInteractionInfo", ["chat_id": chat.id, "message_id": id, "interaction_info": info.fields]))
            }
        }
    }
}

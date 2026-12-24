import AlkuCore
import Foundation
import TDClient

extension DemoServer {
    /// Demo mode's answers for the message menu: who read a message and who reacted, the chats forwarded to lately, and
    /// forwarding, which puts the messages into the other chat.
    public func installMenu() {
        func found(_ request: TDObject) -> HistoryMessage? {
            attached?.history.messages(request.int("chat_id") ?? 0).first { $0.id == request.int("message_id") }
        }
        server.on("getMessageViewers") { request in
            let date = found(request)?.date ?? 0
            return TDObject("messageViewers", ["viewers": [2002, 2003, 2005, 2006].enumerated().map { index, id in
                ["@type": "messageViewer", "user_id": id, "view_date": date + 60 * (index + 1)] as [String: Any] }])
        }
        server.on("getMessageReadDate") { request in TDObject("messageReadDateRead", ["read_date": (found(request)?.date ?? 0) + 300]) }
        server.on("getMessageAddedReactions") { request in
            let message = found(request), others: [Int64] = [2002, 2003, 2005, 2006, 2001]
            var list: [[String: Any]] = []
            for reaction in message?.reactions ?? [] {
                let people = reaction.senders + others.filter { !reaction.senders.contains($0) }
                for id in people.prefix(reaction.count) {
                    list.append(["@type": "addedReaction", "type": reaction.key.map(MessageReactions.type) ?? ["@type": "reactionTypePaid"], "date": (message?.date ?? 0) + 90,
                                 "is_outgoing": false, "sender_id": ["@type": "messageSenderUser", "user_id": id] as [String: Any]])
                }
            }
            return TDObject("addedReactions", ["total_count": list.count, "reactions": list, "next_offset": ""])
        }
        server.on("getTopChats") { request in
            let forward = request.object("category")?.type == "topChatCategoryForwardChats"
            return TDObject("chats", ["total_count": 2, "chat_ids": forward ? [3002, 2001] : [2002, 2003]])
        }
        server.on("getSavedNotificationSounds") { _ in TDObject("notificationSounds", ["notification_sounds": [[String: Any]]()]) }
        server.on("forwardMessages") { [weak self] request in
            guard let self, let source = request.int("from_chat_id"), let target = request.int("chat_id") else { return TDObject("ok") }
            let ids = Set(request.ints("message_ids"))
            let sent = (self.attached?.history.messages(source) ?? []).filter { ids.contains($0.id) }.map { message -> [String: Any] in
                var content = message.content?.fields ?? [:]
                if request.bool("remove_caption"), content["caption"] != nil { content["caption"] = ["@type": "formattedText", "text": "", "entities": [Any]()] as [String: Any] }
                var fields: [String: Any] = ["@type": "message", "id": self.newMessageId(), "chat_id": target, "date": Int(Date().timeIntervalSince1970), "is_outgoing": true,
                                             "sender_id": ["@type": "messageSenderUser", "user_id": self.attached?.store.myId ?? 0] as [String: Any], "content": content]
                if !request.bool("send_copy") {
                    let origin: [String: Any] = message.senderUserId.map { ["@type": "messageOriginUser", "sender_user_id": $0] }
                        ?? ["@type": "messageOriginChannel", "chat_id": message.senderChatId ?? source, "message_id": message.id, "author_signature": ""]
                    fields["forward_info"] = ["@type": "messageForwardInfo", "origin": origin, "date": message.date] as [String: Any]
                    if target == self.attached?.store.myId, var info = fields["forward_info"] as? [String: Any] {
                        info["source"] = ["@type": "forwardSource", "chat_id": source, "message_id": message.id, "sender_name": "", "date": message.date, "is_outgoing": message.isOutgoing] as [String: Any]
                        fields["forward_info"] = info
                    }
                }
                self.server.push(TDObject("updateNewMessage", ["message": fields]))
                let id = fields["id"] ?? 0
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [server = self.server] in server.push(TDObject("updateMessageSendSucceeded", ["message": fields, "old_message_id": id])) }
                return fields
            }
            return TDObject("messages", ["total_count": sent.count, "messages": sent])
        }
    }
}

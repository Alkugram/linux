import AlkuCore
import Foundation
import TDClient

extension DemoServer {
    /// Demo mode's reactions: an added or removed one comes back as TDLib's update.
    public func installReactions() {
        func change(_ request: TDObject, add: Bool) -> TDObject {
            guard let chat = request.int("chat_id"), let id = request.int("message_id"), let type = request.object("reaction_type"),
                  let message = attached?.history.messages(chat).first(where: { $0.id == id }) else { return TDObject("error", ["code": 400, "message": "Message not found"]) }
            let me = attached?.store.myId ?? 0
            let key = MessageReactions.key(type)
            var found = false
            var list: [[String: Any]] = message.reactions.compactMap { reaction in
                var count = reaction.count, chosen = reaction.chosen, senders = reaction.senders
                if reaction.key == key {
                    found = true
                    if add != chosen { count += add ? 1 : -1; chosen = add; senders = add ? [me] + senders : senders.filter { $0 != me } }
                }
                guard count > 0 else { return nil }
                return ["@type": "messageReaction", "type": reaction.key.map(MessageReactions.type) ?? ["@type": "reactionTypePaid"], "total_count": count,
                        "is_chosen": chosen, "recent_sender_ids": senders.map { ["@type": "messageSenderUser", "user_id": $0] as [String: Any] }]
            }
            if add, !found {
                list.append(["@type": "messageReaction", "type": type.fields, "total_count": 1, "is_chosen": true,
                             "recent_sender_ids": [["@type": "messageSenderUser", "user_id": me] as [String: Any]]])
            }
            var info: [String: Any] = ["@type": "messageInteractionInfo", "reactions": ["@type": "messageReactions", "reactions": list] as [String: Any]]
            if let channel = message.channel { info["view_count"] = channel.views }
            server.push(TDObject("updateMessageInteractionInfo", ["chat_id": chat, "message_id": id, "interaction_info": info]))
            return TDObject("ok")
        }
        server.on("addMessageReaction") { change($0, add: true) }
        server.on("removeMessageReaction") { change($0, add: false) }
    }
}

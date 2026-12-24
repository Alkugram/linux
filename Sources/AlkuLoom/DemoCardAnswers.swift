import AlkuCore
import Foundation
import TDClient

extension DemoServer {
    /// Demo mode's answers for the cards in the history: a giveaway one takes part in.
    public func installCards() {
        server.on("getGiveawayInfo") { _ in
            TDObject("giveawayInfoOngoing", ["creation_date": Int(Date().timeIntervalSince1970) - 86_400, "is_ended": false,
                                             "status": ["@type": "giveawayParticipantStatusParticipating"]])
        }
    }
}

extension DemoServer {
    /// Demo mode's checklists: marks come back as TDLib's updateMessageContent.
    public func installChecklists() {
        func change(_ request: TDObject, _ body: (inout [String: Any]) -> Void) -> TDObject {
            guard let chat = request.int("chat_id"), let id = request.int("message_id"), var content = attached?.history.messages(chat).first(where: { $0.id == id })?.content?.fields,
                  var list = content["list"] as? [String: Any] else { return TDObject("error", ["code": 400, "message": "Message not found"]) }
            body(&list)
            content["list"] = list
            server.push(TDObject("updateMessageContent", ["chat_id": chat, "message_id": id, "new_content": content]))
            return TDObject("ok")
        }
        func tasks(_ list: [TDObject]) -> [[String: Any]] {
            list.map { ["@type": "checklistTask", "id": $0.int("id") ?? 0, "text": $0.object("text")?.fields ?? [:], "completion_date": 0] }
        }
        server.on("addChecklistTasks") { request in change(request) { $0["tasks"] = ($0["tasks"] as? [[String: Any]] ?? []) + tasks(request.objects("tasks")) } }
        server.on("editMessageChecklist") { request in
            change(request) { list in
                list["title"] = request.object("checklist")?.object("title")?.fields
                list["tasks"] = tasks(request.object("checklist")?.objects("tasks") ?? [])
            }
        }
        server.on("markChecklistTasksAsDone") { [weak self] request in
            guard let self, let chat = request.int("chat_id"), let id = request.int("message_id"),
                  let message = self.attached?.history.messages(chat).first(where: { $0.id == id }), var content = message.content?.fields,
                  var list = content["list"] as? [String: Any], var tasks = list["tasks"] as? [[String: Any]] else {
                return TDObject("error", ["code": 400, "message": "Message not found"])
            }
            let done = request.ints("marked_as_done_task_ids"), undone = request.ints("marked_as_not_done_task_ids")
            for index in tasks.indices {
                let task = (tasks[index]["id"] as? NSNumber)?.int64Value ?? Int64(tasks[index]["id"] as? Int ?? 0)
                if done.contains(where: { Int64($0) == task }) {
                    tasks[index]["completion_date"] = Int(Date().timeIntervalSince1970)
                    tasks[index]["completed_by"] = ["@type": "messageSenderUser", "user_id": self.attached?.store.myId ?? 0] as [String: Any]
                } else if undone.contains(where: { Int64($0) == task }) {
                    tasks[index]["completion_date"] = 0
                    tasks[index]["completed_by"] = nil
                }
            }
            list["tasks"] = tasks
            content["list"] = list
            self.server.push(TDObject("updateMessageContent", ["chat_id": chat, "message_id": id, "new_content": content]))
            return TDObject("ok")
        }
    }
}

extension DemoServer {
    /// Demo mode's message effect: a fire whose animation is demo-media.py's.
    public func installEffects() {
        server.on("getMessageEffect") { request in
            TDObject("messageEffect", ["id": request.string("effect_id") ?? "1", "emoji": "🔥", "is_premium": false,
                                       "type": ["@type": "messageEffectTypeEmojiReaction"] as [String: Any]])
        }
    }
}

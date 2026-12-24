import Foundation
import TDClient

/// A message's checklist (TDLib's `checklist`).
public struct Checklist {
    public struct Task {
        public var id: Int
        public var text: TDObject?
        /// Who marked it as done; nil while it is not done.
        public var completedBy: Int64?
        public var isDone: Bool
    }

    public var title: TDObject?
    public var tasks: [Task]
    public var isGroup: Bool
    /// Whether the user may mark tasks (with Premium).
    public var canMark: Bool
    public var done: Int { tasks.filter(\.isDone).count }

    init(_ list: TDObject) {
        title = list.object("title")
        tasks = list.objects("tasks").map { task in
            let by = task.object("completed_by")
            return Task(id: Int(task.int("id") ?? 0), text: task.object("text"), completedBy: by?.int("user_id") ?? by?.int("chat_id"),
                        isDone: (task.int("completion_date") ?? 0) > 0)
        }
        isGroup = list.bool("others_can_mark_tasks_as_done")
        canMark = list.bool("can_mark_tasks_as_done")
    }
}

extension HistoryMessage {
    public var checklist: Checklist? {
        guard contentType == "messageChecklist" else { return nil }
        return content?.object("list").map(Checklist.init)
    }
}

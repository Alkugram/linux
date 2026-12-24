import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// A new checklist, a checklist being edited, or more tasks for one: what the Mac's poll.newtodo.loom needs
/// (NewTodoLoomLibrary).
public final class ChecklistEditor {
    public enum Source { case create, edit(TDObject, task: Int?), append(TDObject) }

    let account: Account
    let source: Source
    /// The finished checklist (`inputChecklist`; when appending, only its new tasks). False: not sent, it stays open.
    public var onSave: ([String: Any]) -> Bool = { _ in false }

    /// `checklist` is TDLib's `checklist` object.
    public init(account: Account, source: Source = .create) {
        self.account = account
        self.source = source
    }

    var original: TDObject? {
        switch source {
        case .create: return nil
        case let .edit(list, _), let .append(list): return list
        }
    }

    var data: Value {
        var mode = "create", focused = Value.null
        switch source {
        case .create: break
        case let .edit(_, task): mode = "edit"; focused = task.map(Value.int) ?? .null
        case .append: mode = "append"
        }
        let list = original, title = FormattedText(list?.object("title"))
        return .record([
            "ready": .bool(true), "mode": .string(mode), "title": list == nil ? .null : .string(title.text), "titleEntities": RichFields.records(title),
            "tasks": .list((list?.objects("tasks") ?? []).map { task in
                let text = FormattedText(task.object("text"))
                return .record(["text": .string(text.text), "entities": RichFields.records(text), "taskId": .int(Int(task.int("id") ?? 0))])
            }),
            "titleLimit": .int(account.option("checklist_title_length_max", 32)), "taskTextLimit": .int(account.option("checklist_task_text_length_max", 64)),
            "taskLimit": .int(account.option("checklist_task_count_max", 30)),
            "othersCanComplete": list.map { .bool($0.bool("others_can_mark_tasks_as_done")) } ?? .null, "othersCanAdd": list.map { .bool($0.bool("others_can_add_tasks")) } ?? .null,
            // Shows the custom emoji buttons, as in PollEditor.
            "premium": .bool(false), "focusedTaskId": focused,
        ])
    }

    /// The lines of a pasted text, a task each.
    static func pasteTasks(_ text: String, limit: Int, length: Int) -> [String] {
        text.components(separatedBy: .newlines).prefix(max(0, limit)).map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(max(0, length))) }.filter { !$0.isEmpty }
    }

    /// The document's `draft()` as an `inputChecklist`. Tasks keep their numbers, new ones get the next free ones.
    func checklist(_ draft: LoomRecord) -> [String: Any]? {
        var used = Set((original?.objects("tasks") ?? []).map { Int($0.int("id") ?? 0) }), next = max(0, used.max() ?? 0)
        let tasks = (draft["tasks"]?.asList ?? []).compactMap { value -> [String: Any]? in
            guard case let .record(task) = value, task["enabled"]?.isTruthy == true else { return nil }
            let text = RichFields.text(task["text"]?.asString ?? "", task["entities"]).trimmed
            guard !text.isEmpty else { return nil }
            var id = task["taskId"]?.asInt ?? 0
            if !used.contains(id) {
                repeat { next += 1 } while used.contains(next)
                id = next
                used.insert(id)
            }
            return ["@type": "inputChecklistTask", "id": id, "text": text.td]
        }
        let title = RichFields.text(draft["title"]?.asString ?? "", draft["titleEntities"]).trimmed, complete = draft["othersCanComplete"]?.isTruthy ?? false
        guard !title.isEmpty, !tasks.isEmpty else { return nil }
        return ["@type": "inputChecklist", "title": title.td, "tasks": tasks, "others_can_mark_tasks_as_done": complete,
                "others_can_add_tasks": complete && (draft["othersCanAdd"]?.isTruthy ?? false)]
    }

    public func install(into libraries: LoomLibraries) {
        RichFields.install(into: libraries)
        libraries.implementSource("newTodo.initialData") { [data] _, _, update in update(data); return {} }
        // The Mac lets the assistant rewrite the text here; without it the draft goes as it is.
        libraries.implementAction("newTodo.rewrite") { args, call in
            call.reply()
            call.send(args.first?.text ?? "", [.null])
        }
        libraries.implementAction("newTodo.cancelRewrite") { _, call in call.reply() }
        libraries.implement("newTodo.pasteTasks") { args in
            guard args.count >= 3 else { return .list([]) }
            return .list(Self.pasteTasks(args[0].text, limit: args[1].asInt ?? 0, length: args[2].asInt ?? 0).map(Value.string))
        }
        libraries.implementAction("newTodo.save") { [weak self] args, call in
            defer { call.reply() }
            guard let self, args.count >= 2, case let .record(draft) = args[1], let list = self.checklist(draft) else { return }
            if self.onSave(list) { call.send(args[0].text, []) } else { (call.origin as? LoomView)?.runtime.set("saving", .bool(false)) }
        }
    }
}

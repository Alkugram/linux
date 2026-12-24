import Foundation
import LoomCore

/// A form in a modal: the rows of the Mac's InputDataUI (text fields, switches, choices) with Done and validation.
///
///     var form = ModalForm(title: "Edit Topic", sections: [.init(rows: [
///         .text("name", placeholder: "Topic Name", value: name, limit: 128), .toggle("hidden", "Hidden", on: false)])])
///     form.check = { values in values.text("name").isEmpty ? .init("name") : nil }
///     guard let values = await modals.form(form) else { return }
public struct ModalForm {
    public enum Row {
        /// A text field; `allow` limits the characters typed ("0123456789"), `limit` their number (0: none).
        case text(_ id: String, placeholder: String = "", value: String = "", limit: Int = 0, secure: Bool = false, allow: String = "")
        case toggle(_ id: String, _ title: String, on: Bool)
        /// One row per option, one of them ticked.
        case choice(_ id: String, options: [(id: String, title: String)], selected: String? = nil)

        var id: String {
            switch self {
            case let .text(id, _, _, _, _, _), let .toggle(id, _, _), let .choice(id, _, _): return id
            }
        }
    }

    public struct Section {
        public var header: String
        public var footer: String
        public var rows: [Row]
        public init(header: String = "", footer: String = "", rows: [Row]) {
            self.header = header
            self.footer = footer
            self.rows = rows
        }
    }

    /// Why Done is refused: the row that shakes and a text under its card (may be empty).
    public struct Problem: Equatable {
        public var row: String
        public var text: String
        public init(_ row: String, _ text: String = "") {
            self.row = row
            self.text = text
        }
    }

    public struct Values: Equatable {
        public var texts: [String: String] = [:]
        public var flags: [String: Bool] = [:]
        public var choices: [String: String] = [:]
        public func text(_ id: String) -> String { texts[id] ?? "" }
        public func flag(_ id: String) -> Bool { flags[id] ?? false }
        public func choice(_ id: String) -> String? { choices[id] }
    }

    public var title: String
    public var sections: [Section]
    /// The button; "Done" when nil.
    public var ok: String?
    public var cancel: String?
    public var width: CGFloat = 340
    /// Asked when Done is pressed: nil closes the form with its values. It may ask the server; the button spins until
    /// it answers.
    public var check: (@MainActor (Values) async -> Problem?)?

    /// At most eight text rows (the document binds each to a slot of its own).
    public init(title: String, sections: [Section], ok: String? = nil, cancel: String? = nil) {
        self.title = title
        self.sections = sections
        self.ok = ok
        self.cancel = cancel
    }

    var rows: [Row] { sections.flatMap(\.rows) }

    var textIds: [String] { rows.compactMap { if case let .text(id, _, _, _, _, _) = $0 { return id }; return nil } }

    var state: [String: Value] {
        var state: [String: Value] = [:], slot = 0, on: [Value] = [], chosen: [Value] = []
        func row(_ id: String, _ kind: String, _ title: String, slot: Int = -1, limit: Int = 0, secure: Bool = false, allow: String = "", row: String = "", option: String = "") -> Value {
            .record(["id": .string(id), "kind": .string(kind), "title": .string(title), "slot": .int(slot), "limit": .int(limit), "secure": .bool(secure),
                     "allow": .string(allow), "row": .string(row), "option": .string(option)])
        }
        let sections: [Value] = sections.map { section in
            var rows: [Value] = []
            for item in section.rows {
                switch item {
                case let .text(id, placeholder, value, limit, secure, allow):
                    precondition(slot < 8, "a form has at most eight text rows")
                    state["t\(slot)"] = .string(value)
                    rows.append(row(id, "text", placeholder, slot: slot, limit: limit, secure: secure, allow: allow))
                    slot += 1
                case let .toggle(id, title, isOn):
                    if isOn { on.append(.string(id)) }
                    rows.append(row(id, "toggle", title))
                case let .choice(id, options, selected):
                    if let selected { chosen.append(.record(["row": .string(id), "option": .string(selected)])) }
                    rows += options.map { row("\(id).\($0.id)", "choice", $0.title, row: id, option: $0.id) }
                }
            }
            return .record(["header": .string(section.header), "footer": .string(section.footer), "rows": .list(rows)])
        }
        state["sections"] = .list(sections)
        state["on"] = .list(on)
        state["chosen"] = .list(chosen)
        return state
    }

    func values(_ slot: (String) -> Value?) -> Values {
        var values = Values()
        for (index, id) in textIds.enumerated() { values.texts[id] = slot("t\(index)")?.asString ?? "" }
        let on = (slot("on")?.asList ?? []).compactMap(\.asString)
        for case let .toggle(id, _, _) in rows { values.flags[id] = on.contains(id) }
        for case let .record(item) in slot("chosen")?.asList ?? [] {
            if let row = item["row"]?.asString { values.choices[row] = item["option"]?.asString }
        }
        return values
    }
}

extension ModalHost {
    /// Shows a form; `done` gets its values, or nil when it was cancelled.
    @discardableResult
    public func openForm(_ form: ModalForm, done: @escaping (ModalForm.Values?) -> Void) -> Modal? {
        var result: ModalForm.Values?
        let modal = open("alkugram.modal.form", title: form.title, button: form.ok ?? strings("Modal.Done", fallback: "Done"), cancel: form.cancel,
                         state: form.state, width: form.width) { value in done(value == nil ? nil : result) }
        guard let modal else { return nil }
        let runtime = modal.view.runtime
        let clear = Value.record(["row": .string(""), "text": .string("")])
        modal.onPrimary = { [weak modal] in
            guard let modal else { return true }
            let values = form.values { runtime.value(of: $0) }
            guard let check = form.check else { result = values; modal.finish(.null); return true }
            Task { @MainActor in
                modal.isLoading = true
                let problem = await check(values)
                modal.isLoading = false
                guard let problem else { result = values; modal.finish(.null); return }
                runtime.set("error", .record(["row": .string(problem.row), "text": .string(problem.text)]))
                modal.view.updateNow()
                modal.view.shake(id: problem.row)
            }
            return true
        }
        modal.onEmit = { [weak self, weak modal] name, args in
            guard let self, let modal else { return }
            switch name {
            case "input": runtime.set("error", clear)
            case "submit":
                // Return goes to the next field; in the last one it is Done.
                let ids = form.textIds
                if let index = args.first?.asString.flatMap({ ids.firstIndex(of: $0) }), index + 1 < ids.count { modal.view.focusField(id: ids[index + 1]) } else { self.primary(modal) }
            default: break
            }
        }
        return modal
    }

    @MainActor
    public func form(_ form: ModalForm) async -> ModalForm.Values? {
        await withCheckedContinuation { continuation in openForm(form) { continuation.resume(returning: $0) } }
    }

    /// One text field: the text, or nil when cancelled. Empty text is refused unless `allowsEmpty`.
    @MainActor
    public func input(title: String, placeholder: String = "", value: String = "", limit: Int = 0, ok: String? = nil, allowsEmpty: Bool = false) async -> String? {
        var form = ModalForm(title: title, sections: [.init(rows: [.text("text", placeholder: placeholder, value: value, limit: limit)])], ok: ok)
        form.check = { values in
            let text = values.text("text").trimmingCharacters(in: .whitespacesAndNewlines)
            return (text.isEmpty && !allowsEmpty) || (limit > 0 && text.utf16.count > limit) ? .init("text") : nil
        }
        return await self.form(form)?.text("text").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

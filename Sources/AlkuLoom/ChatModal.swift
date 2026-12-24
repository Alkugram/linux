import AlkuCore
import Foundation
import LoomCore

/// The message actions' confirmations, which `present` shows in the window's modals (ModalHost), and the model of
/// `alkugram.chat.modal.loom`: the report pages (report.complicated.loom).
public final class ChatModal {
    public struct Option: Equatable {
        public var text: String
        public var on: Bool
        public init(_ text: String, on: Bool) { self.text = text; self.on = on }
    }

    public private(set) var isOpen = false
    public private(set) var kind = ""
    /// The open alert's title and options (for the command line's checks).
    public private(set) var title = ""
    public private(set) var options: [Option] = []
    var revision = 0
    private var onPrimary: (([Bool]) -> Void)?
    private var onPick: ((String) -> Void)?
    private var onSend: ((String) -> Void)?
    private var onClose: (() -> Void)?
    private var record: [String: Value] = [:]
    /// Called with the document's `md` record whenever it changes.
    public var onChange: ((Value) -> Void)?

    /// Shows an alert (ModalHost.openAlert); returns what closes it again.
    public var present: ((_ title: String, _ info: String, _ options: [Option], _ ok: String, _ cancel: String, _ destructive: Bool, _ width: CGFloat,
                          _ done: @escaping (_ confirmed: Bool, _ options: [Bool]) -> Void) -> () -> Void)?
    private var dismiss: (() -> Void)?

    public init() {}

    /// The Mac's verifyAlert: `title`, `info`, checkbox options, Cancel and `ok` (red when `destructive`).
    /// `confirm` gets the options' states.
    public func alert(title: String, info: String = "", options: [Option] = [], ok: String, cancel: String,
                      destructive: Bool = false, width: CGFloat = 350, confirm: @escaping ([Bool]) -> Void) {
        self.title = title
        self.options = options
        kind = "alert"
        onPrimary = confirm
        onPick = nil
        onSend = nil
        onClose = nil
        if isOpen, record["open"] == .bool(true) { record["open"] = .bool(false); onChange?(.record(record)) } // a report page behind
        dismiss?()
        isOpen = true
        revision += 1
        let current = revision
        dismiss = present?(title, info, options, ok, cancel, destructive, width) { [weak self] confirmed, states in
            guard let self, self.isOpen, self.revision == current else { return }
            self.dismiss = nil
            if confirmed { self.confirm(states) } else { self.close() }
        }
    }

    /// A report page: `rows` (id, text) under `heading`, or with `comment` set, the comment field and its button.
    public func report(title: String, heading: String, rows: [(id: String, text: String)], comment: (placeholder: String, button: String)? = nil,
                       pick: @escaping (String) -> Void, send: @escaping (String) -> Void, close: (() -> Void)? = nil) {
        dismiss?()
        dismiss = nil
        self.title = title
        options = []
        kind = "report"
        onPrimary = nil
        onPick = pick
        onSend = send
        onClose = close
        revision += 1
        record = [
            "open": .bool(true), "kind": .string("report"), "width": .num(340), "title": .string(title), "info": .string(""),
            "options": .list([]), "ok": .string(""), "cancel": .string(""), "red": .bool(false), "revision": .num(Double(revision)),
            "heading": .string(heading), "rows": .list(rows.map { .record(["id": .string($0.id), "text": .string($0.text)]) }),
            "page": .string(comment == nil ? "list" : "comment"), "placeholder": .string(comment?.placeholder ?? ""),
            "button": .string(comment?.button ?? ""), "busy": .bool(false),
        ]
        isOpen = true
        onChange?(.record(record))
    }

    /// Rows stop answering while the server is asked.
    public func setBusy(_ busy: Bool) {
        guard isOpen else { return }
        record["busy"] = .bool(busy)
        onChange?(.record(record))
    }

    public func close() {
        guard isOpen else { return }
        isOpen = false
        let closed = onClose
        let dismiss = dismiss
        self.dismiss = nil
        dismiss?()
        onPrimary = nil
        onPick = nil
        onSend = nil
        onClose = nil
        kind = ""
        record["open"] = .bool(false)
        onChange?(.record(record))
        closed?()
    }

    /// The document's `modal` events.
    public func handle(_ args: [Value]) {
        switch args.first?.asString {
        case "close":
            close()
        case "pick":
            if args.count > 1, let id = args[1].asString { onPick?(id) }
        case "send":
            onSend?(args.count > 1 ? args[1].asString ?? "" : "")
        default:
            break
        }
    }

    /// Confirms the open alert with the options' states (for the command line, which cannot click).
    public func confirm(_ states: [Bool]? = nil) {
        let done = onPrimary
        let values = states ?? options.map(\.on)
        onClose = nil
        close()
        done?(values)
    }

    /// Picks a report row (for the command line).
    public func pick(_ id: String) { onPick?(id) }
}

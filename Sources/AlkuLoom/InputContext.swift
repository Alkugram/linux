import Foundation
import LoomCore
import LoomUI
import LoomUICore

/// The suggestions over the composer (the Mac's InputContextHelper): chat.inputcontext.loom in a glass panel as wide as
/// the field, 10 points above it. Bots' commands and inline results use it; other suggestions (mentions, hashtags,
/// emoji) can: a row is the document's record plus what choosing it does.
public final class InputContext {
    public struct Row {
        public var id: String
        public var height: CGFloat
        public var fields: [String: Value]
        /// Chosen: a click or Return. `key` is the row's id, "<id>:<cell>" for a cell, "<id>:open" for a button.
        public var activate: (_ key: String) -> Void
        /// Tab.
        public var complete: ((_ key: String) -> Void)?

        public init(_ id: String, kind: String, height: CGFloat, title: String = "", detail: String = "", fields: [String: Value] = [:],
                    complete: ((String) -> Void)? = nil, activate: @escaping (String) -> Void) {
            self.id = id
            self.height = height
            self.activate = activate
            self.complete = complete
            var all: [String: Value] = ["id": .string(id), "kind": .string(kind), "height": .double(Double(height)), "title": .string(title), "detail": .string(detail),
                                        "label": .string(title), "accessibilityValue": .string(detail)]
            all.merge(fields) { $1 }
            self.fields = all
        }
    }

    public weak var view: LoomView?
    public private(set) var rows: [Row] = []
    public private(set) var kind = ""
    /// The composer's text, for the text whose suggestions Escape put away.
    public var inputText: () -> String = { "" }
    /// The rows changed: lay the panel out.
    public var onLayout: (() -> Void)?
    /// The list is near its end.
    public var onEnd: (() -> Void)?
    private var escaped: String?

    public init() {}

    public var isShown: Bool { !rows.isEmpty }
    public var height: CGFloat { rows.reduce(0) { $0 + $1.height } }

    /// `keepsPlace`: more rows of the same list, or the same ones drawn again.
    public func show(_ rows: [Row], kind: String, keepsPlace: Bool = false) {
        guard !rows.isEmpty else { clear(); return }
        self.rows = rows
        self.kind = kind
        if keepsPlace, view?.runtime.value(of: "kind")?.asString == kind {
            view?.runtime.set("rows", .list(rows.map { .record(LoomRecord($0.fields)) }))
        } else {
            _ = view?.handle("update", [.list(rows.map { .record(LoomRecord($0.fields)) }), .string(kind), .int(-1), .bool(true)])
        }
        onLayout?()
        if !keepsPlace { _ = view?.handle("placed", []) }
    }

    public func clear() {
        guard isShown else { return }
        rows = []
        kind = ""
        _ = view?.handle("clear", [])
        onLayout?()
    }

    /// Whether Escape put away the suggestions for this very text.
    public func isEscaped(_ text: String) -> Bool { escaped == text }

    /// The Mac's "list" of stickers and the emoji row are walked with left and right too.
    private static let sideways: [Int: String] = [123: "left", 124: "right"]

    /// Arrow keys, Return, Tab and Escape; true takes the key.
    public func key(_ code: Int, plain: Bool) -> Bool {
        guard isShown, plain else { return false }
        switch code {
        case 125, 126: _ = view?.handleTaking("navKey", [.string(code == 125 ? "down" : "up")]); return true
        case 36, 76: return view?.handleTaking("navKey", [.string("return")]) ?? false
        case 123, 124:
            guard kind == "emoji" || kind == "stickers", let name = Self.sideways[code] else { return false }
            return view?.handleTaking("navKey", [.string(name)]) ?? false
        case 48: return view?.handleTaking("navKey", [.string("tab")]) ?? false
        case 53:
            escaped = inputText()
            clear()
            return true
        default: return false
        }
    }

    public func scrolled(_ element: Element) {
        if element.scrollOffset.y + element.frame.height > height * 5 / 6 { onEnd?() }
    }

    private func row(_ key: String) -> Row? {
        let id = key.split(separator: ":", maxSplits: 1).first.map(String.init) ?? key
        return rows.first { $0.id == id }
    }
    func activate(_ key: String) { row(key)?.activate(key) }

    /// A right click on a cell (a sticker); the key as `activate` gets it.
    public var onCellMenu: ((String) -> Void)?

    /// Before the view is made.
    public func install(into libraries: LoomLibraries) {
        // A key the list has no use for goes on to the field.
        libraries.implementAction("ui.pass") { _, call in
            (call.origin as? LoomView)?.passEvent()
            call.reply()
        }
        libraries.implement("inputContext.inputText") { [weak self] _ in .string(self?.inputText() ?? "") }
        libraries.implement("inputContext.escapeMarked") { [weak self] args in .bool(self?.escaped == args.first?.text) }
        func action(_ name: String, _ body: @escaping (InputContext, [Value]) -> Void) {
            libraries.implementAction("inputContext." + name) { [weak self] args, call in
                call.reply()
                if let self { body(self, args) }
            }
        }
        action("markEscape") { $0.escaped = $1.first?.text }
        action("clearEscape") { context, _ in context.escaped = nil }
        for name in ["activate", "clickMedia"] { action(name) { context, args in context.activate(args.first?.text ?? "") } }
        action("complete") { context, args in
            let key = args.first?.text ?? ""
            context.row(key)?.complete?(key)
        }
        action("center") { context, args in _ = context.view?.reveal(id: args.first?.text ?? "", animated: false, flash: false) }
        action("scrollTop") { context, _ in if let first = context.rows.first { _ = context.view?.reveal(id: first.id, animated: false, flash: false) } }
        action("keyboardReveal") { context, args in
            guard args.count > 1 else { return }
            context.view?.revealMinimalWhenReady(id: args[0].text, edge: args[1].text, previous: args.count > 2 ? args[2].text : nil)
        }
        action("mediaMenu") { context, args in context.onCellMenu?(args.first?.text ?? "") }
        action("peek") { _, _ in MediaPeek.shared.onPeek?() }
    }
}

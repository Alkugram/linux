import AlkuCore
import Foundation
import LoomCore
import LoomUI

/// The Mac's `ui` library for one page or modal: confirm, choose, confirmOption, menu, toast, alert, info, done, shake,
/// focus, pass, beep and closeModals. `ModalHost.connect` gives it the window's modals, menu and toast; the page gets its
/// event back through the call, as the Mac's LoomScreens do.
public final class SettingsUILibrary {
    /// A confirmation: title (may be empty), text, the OK button's title, whether it is destructive; `yes` runs the
    /// page's handler.
    public var onConfirm: ((_ title: String, _ text: String, _ ok: String, _ destructive: Bool, _ yes: @escaping () -> Void) -> Void)?
    /// A menu at the click that ran the handler: items (id index, title, icon, destructive, separator).
    public var onMenu: ((_ items: [MenuItem], _ pick: @escaping (Int) -> Void) -> Void)?
    /// A short notice (title may be empty).
    public var onToast: ((_ text: String, _ title: String) -> Void)?
    /// The page finished (`ui.done`): the host closes it.
    public var onDone: ((AnyObject?) -> Void)?
    /// The page finished with a value (`ui.done(value)`, `.null` without one); asked instead of `onDone` when set.
    public var onResult: ((Value) -> Void)?
    /// Shakes a row in the page's own way; without it the row's field shakes as Loom does it.
    public var onShake: ((String) -> Void)?
    /// `ui.closeModals`.
    public var onCloseAll: (() -> Void)?
    /// An alert with checkbox options and one to three buttons (the main one first); done(button id or nil, options).
    public var onAlert: ((_ title: String, _ text: String, _ options: [(text: String, on: Bool)], _ buttons: [ModalHost.Button], _ done: @escaping (String?, [Bool]) -> Void) -> Void)?
    /// `ui.pickDate`.
    public var onPickDate: ((_ start: Date, _ title: String, _ button: String, _ done: @escaping (Date) -> Void) -> Void)?
    var strings: Strings?

    public init() {}

    /// The Mac's `ui.menu` item records to menu items; ids are indices into `ids`.
    public static func menuItems(_ records: [Value]) -> (items: [MenuItem], ids: [Value]) {
        var items: [MenuItem] = [], ids: [Value] = []
        // A submenu's items take its place in the list.
        let flat = records.flatMap { value -> [Value] in
            if case let .record(record) = value, let children = record["items"]?.asList { return children }
            return [value]
        }
        for value in flat {
            guard case let .record(record) = value else { continue }
            if case .bool(true)? = record["separator"] {
                items.append(.separator)
                ids.append(.null)
                continue
            }
            let icon = record["icon"]?.asString ?? record["image"]?.asString ?? ""
            let destructive: Bool = { if case .bool(true)? = record["destructive"] { return true }; return false }()
            // The menu has no column of its own for the mark.
            let mark = record["checked"] == .bool(true) ? " ✓" : ""
            items.append(MenuItem(String(ids.count), "", (record["title"]?.text ?? "") + mark, destructive: destructive, icon: icon))
            ids.append(record["id"] ?? .null)
        }
        return (items, ids)
    }

    public func install(into libraries: LoomLibraries) {
        func text(_ args: [Value], _ index: Int) -> String {
            guard args.indices.contains(index), !args[index].isNull else { return "" }
            return args[index].text
        }
        /// The question's words without the marks of bold: the alert has one weight.
        func plain(_ text: String) -> String { text.replacingOccurrences(of: "**", with: "") }
        func flag(_ args: [Value], _ index: Int) -> Bool {
            guard args.indices.contains(index), case .bool(true) = args[index] else { return false }
            return true
        }
        libraries.implementAction("ui.confirm") { [weak self] args, call in
            // confirm(event, title, text, button, destructive, cancel)
            let event = text(args, 0)
            self?.onConfirm?(text(args, 1), plain(text(args, 2)), text(args, 3), flag(args, 4)) { if !event.isEmpty { call.send(event, []) } }
            call.reply()
        }
        libraries.implementAction("ui.menu") { [weak self] args, call in
            let event = text(args, 0)
            let (items, ids) = Self.menuItems(args.count > 1 ? (args[1].asList ?? []) : [])
            self?.onMenu?(items) { index in
                if ids.indices.contains(index), !event.isEmpty { call.send(event, [ids[index]]) }
            }
            call.reply()
        }
        libraries.implementSource("ui.after") { args, _, emit in
            let seconds = args.first?.asDouble ?? 0
            guard seconds > 0 else { emit(.bool(true)); return {} }
            emit(.bool(false))
            let timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { _ in emit(.bool(true)) }
            return { timer.invalidate() }
        }
        libraries.implementAction("ui.toast") { [weak self] args, call in
            self?.onToast?(text(args, 0), text(args, 1))
            call.reply()
        }
        let word = { [weak self] (key: String, fallback: String) in self?.strings?(key, fallback: fallback) ?? fallback }
        let ok = { (title: String) in ModalHost.Button("ok", title.isEmpty ? word("Alert.OK", "OK") : title, .accent) }
        let cancel = { (title: String) in ModalHost.Button("cancel", title.isEmpty ? word("Alert.Cancel", "Cancel") : title) }
        libraries.implementAction("ui.info") { [weak self] args, call in
            self?.onAlert?("", text(args, 0), [], [ok("")]) { _, _ in }
            call.reply()
        }
        libraries.implementAction("ui.alert") { [weak self] args, call in
            // alert(text, button, event): a toast; the event runs with its button on the Mac, here when it is shown
            // with OK.
            let event = text(args, 2)
            if event.isEmpty { self?.onToast?(text(args, 0), "") } else {
                self?.onAlert?("", text(args, 0), [], [ok(text(args, 1)), cancel("")]) { id, _ in if id == "ok" { call.send(event, []) } }
            }
            call.reply()
        }
        libraries.implementAsync("ui.confirm") { [weak self] args, call in
            // confirm(title, text, button, destructive, cancel) -> bool
            var main = ok(text(args, 2))
            if flag(args, 3) { main.style = .red }
            guard let self, let onAlert = self.onAlert else { call.reply(.bool(false)); return }
            onAlert(text(args, 0), plain(text(args, 1)), [], [main, cancel(text(args, 4))]) { id, _ in call.reply(.bool(id == "ok")) }
        }
        // choose(text, option, title): OK (0), the option (1), Cancel (nothing).
        func choose(_ body: String, _ option: String, _ title: String, _ done: @escaping (Int?) -> Void) {
            guard let onAlert else { done(nil); return }
            let buttons = [ok("")] + (option.isEmpty ? [] : [ModalHost.Button("option", option)]) + [cancel("")]
            onAlert(title, body, [], buttons) { id, _ in done(id == "ok" ? 0 : id == "option" ? 1 : nil) }
        }
        libraries.implementAction("ui.choose") { args, call in
            let event = text(args, 0)
            choose(text(args, 1), text(args, 2), text(args, 3)) { if let choice = $0 { call.send(event, [.int(choice)]) } }
            call.reply()
        }
        libraries.implementAsync("ui.choose") { args, call in
            choose(text(args, 0), text(args, 1), text(args, 2)) { call.reply($0.map { .int($0) } ?? .null) }
        }
        libraries.implementAction("ui.confirmOption") { [weak self] args, call in
            // confirmOption(event, text, button, option, title, checked)
            let event = text(args, 0)
            self?.onAlert?(text(args, 4), text(args, 1), [(text(args, 3), flag(args, 5))], [ok(text(args, 2)), cancel("")]) { id, options in
                if id == "ok" { call.send(event, [.bool(options.first ?? false)]) }
            }
            call.reply()
        }
        libraries.implementAction("ui.pickDate") { [weak self] args, call in
            // pickDate(event, current, title, done, ahead): from `current`, or `ahead` seconds from now.
            let event = text(args, 0), current = args.count > 1 ? args[1].asDouble ?? 0 : 0, ahead = args.count > 4 ? args[4].asDouble ?? 3600 : 3600
            let start = current > 0 ? Date(timeIntervalSince1970: current) : Date(timeIntervalSinceNow: ahead)
            self?.onPickDate?(start, text(args, 2), text(args, 3)) { date in
                call.send(event, [.int(Int(date.timeIntervalSince1970))])
                LoomTransaction.flush()
            }
            call.reply()
        }
        // The documents focus the field they reveal, and the focus scrolls to it.
        libraries.implementAction("ui.reveal") { _, call in call.reply() }
        libraries.implementAction("ui.pass") { _, call in (call.origin as? LoomView)?.passEvent(); call.reply() }
        libraries.implementAction("ui.beep") { _, call in call.reply() }
        libraries.implementAction("ui.focus") { args, call in
            _ = (call.origin as? LoomView)?.focusField(id: text(args, 0))
            call.reply()
        }
        libraries.implementAction("ui.unfocus") { _, call in
            if let view = call.origin as? LoomView, view.focusedFieldId != nil { view.window?.makeFirstResponder(nil) }
            call.reply()
        }
        libraries.implementAction("ui.closeModals") { [weak self] _, call in self?.onCloseAll?(); call.reply() }
        libraries.implementAction("ui.success") { _, call in call.reply() }
        libraries.implementAction("ui.done") { [weak self] args, call in
            if let onResult = self?.onResult { onResult(args.first ?? .null) } else { self?.onDone?(call.origin) }
            call.reply()
        }
        libraries.implementAction("ui.shake") { [weak self] args, call in
            if let onShake = self?.onShake { onShake(text(args, 0)) } else { (call.origin as? LoomView)?.shake(id: text(args, 0), silent: flag(args, 1)) }
            call.reply()
        }
    }
}

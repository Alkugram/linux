import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// One open modal: a `meta presentation = "modal"` document in a card over the window.
public final class Modal {
    public let document: String
    /// The document's view: read and set its state through `view.runtime`.
    public let view: LoomView
    /// Sees Escape and Return before the modal does; true takes the key (a text being typed on a picture).
    public var onKey: ((Int) -> Bool)?
    /// Runs before the document's own `primary` (the Done button, Return); true: handled.
    public var onPrimary: (() -> Bool)?
    /// Events the document emits without a handler of its own.
    public var onEmit: ((String, [Value]) -> Void)?
    /// Overrides of what the document's meta says; an empty button means none, whatever `buttonState` says.
    public var title: String? { didSet { host?.layout(self) } }
    public var button: String? { didSet { host?.layout(self) } }
    public var cancel: String? { didSet { host?.layout(self) } }
    /// Where the window's menu opens for a button in the header (window coordinates); the pointer decides otherwise.
    public internal(set) var menuPoint: CGPoint?
    /// The image of a round button beside the main one (the AI editor's Send); it runs the document's `extraAction`.
    public var extra = "" { didSet { host?.layout(self) } }
    /// Shows a spinner in the button, which stops answering.
    public var isLoading = false { didSet { host?.layout(self) } }

    /// The document's size changed.
    public var onFrame: ((CGSize) -> Void)?

    let chrome: LoomView
    /// The card with the title and the buttons (for checks).
    public var chromeView: LoomView { chrome }
    let meta: LoomRecord
    let width: CGFloat
    weak var host: ModalHost?
    weak var responderBefore: LoomResponder?
    var done: ((Value?) -> Void)?
    var closing = false
    /// The last laid out frame record, so unchanged layouts end there.
    var record: [String: Value] = [:]

    init(document: String, view: LoomView, chrome: LoomView, meta: LoomRecord, width: CGFloat) {
        self.document = document
        self.view = view
        self.chrome = chrome
        self.meta = meta
        self.width = width
    }

    /// Presses the main button (Done).
    public func press() { host?.primary(self) }
    /// Closes it with a result (nil: cancelled).
    public func finish(_ value: Value?) { host?.finish(self, value) }
}

/// The view that carries the open modals: put it over the window once (it hides itself when nothing is open).
public final class ModalHostView: LoomCoreView {
    var onSize: (() -> Void)?
    public override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        onSize?()
    }
}

/// The window's modals, as the Mac's LoomModalController, ModalAlert and InputDataUI show them: a stack of cards over
/// a dimmed window. A modal is one of the Mac's (or our) documents with `meta presentation = "modal"`; the host honours
/// its meta (title, width, height, header, closeButton, rightButton, button, buttonState, cancelButton, subtitleState, titleState, returnKey,
/// autoFocus, modalBackground), gives it a `ui` library of its own, and answers with what it passed to `ui.done`.
///
///     let value = await modals.present("input.text", title: "Rename", button: "Done", state: ["text": .string("Work")])
///     if await modals.confirm(title: "Delete?", text: "…", ok: "Delete", destructive: true) { … }
public final class ModalHost {
    public struct Button {
        public enum Style: String { case accent, red, plain }
        public var id: String
        public var title: String
        public var style: Style
        public init(_ id: String, _ title: String, _ style: Style = .plain) {
            self.id = id
            self.title = title
            self.style = style
        }
    }

    /// Shows a menu a modal asked for (`ui.menu`) for the window's menu to draw.
    public var onMenu: ((_ items: [MenuItem], _ pick: @escaping (Int) -> Void) -> Void)?
    /// `ui.pickDate`: asks for a date and time (ChatState+Host.swift); not called back when given up.
    public var onPickDate: ((_ start: Date, _ title: String, _ button: String, _ done: @escaping (Date) -> Void) -> Void)?
    /// Called when the first modal opens and the last closes.
    public var onOpenChange: ((Bool) -> Void)?

    public let view = ModalHostView(frame: .zero)
    let strings: Strings
    /// Gives a modal's page the host's parts (its chat previews and layers) before it shows.
    public var prepare: (LoomView) -> Void = { _ in }
    private let compile: (_ document: String, _ libraries: LoomLibraries) throws -> LoomView
    public private(set) var stack: [Modal] = []
    private var toastView: LoomView?
    private var toastCount = 0

    /// `compile` makes a view of a document against the given libraries with the window's current theme.
    public init(strings: Strings, compile: @escaping (_ document: String, _ libraries: LoomLibraries) throws -> LoomView) {
        self.strings = strings
        self.compile = compile
        view.isHidden = true
        view.onSize = { [weak self] in self?.layoutAll() }
    }

    public var isOpen: Bool { !stack.isEmpty }
    public var top: Modal? { stack.last }

    // MARK: Presenting

    /// Opens a document. `libraries` names the catalog libraries it imports besides `ui` and `motion`; `implement`
    /// installs their functions. `done` gets `ui.done`'s value (`.null` for a bare `ui.done()`), or nil when the modal was
    /// cancelled. nil when the document does not compile (it is logged, and `done` gets nil).
    @discardableResult
    public func open(_ document: String, title: String? = nil, button: String? = nil, cancel: String? = nil, state: [String: Value] = [:],
                     width: CGFloat? = nil, meta more: [String: Value] = [:], libraries names: [String] = [], implement: ((LoomLibraries) -> Void)? = nil,
                     done: @escaping (Value?) -> Void) -> Modal? {
        let libraries = Screens.declarations(["ui", "motion"] + names)
        let ui = SettingsUILibrary()
        connect(ui)
        ui.install(into: libraries)
        implement?(libraries)
        let content: LoomView, chrome: LoomView
        do {
            content = try compile(document, libraries)
            prepare(content)
            chrome = try compile("alkugram.modal", libraries)
        } catch {
            FileHandle.standardError.write(Data("alkugram: \(document).loom: \(error)\n".utf8))
            done(nil)
            return nil
        }
        // `more`: for the Mac's pages that are no modals there and lack its keys.
        var meta = content.runtime.document.meta
        for (key, value) in more { meta[key] = value }
        let modal = Modal(document: document, view: content, chrome: chrome, meta: meta, width: width ?? CGFloat(meta["width"]?.asDouble ?? 340))
        ui.onResult = { [weak modal] value in modal?.finish(value) }
        ui.onCloseAll = { [weak self] in self?.closeAll() }
        modal.title = title ?? content.runtime.document.title.nonEmpty.map { strings($0) }
        modal.button = button ?? meta["button"]?.asString?.nonEmpty.map { strings($0) }
        modal.cancel = cancel ?? meta["cancelButton"]?.asString?.nonEmpty.map { strings($0) }
        modal.done = done
        modal.host = self
        modal.responderBefore = view.window?.firstResponder
        let own = content.hostedLayers
        content.hostedLayers = { AuthAnimationLayer.make($0.style.image) ?? own?($0) }
        for (name, value) in state { content.runtime.set(name, value) }
        content.onEmit = { [weak modal] name, args in modal?.onEmit?(name, args) }
        content.onUpdate = { [weak self, weak modal] _ in if let modal { self?.layout(modal) } }
        content.clipsToBounds = true
        chrome.onEmit = { [weak self, weak modal] name, _ in
            guard let self, let modal else { return }
            switch name {
            case "done": self.primary(modal)
            case "cancel": if !modal.view.handle("cancel") { self.cancel(modal) }
            case "extra": modal.view.handle("extraAction")
            case "right":
                // `meta rightButton`: a header button, usually with a menu that opens under it.
                let right = CGFloat((modal.record["x"]?.asDouble ?? 0) + (modal.record["width"]?.asDouble ?? 0))
                modal.menuPoint = CGPoint(x: right - 46, y: CGFloat(modal.record["y"]?.asDouble ?? 0) + 46)
                modal.view.handle("rightButton")
                modal.menuPoint = nil
            default: self.cancel(modal)
            }
        }
        let first = stack.isEmpty
        if first, let parent = view.superview {
            view.removeFromSuperview()
            parent.addSubview(view) // over views laid on the window since
        }
        stack.append(modal)
        view.addSubview(chrome)
        view.addSubview(content)
        view.isHidden = false
        layout(modal)
        // The first field takes the keyboard; without one the modal takes it from the composer.
        let field = meta["autoFocus"] == .bool(false) ? nil : content.firstTextInputResponder()
        view.window?.makeFirstResponder(field)
        // The Mac's modal controller sends the document `appear` once it is shown.
        _ = content.handle("appear")
        layout(modal)
        if first { onOpenChange?(true) }
        Motion.openCard(chrome, card: "modal.card", with: [content.layer], dims: first ? ["modal.backdrop", "modal.veil"] : [])
        LoomTransaction.flush()
        return modal
    }

    /// A page's part with a document of its own (a view for one of its `Media` places), with the same `ui`.
    func part(_ document: String, libraries names: [String], implement: (LoomLibraries) -> Void) -> LoomView? {
        let libraries = Screens.declarations(["ui", "motion"] + names), ui = SettingsUILibrary()
        connect(ui)
        ui.install(into: libraries)
        implement(libraries)
        do { return try compile(document, libraries) } catch {
            FileHandle.standardError.write(Data("alkugram: \(document).loom: \(error)\n".utf8))
            return nil
        }
    }

    /// `open`, awaited.
    @MainActor
    public func present(_ document: String, title: String? = nil, button: String? = nil, cancel: String? = nil, state: [String: Value] = [:],
                        width: CGFloat? = nil, libraries: [String] = [], implement: ((LoomLibraries) -> Void)? = nil) async -> Value? {
        await withCheckedContinuation { continuation in
            open(document, title: title, button: button, cancel: cancel, state: state, width: width, libraries: libraries, implement: implement) {
                continuation.resume(returning: $0)
            }
        }
    }

    // MARK: Alerts

    /// An alert with one to three buttons, the main one first, and checkbox options. `done` gets the pressed
    /// button's id (nil: closed with Escape or a click outside) and the options' states.
    @discardableResult
    public func openAlert(title: String = "", text: String = "", options: [(text: String, on: Bool)] = [], buttons: [Button], width: CGFloat = 350,
                          done: @escaping (_ button: String?, _ options: [Bool]) -> Void) -> Modal? {
        precondition((1...3).contains(buttons.count), "an alert has one to three buttons")
        return open("alkugram.modal.alert", state: [
            "title": .string(title), "text": .string(text), "width": .num(Double(width)),
            "options": .list(options.map { .record(["text": .string($0.text), "on": .bool($0.on)]) }),
            "buttons": .list(buttons.map { .record(["id": .string($0.id), "title": .string($0.title), "style": .string($0.style.rawValue)]) }),
        ], width: width) { value in
            guard case let .record(result)? = value else { done(nil, options.map(\.on)); return }
            done(result["button"]?.asString, (result["options"]?.asList ?? []).map(\.isTruthy))
        }
    }

    @MainActor
    public func alert(title: String = "", text: String = "", options: [(text: String, on: Bool)] = [], buttons: [Button]) async -> (button: String?, options: [Bool]) {
        await withCheckedContinuation { continuation in
            openAlert(title: title, text: text, options: options, buttons: buttons) { continuation.resume(returning: ($0, $1)) }
        }
    }

    /// A notice with OK.
    public func info(title: String = "", text: String, done: (() -> Void)? = nil) {
        openAlert(title: title, text: text, buttons: [Button("ok", strings("Alert.OK", fallback: "OK"), .accent)]) { _, _ in done?() }
    }

    /// The Mac's verifyAlert: Cancel and `ok`; true when `ok` was pressed.
    @MainActor
    public func confirm(title: String = "", text: String = "", ok: String? = nil, cancel: String? = nil, destructive: Bool = false) async -> Bool {
        await alert(title: title, text: text, buttons: confirmButtons(ok: ok, cancel: cancel, destructive: destructive)).button == "ok"
    }

    func confirmButtons(ok: String?, cancel: String?, destructive: Bool) -> [Button] {
        [Button("ok", ok?.nonEmpty ?? strings("Alert.OK", fallback: "OK"), destructive ? .red : .accent),
         Button("cancel", cancel?.nonEmpty ?? strings("Alert.Cancel", fallback: "Cancel"))]
    }

    // MARK: Toast

    /// A short notice at the window's bottom that goes away by itself.
    /// With `onTap` it is a button: `[Read More]()` in the text, or `link`, is its last line (showModalText's callback).
    public func toast(_ text: String, title: String = "", link: String = "", seconds: Double = 3, onTap: (() -> Void)? = nil) {
        let words = Self.toastWords(text, link: link)
        if toastView == nil {
            toastView = try? compile("alkugram.toast", Screens.declarations([]))
            toastView?.passesThroughUnpainted = true
        }
        guard let toastView, let parent = view.superview else { return }
        toastView.removeFromSuperview()
        parent.addSubview(toastView)
        toastView.frame = view.frame
        toastView.runtime.set("w", .num(Double(view.frame.width)))
        toastView.runtime.set("h", .num(Double(view.frame.height)))
        toastView.runtime.set("title", .string(title))
        toastView.runtime.set("text", .string(words.text))
        toastView.runtime.set("link", .string(onTap == nil ? "" : words.link))
        toastView.onEmit = { [weak self] name, _ in
            guard name == "link", let onTap else { return }
            self?.hideToast()
            onTap()
        }
        toastView.runtime.set("shown", .bool(true))
        toastCount += 1
        let count = toastCount
        LoomTransaction.flush()
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.toastCount == count else { return }
            toastView.runtime.set("shown", .bool(false))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { if self.toastCount == count { toastView.removeFromSuperview() } }
        }
    }

    /// "Subscribe to **Premium**. [Read More]()": the words, and the link's.
    static func toastWords(_ text: String, link: String = "") -> (text: String, link: String) {
        var words = text.replacingOccurrences(of: "**", with: ""), link = link
        if let open = words.range(of: "["), let close = words.range(of: "]()", range: open.upperBound..<words.endIndex) {
            link = String(words[open.upperBound..<close.lowerBound])
            words.removeSubrange(open.lowerBound..<close.upperBound)
        }
        return (words.trimmingCharacters(in: .whitespacesAndNewlines), link)
    }

    /// Takes the notice away before its time ("Loading…", once the answer is here).
    public func hideToast() {
        toastCount += 1
        let count = toastCount
        toastView?.runtime.set("shown", .bool(false))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in if let self, self.toastCount == count { self.toastView?.removeFromSuperview() } }
    }

    // MARK: The `ui` library

    /// Gives a `ui` library this window's alerts, menus and toasts. A page's own `onDone`/`onResult` stays with its owner.
    public func connect(_ ui: SettingsUILibrary) {
        ui.onAlert = { [weak self] title, text, options, buttons, done in
            guard let self else { return }
            self.openAlert(title: title, text: text, options: options, buttons: buttons, done: done)
        }
        ui.onConfirm = { [weak self] title, text, ok, destructive, yes in
            guard let self else { return }
            self.openAlert(title: title, text: text, buttons: self.confirmButtons(ok: ok, cancel: nil, destructive: destructive)) { id, _ in if id == "ok" { yes() } }
        }
        ui.onMenu = { [weak self] in self?.onMenu?($0, $1) }
        ui.onToast = { [weak self] text, title in self?.toast(text, title: title) }
        ui.onPickDate = { [weak self] in self?.onPickDate?($0, $1, $2, $3) }
        ui.strings = strings
    }

    // MARK: Closing

    /// Closes a modal as its close button does: a document with `on close()` may refuse.
    public func cancel(_ modal: Modal) {
        guard !modal.closing else { return }
        if modal.view.handle("close") { return }
        finish(modal, nil)
    }

    public func closeAll() { for modal in stack.reversed() { finish(modal, nil) } }

    func finish(_ modal: Modal, _ value: Value?) {
        guard !modal.closing, let index = stack.firstIndex(where: { $0 === modal }) else { return }
        modal.closing = true
        stack.remove(at: index)
        modal.view.onUpdate = nil
        if let window = view.superview { Motion.closeCard([modal.chrome, modal.view], in: window) }
        modal.view.runtime.cancelScheduledActions()
        modal.view.removeFromSuperview()
        modal.chrome.removeFromSuperview()
        view.isHidden = stack.isEmpty
        if let before = modal.responderBefore, before !== view.window { view.window?.makeFirstResponder(before) } else { view.window?.makeFirstResponder(nil) }
        let done = modal.done
        modal.done = nil
        if stack.isEmpty { onOpenChange?(false) }
        // After the document's action has returned: it may still be running in the view that has just gone.
        DispatchQueue.main.async { withExtendedLifetime(modal) { done?(value); LoomTransaction.flush() } }
    }

    // MARK: Keys

    func primary(_ modal: Modal) {
        guard !modal.closing, !modal.isLoading else { return }
        if modal.onPrimary?() == true { return }
        modal.view.handle("primary")
    }

    /// Escape and Return for the top modal: nil when none is open, else whether the key was used; a key it did not use
    /// belongs to the focused field, never to the window behind.
    public func key(_ keyCode: Int) -> Bool? {
        guard let modal = stack.last else { return nil }
        let view = modal.view
        if modal.onKey?(keyCode) == true { return true }
        switch keyCode {
        case 53:
            if view.fieldKey("escape", send: false) || view.handleTaking("key", [.string("escape"), .list([])]) { return true }
            cancel(modal)
            return true
        case 36, 76:
            if view.fieldKey("return", send: false) || view.handleTaking("key", [.string("return"), .list([])]) { return true }
            if view.focusedFieldId != nil, modal.onEmit != nil || view.runtime.document.handlers.contains(where: { $0.name == "submit" }) { return false }
            guard let event = modal.meta["returnKey"]?.asString ?? (modal.document == "alkugram.modal.alert" ? "primary" : nil) else { return true }
            if event == "primary" { primary(modal) } else { view.handle(event) }
            return true
        default:
            return false
        }
    }

    // MARK: Layout

    func layoutAll() { for modal in stack { layout(modal) } }

    private static func scroll(_ element: Element) -> Element? {
        if element.kind == .scroll { return element }
        for child in element.children { if let found = scroll(child) { return found } }
        return nil
    }

    private var laying = false

    /// Sizes the card to the document (its first scroll view's content, or `meta height`), at most the window's height
    /// less 130, and centres it.
    func layout(_ modal: Modal) {
        guard !laying, !modal.closing, stack.contains(where: { $0 === modal }) else { return }
        laying = true
        defer { laying = false }
        let size = view.bounds.size
        let meta = modal.meta, runtime = modal.view.runtime
        func slot(_ key: String) -> Value? { meta[key]?.asString.flatMap { runtime.value(of: $0) } }
        // A document may set its title to a string's key (stickers.set.loom, poll.newtodo.loom).
        let title = slot("titleState")?.asString.map { strings($0) } ?? modal.title ?? ""
        let subtitle = slot("subtitleState")?.asString.map { strings($0) } ?? ""
        let close = meta["closeButton"]?.isTruthy == true
        let header: CGFloat = meta["header"] == .bool(false) || (title.isEmpty && subtitle.isEmpty && !close) ? 0 : 56
        var image = "", inset = 6.0
        var button = modal.button ?? "", enabled = true, loading = modal.isLoading, destructive = meta["buttonStyle"]?.asString == "destructive", hidden = false
        if case let .record(state)? = slot("buttonState") {
            if let text = state["title"]?.asString, !text.isEmpty, modal.button != "" { button = strings(text) }
            enabled = state["enabled"]?.isTruthy ?? true
            loading = loading || state["loading"]?.isTruthy == true
            destructive = state["destructive"]?.isTruthy ?? destructive
            hidden = state["hidden"]?.isTruthy == true
            image = state["image"]?.asString ?? ""
            inset = state["imageInset"]?.asDouble ?? 6
        }
        if let value = slot("buttonEnabled") { enabled = value.isTruthy }
        // A fixed height comes with a hidden button's place (stickers.set.loom): without the button the card ends there.
        let footer: CGFloat = button.isEmpty || (hidden && meta["rightButton"] != nil) ? 0 : 60
        var right = ""
        if case let .record(state)? = slot("rightButton"), state["hidden"]?.isTruthy != true { right = state["image"]?.asString ?? "" }
        // `meta fills`: an editor over the whole window less 40 points a side, as the Mac sizes it.
        let fills = meta["fills"]?.isTruthy == true, whole = meta["fullScreen"]?.isTruthy == true && meta["modalBackground"]?.asString == "clear"
        let width = whole ? size.width : fills ? max(280, size.width - 80) : max(280, min(modal.width, size.width - 40))
        let fixed = meta["size"]?.asString == "fixed" ? meta["height"]?.asDouble : meta["fixedHeight"]?.asDouble
        let available = max(100, min(900, size.height - 130 - footer))
        var height = min(available, CGFloat(fixed ?? meta["height"]?.asDouble ?? 300))
        if whole { height = size.height } else if fills { height = max(200, size.height - 80) } else if fixed == nil {
            if modal.view.frame.width != width { modal.view.frame = CGRect(x: 0, y: 0, width: width, height: available) }
            modal.view.updateNow()
            if let scroll = Self.scroll(runtime.root), scroll.contentSize.height > 0 { height = min(available, ceil(scroll.contentSize.height)) }
        }
        let total = header + height + footer
        let x = floor((size.width - width) / 2), y = whole ? 0 : max(10, floor((size.height - total) / 2))
        let frame = CGRect(x: x, y: y + header, width: width, height: height)
        if modal.view.frame != frame {
            modal.view.frame = frame
            if let name = meta["widthState"]?.asString { runtime.set(name, .num(Double(width))) }
            if let name = meta["heightState"]?.asString { runtime.set(name, .num(Double(height))) }
            modal.onFrame?(frame.size)
        }
        // The document covers the card's corners where there is no header or no buttons.
        var corners: LoomCACornerMask = []
        if header == 0 { corners.formUnion([.layerMinXMinYCorner, .layerMaxXMinYCorner]) }
        if footer == 0 { corners.formUnion([.layerMinXMaxYCorner, .layerMaxXMaxYCorner]) }
        modal.view.layer?.maskedCorners = corners
        modal.view.layer?.cornerRadius = corners.isEmpty ? 0 : 14
        if modal.chrome.frame.size != size { modal.chrome.frame = CGRect(origin: .zero, size: size) }
        // "none": the Mac's window shows its own material there; here the card has the document's colour.
        let named = meta["modalBackground"]?.asString ?? "background"
        let fill = named == "none" ? meta["background"]?.asString ?? "background" : named
        let record: [String: Value] = [
            "x": .num(Double(x)), "y": .num(Double(y)), "width": .num(Double(width)), "height": .num(Double(total)), "fill": .string(fill),
            "dim": .bool(stack.first === modal), "veil": .bool(meta["backdrop"]?.asString == "blur"), "bare": .bool(meta["modalBackground"]?.asString == "clear"), "title": .string(title), "subtitle": .string(subtitle), "header": .num(Double(header)), "close": .bool(close),
            "footer": .num(Double(footer)), "button": .string(button), "cancel": .string(modal.cancel ?? ""), "enabled": .bool(enabled),
            "loading": .bool(loading), "right": .string(right), "destructive": .bool(destructive), "hidden": .bool(hidden),
            "image": .string(image), "inset": .num(inset), "extra": .string(modal.extra),
        ]
        modal.chrome.runtime.set("w", .num(Double(size.width)))
        modal.chrome.runtime.set("h", .num(Double(size.height)))
        if record != modal.record {
            modal.record = record
            modal.chrome.runtime.set("m", .record(LoomRecord(record)))
            modal.chrome.updateNow() // in the same frame as the document
        }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// The right column while a Settings page is open, as Telegram for macOS shows a settings section beside the list:
/// the navigation bar (`alkugram.settings.bar.loom`: title and back button) over a stack of pages, the top one shown.
///
/// A `managed` page is driven as the Mac's LoomScreenController drives its screens: it gets `appear` and `reappear` when it
/// is shown, `removed` when it goes and `back` before it goes (a page with `on back()` leaves by itself through
/// `navigate.back`), and its meta fills the right of the bar: `done` with `doneState` (a record: title, enabled, loading,
/// hidden) or `doneEnabled` (a slot's name) emits `done`, `barButtons` (a list of {id, title or image, hidden}) emits `barButton(id)`, `rightButton` (a
/// record: image, label, hidden) emits `rightButton`. `titleState` names the page's title, `widthState` is told the page's
/// width, and while the state `search` names is true a search field stands in the bar: `search(text)`, and `key("search")`
/// when it is closed. `scrollEnd` comes when less than a page is left under the one shown.
public final class SettingsDetailView: LoomCoreView {
    public struct Page {
        public let view: LoomView
        public var title: String
        /// The string the title came from, for a language change.
        public let key: String
        public let managed: Bool
        public var name: String
    }

    public let bar: LoomView
    public private(set) var stack: [Page] = []
    /// The Done button's title of pages that have one (the Mac's `meta done`), by page.
    private var doneTitles: [ObjectIdentifier: String] = [:]
    /// Localizes the bar's titles that a managed page names.
    public var localize: (String) -> String = { $0 }
    /// All pages were closed.
    public var onClear: (() -> Void)?
    /// The top page was left for the one under it; its document's name.
    public var onPop: ((String) -> Void)?
    /// The bar's height (NavigationBarStyle.defaultHeight) and where the page under it starts (NavigationBarView.contentTopInset).
    public static let barHeight: CGFloat = 64, contentTop: CGFloat = 50

    public init(bar: LoomView) {
        self.bar = bar
        super.init(frame: .zero)
        bar.passesThroughUnpainted = true
        addSubview(bar)
    }

    public required init?(coder: NSCoder) { nil }

    /// A page comes over the one before with its own bar and leaves it again as on the Mac, whose pages each have one
    /// (NavigationViewController.show): here the bar that leaves is a picture.
    private let slider = PaneSlide()
    private func slide(push: Bool, _ old: LoomView?, _ new: LoomView?, picture: PictureView?) {
        guard let old, let new, let picture else { return }
        layer?.masksToBounds = true
        addSubview(picture)
        slider.start(page: push ? [new, bar] : [old, picture], list: push ? [old, picture] : [new, bar], opening: push, room: bounds.width, leading: 0)
        slider.after { [weak picture, weak bar, weak self] in
            picture?.removeFromSuperview()
            guard let self else { return }
            bar?.isHidden = false
            for page in self.stack { page.view.isHidden = page.view !== self.top }
        }
    }
    private var slides: Bool { window != nil && superview != nil && !isHidden && bounds.width > 0 && Motion.allowed }

    public var top: LoomView? { stack.last?.view }

    public func push(_ view: LoomView, title: String, key: String = "", name: String = "", managed: Bool = false) {
        slider.finish()
        let old = stack.last?.view, picture = old != nil && slides ? PictureView(of: bar) : nil
        let own = view.hostedLayers
        view.hostedLayers = { AuthAnimationLayer.make($0.style.image) ?? own?($0) }
        stack.last?.view.isHidden = true
        unfocused = managed && view.runtime.document.meta["done"] != nil ? view : nil
        stack.append(Page(view: view, title: title, key: key, managed: managed, name: name))
        addSubview(view)
        bar.removeFromSuperview()
        addSubview(bar)
        layoutPages()
        if managed {
            view.onUpdate = { [weak self, weak view] _ in
                guard let self, let view, self.top === view else { return }
                self.updateBar()
                self.focusFirstField(view)
            }
            // Return in a field presses Done, unless the page takes it itself.
            view.onEmit = { [weak self, weak view] name, _ in
                guard name == "submit", let self, let view, self.top === view, self.bar.runtime.value(of: "done")?.text.isEmpty == false,
                      self.bar.runtime.value(of: "doneEnabled") == .bool(true) else { return }
                view.handle("done")
            }
            Self.watchScrollEnd(view)
            view.handle("appear")
        }
        updateBar()
        slide(push: true, old, view, picture: picture)
        focusFirstField(view)
    }

    /// `scrollEnd`, as the Mac's LoomScreenController sends it.
    public static func watchScrollEnd(_ view: LoomView) {
        var last: CGFloat = 0
        view.onScroll = { [weak view] scroll in
            let y = scroll.scrollOffset.y
            defer { last = y }
            if y > last, scroll.contentSize.height - y - scroll.frame.height <= scroll.frame.height { view?.handle("scrollEnd") }
        }
    }

    /// The first field of a page with a Done takes the keyboard, as on the Mac: once, when it is there (a page may load first).
    private func focusFirstField(_ view: LoomView) {
        guard let page = stack.last, page.managed, page.view === view, unfocused === view, let field = view.firstTextInputResponder() else { return }
        unfocused = nil
        view.window?.makeFirstResponder(field)
    }
    /// The page whose first field has not had the keyboard yet.
    private weak var unfocused: LoomView?

    /// Removes the top page; false when there was none.
    @discardableResult
    public func pop() -> Bool {
        slider.finish()
        guard stack.last != nil else { return false }
        let picture = stack.count > 1 && slides ? PictureView(of: bar) : nil
        let last = stack.removeLast()
        // What slides away is there until it is out of the window.
        if picture == nil { leave(last) }
        onPop?(last.name)
        stack.last?.view.isHidden = false
        layoutPages()
        if let page = stack.last, page.managed { page.view.handle("reappear") }
        updateBar()
        if picture != nil {
            slide(push: false, last.view, stack.last?.view, picture: picture)
            slider.after { [weak self] in self?.leave(last) }
        }
        return true
    }

    /// Removes the pages under the top one whose document's name starts so: a flow's new first page takes their place.
    public func removeBelowTop(named prefix: String) {
        slider.finish()
        guard let top = stack.popLast() else { return }
        while let page = stack.last, page.name.hasPrefix(prefix) {
            stack.removeLast()
            leave(page)
        }
        stack.append(top)
    }

    public func clear() {
        slider.finish()
        while let page = stack.popLast() { leave(page) }
        doneTitles.removeAll()
        onClear?()
    }

    private func leave(_ page: Page) {
        doneTitles[ObjectIdentifier(page.view)] = nil
        page.view.onUpdate = nil
        if page.managed { page.view.handle("removed") }
        page.view.removeFromSuperview()
    }

    /// The bar's back button or Escape: true when the page leaves by itself (or refuses).
    public func handlesBack() -> Bool {
        guard let page = stack.last, page.managed else { return false }
        return page.view.handle("back")
    }

    /// The bar's own events for a managed page: its Done and its buttons.
    public func handleBar(_ name: String, _ args: [Value]) -> Bool {
        guard let page = stack.last, page.managed, ["done", "barButton", "search", "searchClosed"].contains(name) else { return false }
        if name == "searchClosed" { return page.view.handle("key", [.string("search")]) }
        if name == "barButton", args.first == .string("rightButton") { return page.view.handle("rightButton") }
        return page.view.handle(name, args)
    }

    /// Another title for a page (the host's own, or one it learnt later).
    public func setTitle(_ title: String, of view: LoomView) {
        guard let index = stack.firstIndex(where: { $0.view === view }), stack[index].title != title else { return }
        stack[index].title = title
        updateBar()
    }

    /// Titles change with the language.
    public func retitle(_ title: (String) -> String) {
        for index in stack.indices { stack[index].title = title(stack[index].key) }
        updateBar()
    }

    /// Gives the top page a Done button on the right of the bar ("" removes it); the bar emits `done`.
    public func setDone(_ title: String) {
        guard let top else { return }
        doneTitles[ObjectIdentifier(top)] = title.isEmpty ? nil : title
        updateBar()
    }

    private func updateBar() {
        var done = top.flatMap { doneTitles[ObjectIdentifier($0)] } ?? "", enabled = true, loading = false
        var buttons: [Value] = [], searching = false
        if let page = stack.last, page.managed {
            let meta = page.view.runtime.document.meta
            if let title = meta["done"]?.asString { done = localize(title) }
            if let name = meta["doneEnabled"]?.asString { enabled = page.view.runtime.value(of: name)?.isTruthy == true }
            if let name = meta["doneState"]?.asString, case let .record(state)? = page.view.runtime.value(of: name) {
                if let title = state["title"]?.asString { done = localize(title) }
                if state["enabled"] == .bool(false) { enabled = false }
                loading = state["loading"] == .bool(true)
                if state["hidden"] == .bool(true) { done = "" }
            }
            if let name = meta["barButtons"]?.asString {
                buttons = (page.view.runtime.value(of: name)?.asList ?? []).compactMap {
                    guard case let .record(button) = $0, button["hidden"] != .bool(true) else { return nil }
                    return .record(["id": button["id"] ?? .null, "title": .string(button["title"].map { $0.isNull ? "" : localize($0.text) } ?? ""), "image": button["image"] ?? .string(""), "label": .string(button["label"].map { localize($0.text) } ?? "")])
                }
            }
            if let name = meta["rightButton"]?.asString, case let .record(button)? = page.view.runtime.value(of: name), button["hidden"] != .bool(true) {
                buttons.append(.record(["id": .string("rightButton"), "title": .string(""), "image": button["image"] ?? .string(""), "label": .string(localize(button["label"]?.text ?? ""))]))
            }
            if let name = meta["titleState"]?.asString, let title = page.view.runtime.value(of: name)?.text, !title.isEmpty { stack[stack.count - 1].title = localize(title) }
            if let name = meta["search"]?.asString { searching = page.view.runtime.value(of: name) == .bool(true) }
        }
        for (name, value) in [("title", Value.string(stack.last?.title ?? "")), ("done", .string(done)), ("doneEnabled", .bool(enabled)),
                              ("doneLoading", .bool(loading)), ("buttons", .list(buttons)), ("searching", .bool(searching))] where bar.runtime.value(of: name) != value {
            bar.runtime.set(name, value)
            if name == "searching", searching {
                bar.runtime.set("query", .string(""))
                DispatchQueue.main.async { [weak bar] in if let bar, let field = bar.firstTextInputResponder() { bar.window?.makeFirstResponder(field) } }
            }
        }
    }

    public override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        layoutPages()
    }

    private func layoutPages() {
        let size = bounds.size
        bar.frame = CGRect(x: 0, y: 0, width: size.width, height: Self.barHeight)
        bar.runtime.set("w", .double(Double(size.width)))
        for page in stack {
            page.view.frame = CGRect(x: 0, y: Self.contentTop, width: size.width, height: max(0, size.height - Self.contentTop))
            if page.managed, let name = page.view.runtime.document.meta["widthState"]?.asString { page.view.runtime.set(name, .double(Double(size.width))) }
        }
    }
}

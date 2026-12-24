import AlkuCore
import Foundation
import LoomCore
import LoomUICore

/// The app's context menus. With `native` set they open as native popups (`NativeMenus`: Loom's `LoomMenuPresenter`,
/// GtkPopovers that may reach past the window, with submenus and shortcuts); otherwise, or when the window cannot open
/// popups, this is the model of `alkugram.app.menu.loom`: a context menu drawn inside the window. It lays out the items as Telegram for macOS's Loom menu does (prelude.loom's `Menu`/`MenuRow`/`MenuSeparator`
/// in a `LoomMenuPanel`) and, for messages, the quick-reaction strip above it (ContextAddReactionsListView placed by
/// `LoomMenuPresenter.topPanelFrame`), and keeps both inside the window.
public final class MenuOverlay {
    // prelude.loom Menu: 5 points above and below the rows; MenuRow: a 26-point button with 1 point above and below,
    // inset 5 from the card and 9 inside; MenuSeparator: a line with 2 points above and below.
    public static let rowHeight: CGFloat = 28
    public static let separatorHeight: CGFloat = 5
    public static let padding: CGFloat = 5
    /// LoomMenuPanel.cornerRadius
    public static let cornerRadius: CGFloat = 12
    /// LoomMenuPresenter.minWidth
    public static let minWidth: CGFloat = 100
    static let font = LoomShapedFont.systemFont(ofSize: 13)

    // The reaction strip (ContextAddReactionsListView): 37-by-34 cells 3 points apart, at most 7 plus the expand
    // button's place, in a 40-point capsule 10 points above the menu that reaches 30 points past its right edge.
    public static let reactionCell = CGSize(width: 37, height: 34)
    public static let reactionSpacing: CGFloat = 3
    public static let reactionBarHeight: CGFloat = 40
    public static let reactionMax = 7
    static let reactionGap: CGFloat = 10
    static let reactionOverhang: CGFloat = 30

    public private(set) var isOpen = false
    public private(set) var items: [MenuItem] = []
    public private(set) var reactions: [String] = []
    private var onPick: ((String) -> Void)?
    private var onReact: ((String) -> Void)?
    private var onMoreReactions: (() -> Void)?
    /// Called with the document's `m` record whenever the menu opens or closes.
    public var onChange: ((Value) -> Void)?
    /// Native menus (branch mac4-desktop); nil or failing: the menu is drawn in the window.
    public var native: NativeMenus?
    /// Whether the open menu is a native popup.
    public private(set) var isNative = false
    /// The strip's capsule in the window and the reactions in it, of the last menu drawn in the window: the full picker
    /// opens over it (NativeMenus.expandedStrip is a popup's).
    public private(set) var strip: (bar: CGRect, visible: [String]) = (.zero, [])
    /// Where in the window the reaction that is being picked stands in that strip (a popup's: NativeMenus.pickedReaction).
    public private(set) var pickedReaction: CGPoint?

    public init() {}

    /// The middle of a reaction's cell in the strip drawn in the window (alkugram.app.menu.loom).
    func reactionPlace(_ key: String) -> CGPoint? {
        guard strip.bar.width > 0, let index = strip.visible.firstIndex(of: key) else { return nil }
        let step = Self.reactionCell.width + Self.reactionSpacing, count = CGFloat(strip.visible.count)
        let inset = count < 6 ? (strip.bar.width - count * step) / 2 : 0
        return CGPoint(x: strip.bar.minX + inset + 1 + CGFloat(index) * step + Self.reactionCell.width / 2, y: strip.bar.midY)
    }

    /// Opens the menu with its top-left corner at `point` (its top-right corner with `alignRight`), flipped or moved
    /// so that it stays inside `bounds`. `title` gives an item's localized title, `shortcut` its key hint.
    /// `reactions` (MessageReactions' keys) puts the quick-reaction strip above the menu; `react` gets the one clicked,
    /// `chosen` are marked, and `moreReactions` (its expand button; nil: none) opens the full picker.
    /// `submenu` gives an item's submenu: native menus show it beside the item; the in-window menu has none and picks
    /// the item itself (its owner then opens the second menu in its place).
    public func open(_ items: [MenuItem], at point: CGPoint, alignRight: Bool = false, in bounds: CGSize,
                     title: (MenuItem) -> String, shortcut: (MenuItem) -> String = { MessageMenu.shortcutText($0.shortcut) },
                     submenu: ((MenuItem) -> MenuSubmenu?)? = nil,
                     reactions: [String] = [], chosen: Set<String> = [], react: ((String) -> Void)? = nil, moreReactions: (() -> Void)? = nil,
                     pick: @escaping (String) -> Void) {
        if let native, native.enabled {
            if isOpen, !isNative { close() }
            let opened = native.present(items, at: point, alignRight: alignRight, width: Self.width(items, title: title, shortcut: shortcut),
                                        title: title, shortcut: shortcut, submenu: submenu, reactions: reactions, chosen: chosen,
                                        react: { [weak self] emoji in self?.react?(emoji) },
                                        moreReactions: moreReactions == nil ? nil : { [weak self] in self?.more?() },
                                        pick: { [weak self] id in self?.picked?(id) },
                                        closed: { [weak self] in self?.nativeClosed() })
            if opened {
                self.items = items
                self.reactions = reactions
                isOpen = true
                isNative = true
                strip = (.zero, [])
                onPick = pick
                onReact = react
                onMoreReactions = moreReactions
                // The native presenter calls back after it closed: these keep the callbacks it reports to.
                let (p, r, m) = (pick, react, moreReactions)
                picked = { [weak self] id in self?.finish(); p(id) }
                self.react = { [weak self] emoji in self?.finish(); r?(emoji) }
                more = { [weak self] in self?.finish(); m?() }
                return
            }
        }
        self.items = items
        self.reactions = reactions
        onPick = pick
        onReact = react
        onMoreReactions = moreReactions
        isOpen = true
        isNative = false
        let layout = Self.layout(items, at: point, alignRight: alignRight, in: bounds, title: title, shortcut: shortcut, reactions: reactions, fields: native?.fields ?? [:])
        strip = Self.strip(of: layout)
        onChange?(layout)
    }

    /// Opens a submenu in the place of the menu it belongs to (the in-window menu has no submenus beside it).
    public func openInPlace(_ sub: MenuSubmenu, at point: CGPoint, alignRight: Bool, in bounds: CGSize, opened: (([MenuItem]) -> Void)? = nil) {
        open(sub.items, at: point, alignRight: alignRight, in: bounds, title: { sub.title($0) + (sub.checked.contains($0.id) ? " ✓" : "") },
             submenu: sub.submenu) { [weak self] id in
            if let item = sub.items.first(where: { $0.id == id }), let next = sub.submenu?(item) {
                self?.openInPlace(next, at: point, alignRight: alignRight, in: bounds, opened: opened)
            } else { sub.pick(id) }
        }
        opened?(sub.items)
    }

    // The open native menu's callbacks.
    private var picked: ((String) -> Void)?
    private var react: ((String) -> Void)?
    private var more: (() -> Void)?

    private func finish() {
        isOpen = false
        isNative = false
        onPick = nil
        onReact = nil
        onMoreReactions = nil
        picked = nil
        react = nil
        more = nil
    }

    /// The native menu closed without a pick (a click outside, Escape).
    private func nativeClosed() {
        guard isNative else { return }
        // A pick arrives a moment later (the presenter reports it before closing): keep its callbacks until then.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isNative, self.native?.isOpen != true else { return }
            self.finish()
        }
    }

    public func close() {
        guard isOpen else { return }
        if isNative {
            native?.close()
            finish()
            return
        }
        isOpen = false
        onPick = nil
        onReact = nil
        onMoreReactions = nil
        onChange?(.record(["open": .bool(false), "x": .num(0), "y": .num(0), "w": .num(200), "h": .num(0), "items": .list([]),
                           "r": .record(["show": .bool(false), "x": .num(0), "y": .num(0), "w": .num(0), "list": .list([])])]))
    }

    /// Escape closes a menu drawn in the window; a popup's own window has the keyboard and does it itself.
    public func takesEscape(_ keyCode: Int) -> Bool {
        guard keyCode == 53, isOpen, !isNative else { return false }
        close()
        return true
    }

    /// The document's `menu` events: ("pick", id), ("react", emoji), ("moreReactions", ""), ("close", "") or ("slide", value).
    public func handle(_ args: [Value]) {
        let kind = args.first?.asString
        if kind == "slide" { if args.count > 1, let value = args[1].asDouble { native?.onSlide?(value) }; return }
        let id = args.count > 1 ? args[1].asString ?? "" : ""
        let pick = onPick, react = onReact, more = onMoreReactions
        close()
        switch kind {
        case "pick" where !id.isEmpty: pick?(id)
        case "react" where !id.isEmpty:
            pickedReaction = reactionPlace(id)
            react?(id)
            pickedReaction = nil
        case "moreReactions": more?()
        default: break
        }
    }

    /// Picks an item as if it were clicked (for the command line's shots and checks): a native menu's row is clicked
    /// in its popup (a submenu's row opens the submenu).
    public func pick(_ id: String) {
        if isNative, native?.activate(id) == true { return }
        handle([.string("pick"), .string(id)])
    }

    /// Highlights an item as the pointer would (for shots).
    public func hover(_ id: String) {
        if isNative { native?.highlight(id) }
    }

    /// prelude.loom's Menu shortens a one-line title longer than 30 characters to 27 and "...".
    static func shortened(_ title: String) -> String {
        title.count > 30 ? String(title.prefix(27)) + "..." : title
    }

    /// The menu's width: MenuRow's 9 + icon 18 + 6 + title + spacer (20 with a key, 23 with a submenu) + key +
    /// chevron + 9, inside the card's 5-point insets.
    static func width(_ items: [MenuItem], title: (MenuItem) -> String, shortcut: (MenuItem) -> String) -> CGFloat {
        let hasIcons = items.contains { !$0.icon.isEmpty }
        var widest: CGFloat = 0
        for item in items where item.kind != .separator {
            let key = shortcut(item)
            var width = 9 + (hasIcons ? 24 : 0) + ChatPaneLibrary.width(shortened(title(item)), font) + 9
            if !key.isEmpty { width += 20 + ChatPaneLibrary.width(key, font) }
            if item.submenu { width += 23 + 2 + 6 }
            widest = max(widest, width)
        }
        return min(360, max(minWidth, ceil(widest) + 10))
    }

    /// Where a layout has its reaction strip.
    static func strip(of layout: Value) -> (bar: CGRect, visible: [String]) {
        func record(_ value: Value?) -> LoomRecord { if case .record(let fields)? = value { fields } else { [:] } }
        let r = record(record(layout)["r"])
        func number(_ name: String) -> Double { r[name]?.asDouble ?? 0 }
        guard number("w") > 0 else { return (.zero, []) }
        let shown = (r["list"]?.asList ?? []).compactMap { record($0)["e"]?.asString }
        return (CGRect(x: number("x"), y: number("y"), width: number("w"), height: Double(reactionBarHeight)), shown)
    }

    static func layout(_ items: [MenuItem], at point: CGPoint, alignRight: Bool, in bounds: CGSize, title: (MenuItem) -> String,
                       shortcut: (MenuItem) -> String = { MessageMenu.shortcutText($0.shortcut) }, reactions: [String] = [], fields: [String: [String: Value]] = [:]) -> Value {
        var y = padding
        var widest: CGFloat = 0
        var rows: [Value] = []
        let hasIcons = items.contains { !$0.icon.isEmpty }
        for item in items {
            switch item.kind {
            case .separator:
                rows.append(.record(["id": .string("sep\(rows.count)"), "kind": .string("separator"), "title": .string(""), "y": .num(Double(y)),
                                     "red": .bool(false), "icon": .string(""), "key": .string(""), "sub": .bool(false)]))
                y += separatorHeight
            case .action, .info:
                let text = shortened(title(item))
                let key = shortcut(item)
                // MenuRow: 9 + icon 18 + 6 + title + spacer (20 with a key, 23 with a submenu) + key + chevron + 9.
                var width = 9 + (hasIcons ? 24 : 0) + ChatPaneLibrary.width(text, font) + 9
                if !key.isEmpty { width += 20 + ChatPaneLibrary.width(key, font) }
                if item.submenu { width += 23 + 2 + 6 }
                widest = max(widest, width)
                // A slider row (NativeMenus.fields): the Mac's VolumeMenuItemView, 159 wide with 10 at each side.
                if let slider = fields[item.id] {
                    widest = max(widest, 179)
                    rows.append(.record(LoomRecord(["id": .string(item.id), "title": .string(text), "y": .num(Double(y))].merging(slider) { $1 })))
                    y += rowHeight
                    continue
                }
                rows.append(.record(["id": .string(item.id), "kind": .string(item.kind == .info ? "info" : "action"), "title": .string(text),
                                     "y": .num(Double(y)), "red": .bool(item.destructive), "icon": .string(item.icon.isEmpty || item.icon.hasPrefix("photoEditor.") ? item.icon : "icon.menu." + item.icon),
                                     "key": .string(key), "sub": .bool(item.submenu)]))
                y += rowHeight
            }
        }
        let height = y + padding
        let width = min(360, max(minWidth, ceil(widest) + 10))
        var x = alignRight ? point.x - width : point.x
        var top = point.y
        if x + width > bounds.width - 6 { x = alignRight ? bounds.width - 6 - width : point.x - width }
        if top + height > bounds.height - 6 { top = max(6, point.y - height) }
        x = max(6, x)
        // The strip above the menu: when there is no room above it, the menu moves down to make some.
        let list = Array(reactions.filter { MessageReactions.customId($0) == nil }.prefix(reactionMax))
        var strip: Value = .record(["show": .bool(false), "x": .num(0), "y": .num(0), "w": .num(0), "list": .list([])])
        if !list.isEmpty {
            let step = reactionCell.width + reactionSpacing
            let barWidth = CGFloat(list.count) * step + step
            let room = reactionBarHeight + reactionGap + 6
            if top < room { top = min(room, max(6, bounds.height - 6 - height)) }
            var bx = x + width + reactionOverhang - barWidth
            bx = min(max(6, bx), bounds.width - 6 - barWidth)
            let by = max(6, top - reactionGap - reactionBarHeight)
            // ContextAddReactionsListView centres fewer than six reactions in the bar.
            let inset: CGFloat = list.count < 6 ? (barWidth - CGFloat(list.count) * step) / 2 : 0
            strip = .record(["show": .bool(true), "x": .num(Double(bx)), "y": .num(Double(by)), "w": .num(Double(barWidth)),
                             "inset": .num(Double(inset)),
                             "list": .list(list.enumerated().map { .record(["i": .num(Double($0.offset)), "e": .string($0.element), "t": .string(MessageReactions.display($0.element))]) })])
        }
        return .record(["open": .bool(true), "x": .num(Double(x)), "y": .num(Double(top)), "w": .num(Double(width)), "h": .num(Double(height)),
                        "items": .list(rows), "r": strip])
    }
}

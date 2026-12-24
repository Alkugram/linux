import AlkuCore
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// A submenu of a `MenuOverlay` item: its items, their titles and what picking one does.
public struct MenuSubmenu {
    public var items: [MenuItem]
    public var title: (MenuItem) -> String
    public var pick: (String) -> Void
    /// An item's own submenu (Sound inside Mute).
    public var submenu: ((MenuItem) -> MenuSubmenu?)?
    /// The pointer rests on an item (native menus only).
    public var hover: ((String) -> Void)?
    /// The items with a check mark at the right.
    public var checked: Set<String> = []
    /// A click on the item this submenu belongs to picks that item (Unmute, whose submenu has Sound).
    public var parentPicks = false

    public init(items: [MenuItem], title: @escaping (MenuItem) -> String, submenu: ((MenuItem) -> MenuSubmenu?)? = nil,
                hover: ((String) -> Void)? = nil, checked: Set<String> = [], parentPicks: Bool = false, pick: @escaping (String) -> Void) {
        self.items = items
        self.title = title
        self.pick = pick
        self.submenu = submenu
        self.hover = hover
        self.checked = checked
        self.parentPicks = parentPicks
    }
}

/// Native menus (branch mac4-desktop): `MenuOverlay`'s menus opened by Loom's `LoomMenuPresenter`, each level a popup
/// surface over the window (a GtkPopover on Linux) that may reach past the window's edges, with submenus that open on
/// hover, keyboard navigation and Ctrl+letter shortcuts. The rows are `alkugram.native.menu.loom`, the Mac's rows;
/// a message's quick-reaction strip is the presenter's top panel (`alkugram.native.reactions.loom`), a glass capsule
/// in its own popup above the menu's top right corner, as the Mac's ContextAddReactionsListView.
public final class NativeMenus {
    /// One row of a level: what the presenter shows, and the submenu behind it.
    struct Row {
        var item: MenuItem
        var submenu: MenuSubmenu?
        /// The submenu's rows.
        var children: [Row] = []
    }

    /// Makes an empty `alkugram.native.menu` view (with the app's theme, for the icons).
    public let makeContent: () -> LoomView
    /// Makes an `alkugram.native.reactions` view, the reaction strip (with the theme's tint set).
    public var makeStrip: (() -> LoomView)?
    public weak var window: LoomWindow?
    public weak var view: LoomPlatformView?
    /// The popups' backdrop and fill, asked at each opening (the theme may have changed).
    public var style: () -> LoomMenuPresenter.Style
    /// Off: `MenuOverlay` draws its menus in the window (the `--in-window-menus` flag).
    public var enabled = true
    /// Whether root menus are kept inside the window (`--menus-past-window` turns it off).
    public var betterInside = true

    public private(set) var presenter: LoomMenuPresenter?
    /// The root level's content view.
    public private(set) var rootContent: LoomView?
    /// The open message menu's reaction strip (the presenter's top panel).
    public private(set) var strip: LoomView?
    private var rootRows: [Row] = []
    /// More fields of a root row's record (a slider's kind and values), by item id.
    public var fields: [String: [String: Value]] = [:]
    /// A slider row moved.
    public var onSlide: ((Double) -> Void)?

    public init(window: LoomWindow, view: LoomPlatformView, style: @escaping () -> LoomMenuPresenter.Style, makeContent: @escaping () -> LoomView) {
        self.window = window
        self.view = view
        self.style = style
        self.makeContent = makeContent
    }

    public var isOpen: Bool { presenter.map { !$0.isClosed } ?? false }

    /// The popups now on screen (the root level first, the reaction strip's last), for shots.
    public var windows: [LoomWindow] {
        guard isOpen, let presenter else { return [] }
        return presenter.windows + (presenter.topPanelWindow.map { [$0] } ?? [])
    }

    /// The reaction strip's view and size for `reactions` (ChatHistoryRowActions: a bar of
    /// `ContextAddReactionsListView.width(for:maxCount: 7, allowToAll: true)`, the view 20 wider and 60 high).
    /// Without the expand button (`more` off) the bar has no room for it; what does not fit scrolls.
    static func stripLayout(_ count: Int, more: Bool = true) -> (bar: CGFloat, inset: CGFloat, size: CGSize) {
        let step = MenuOverlay.reactionCell.width + MenuOverlay.reactionSpacing
        let n = CGFloat(min(count, MenuOverlay.reactionMax))
        let bar = n * step + (more ? step : 0)
        // The scroll view starts each cell 1 point in; fewer than six are centred in the bar.
        let inset = 1 + (count < 6 ? (bar - n * step) / 2 : 0)
        return (bar, inset, CGSize(width: bar + 20, height: MenuOverlay.reactionBarHeight + 20))
    }

    /// The strip's capsule in the window and the reactions that showed in it, when its expand button was clicked.
    public private(set) var expandedStrip: (bar: CGRect, visible: [String]) = (.zero, [])

    /// Where in the window the reaction that is being picked stands in the strip.
    public private(set) var pickedReaction: CGPoint?

    private func noteStrip(_ list: [String], _ width: CGFloat) {
        guard let window, let popup = presenter?.topPanelWindow else { expandedStrip = (.zero, []); return }
        let origin = CGPoint(x: popup.frame.minX - window.frame.minX + 10, y: popup.frame.minY - window.frame.minY + 5)
        let step = MenuOverlay.reactionCell.width + MenuOverlay.reactionSpacing
        let first = max(0, Int(((strip?.runtime.value(of: "sx")?.asDouble ?? 0) / Double(step)).rounded()))
        expandedStrip = (CGRect(origin: origin, size: CGSize(width: width, height: MenuOverlay.reactionBarHeight)),
                         Array(list.dropFirst(first).prefix(MenuOverlay.reactionMax)))
    }

    /// The menu's frame in screen coordinates.
    public var menuFrame: CGRect? { isOpen ? presenter?.menuFrame : nil }

    static func entry(_ item: MenuItem, title: String, key: String, submenu: [LoomMenuEntry], checked: Bool = false, indent: Bool = false) -> LoomMenuEntry {
        let kind: String
        switch item.kind {
        case .separator: kind = "separator"
        case .info: kind = "info"
        case .action: kind = "action"
        }
        let data: Value = .record([
            "title": .string(MenuOverlay.shortened(title)), "kind": .string(kind), "red": .bool(item.destructive),
            "icon": .string(item.icon.isEmpty || item.icon.hasPrefix("icon.") || item.icon.hasPrefix("photoEditor.") || item.icon.hasPrefix("avatar:") ? item.icon : "icon.menu." + item.icon), "key": .string(key), "indent": .bool(indent),
            "sub": .bool(!submenu.isEmpty), "enabled": .bool(true), "check": .bool(checked),
        ])
        var entry = LoomMenuEntry(title: title, separator: item.kind == .separator, key: key, submenu: submenu, data: data)
        entry.inert = item.kind == .info
        return entry
    }

    /// The presenter's entries for `items`: submenus, at any depth, come from `submenu`.
    static func entries(_ items: [MenuItem], title: (MenuItem) -> String, shortcut: (MenuItem) -> String,
                        submenu: ((MenuItem) -> MenuSubmenu?)?, checked: Set<String> = []) -> ([LoomMenuEntry], [Row]) {
        var entries: [LoomMenuEntry] = []
        var rows: [Row] = []
        // Among check marks an unchecked row keeps their column.
        let marked = items.contains { $0.icon == "menu_check_selected" }
        for item in items {
            let sub = item.kind == .action ? submenu?(item) : nil
            var (children, childRows): ([LoomMenuEntry], [Row]) = sub.map {
                Self.entries($0.items, title: $0.title, shortcut: { $0.detail }, submenu: $0.submenu, checked: $0.checked)
            } ?? ([], [])
            if sub?.hover != nil { for i in children.indices { children[i].hovers = true } }
            var made = entry(item, title: title(item), key: item.kind == .action ? shortcut(item) : "", submenu: children, checked: checked.contains(item.id),
                             indent: marked && item.icon.isEmpty)
            made.picksWithSubmenu = sub?.parentPicks ?? false
            entries.append(made)
            rows.append(Row(item: item, submenu: sub, children: childRows))
        }
        return (entries, rows)
    }

    /// The row at a presenter's path, and the submenu it is in (nil: the root menu).
    static func row(at path: [Int], in root: [Row]) -> (Row, MenuSubmenu?)? {
        var rows = root, owner: MenuSubmenu?, found: Row?
        for index in path {
            if let found { owner = found.submenu; rows = found.children }
            guard rows.indices.contains(index) else { return nil }
            found = rows[index]
        }
        return found.map { ($0, owner) }
    }

    /// The presenter's path to "mute/sound": item ids from the root on.
    func path(_ ids: String) -> [Int]? {
        var rows = rootRows, path: [Int] = []
        for id in ids.split(separator: "/") {
            guard let index = rows.firstIndex(where: { $0.item.id == id }) else { return nil }
            path.append(index)
            rows = rows[index].children
        }
        return path.isEmpty ? nil : path
    }

    /// Opens a menu with its top-left corner at `point` (window coordinates; its top-right corner with `alignRight`,
    /// `width` being the menu's expected width). Returns false when the window cannot open popups.
    /// `pick` gets the root item's id; a submenu item goes to its submenu's `pick`.
    func present(_ items: [MenuItem], at point: CGPoint, alignRight: Bool, width: CGFloat, title: (MenuItem) -> String,
                 shortcut: (MenuItem) -> String, submenu: ((MenuItem) -> MenuSubmenu?)?, reactions: [String],
                 chosen: Set<String> = [], react: @escaping (String) -> Void, moreReactions: (() -> Void)?,
                 pick: @escaping (String) -> Void, closed: @escaping () -> Void) -> Bool {
        guard enabled, let window, let view else { return false }
        close()
        // The menu's own entries purify separators away at the ends and in pairs; the rows follow what is shown.
        let (all, allRows) = Self.entries(items, title: title, shortcut: shortcut, submenu: submenu)
        var entries: [LoomMenuEntry] = [], rows: [Row] = []
        for (entry, row) in zip(all, allRows) {
            if entry.separator, entries.last?.separator ?? true { continue }
            entries.append(entry)
            rows.append(row)
        }
        if entries.last?.separator == true { entries.removeLast(); rows.removeLast() }
        guard !entries.isEmpty else { return false }
        for (index, row) in rows.enumerated() {
            guard let more = fields[row.item.id], case .record(var record) = entries[index].data else { continue }
            for (name, value) in more { record[name] = value }
            entries[index].data = .record(record)
        }
        rootRows = rows
        let list = reactions
        var made = 0
        let presenter = LoomMenuPresenter(entries: entries, style: style()) { [weak self] items in
            let content = self?.makeContent() ?? LoomView(document: Document(), frame: .zero)
            content.runtime.set("items", items)
            if made == 0 { self?.rootContent = content }
            made += 1
            return content
        }
        presenter.name = "alkugram"
        // The root level stays inside the window, where the in-window menu was and where a shot sees it (Wayland does
        // not tell where the window is, so the monitor's area is a guess); submenus may still open past its edge.
        presenter.betterInside = betterInside
        presenter.onPick = { [weak self] path in
            guard let self, let (row, owner) = Self.row(at: path, in: self.rootRows) else { return }
            let id = row.item.id
            // After the presenter closed: the pick may open another menu.
            DispatchQueue.main.async { if let owner { owner.pick(id) } else { pick(id) } }
        }
        presenter.onHover = { [weak self] path, _ in
            guard let self, let (row, owner) = Self.row(at: path, in: self.rootRows) else { return }
            owner?.hover?(row.item.id)
        }
        // The reaction strip: a click in it reaches it without closing the menu, so a reaction closes the menu here.
        if !list.isEmpty, let strip = makeStrip?() {
            let layout = Self.stripLayout(list.count, more: moreReactions != nil)
            strip.frame = CGRect(origin: .zero, size: layout.size)
            strip.runtime.set("w", .num(Double(layout.bar)))
            strip.runtime.set("inset", .num(Double(layout.inset)))
            strip.runtime.set("more", .bool(moreReactions != nil))
            strip.runtime.set("reactions", .list(list.enumerated().map { index, key in
                .record(["i": .num(Double(index)), "e": .string(MessageReactions.display(key)), "on": .bool(chosen.contains(key)),
                         "m": .string(MessageReactions.customId(key) == nil ? CustomEmoji.stillReactionPrefix + key : ReactionPicker.media(key))])
            }))
            strip.onEmit = { [weak self, weak presenter] name, args in
                guard let self, let presenter, self.presenter === presenter else { return }
                switch name {
                case "react":
                    guard let index = args.first?.asInt ?? args.first?.asDouble.map({ Int($0) }), list.indices.contains(index) else { return }
                    self.noteStrip(list, layout.bar)
                    let bar = self.expandedStrip.bar
                    if bar.width > 0, let strip = self.strip, let cell = strip.element(id: "react.\(index)") {
                        let frame = strip.rect(of: cell)
                        self.pickedReaction = CGPoint(x: bar.minX - 10 + frame.midX, y: bar.minY - 5 + frame.midY)
                    }
                    self.close()
                    DispatchQueue.main.async { react(list[index]); self.pickedReaction = nil }
                case "moreReactions":
                    self.noteStrip(list, layout.bar)
                    self.close()
                    DispatchQueue.main.async { moreReactions?() }
                default:
                    break
                }
            }
            let cells = list.indices.map { 10 + layout.inset + CGFloat($0) * 40 + 18.5 } + (moreReactions == nil ? [] : [layout.bar - 10])
            presenter.topPanel = !Motion.allowed ? LoomMenuPresenter.TopPanel(view: strip, size: layout.size)
                : LoomMenuPresenter.TopPanel(view: strip, size: layout.size, extra: StripAppearance.extra, appear: { [weak strip] point in
                    if let strip { StripAppearance.run(strip, from: point, bar: CGRect(x: 10, y: 5, width: layout.bar, height: 40), cells: cells) }
                })
            self.strip = strip
        }
        presenter.onClose = { [weak self, weak presenter] in
            guard let self, let presenter, self.presenter === presenter else { return }
            self.presenter = nil
            self.rootContent = nil
            self.strip = nil
            closed()
        }
        self.presenter = presenter
        var origin = point
        if alignRight { origin.x -= width }
        let event = LoomInputEvent(type: .rightMouseDown, locationInWindow: origin, timestamp: ProcessInfo.processInfo.systemUptime, window: window)
        presenter.show(event: event, from: view)
        guard !presenter.windows.isEmpty, !presenter.isClosed else {
            self.presenter = nil
            rootContent = nil
            strip = nil
            presenter.onClose = nil
            presenter.close()
            return false
        }
        if onSlide != nil, let content = rootContent {
            let emit = content.onEmit
            content.onEmit = { [weak self] name, args in
                if name == "menuSlide", let value = args.first?.asDouble { self?.onSlide?(value) } else { emit?(name, args) }
            }
        }
        return true
    }

    /// Changes fields of an open root row.
    public func update(_ id: String, _ more: [String: Value]) {
        guard let content = rootContent, let index = rootRows.firstIndex(where: { $0.item.id == id }),
              var items = content.runtime.value(of: "items")?.asList, items.indices.contains(index), case .record(var record) = items[index] else { return }
        for (name, value) in more { record[name] = value }
        items[index] = .record(record)
        content.runtime.set("items", .list(items))
    }

    public func close() {
        guard let presenter else { return }
        self.presenter = nil
        rootContent = nil
        strip = nil
        presenter.close()
    }

    /// Acts as a click on a row ("mute", or "mute/sound" for one in a submenu): picks it, or opens its submenu (for
    /// the command line's shots and checks).
    @discardableResult
    public func activate(_ id: String) -> Bool {
        guard let content = rootContent, let path = path(id), let (row, _) = Self.row(at: path, in: rootRows) else { return false }
        if let sub = row.submenu, !sub.parentPicks { return presenter?.openSubmenu(path: path) ?? false }
        if path.count == 1 {
            content.onEmit?("menuPick", [.int(path[0])])
            return true
        }
        guard let presenter, presenter.openSubmenu(path: Array(path.dropLast())) else { return false }
        presenter.onPick?(path)
        presenter.close()
        return true
    }

    /// Highlights a row as the pointer would; a row with a submenu opens it.
    public func highlight(_ id: String) {
        guard let content = rootContent, let path = path(id), let (row, owner) = Self.row(at: path, in: rootRows) else { return }
        if row.submenu != nil, presenter?.openSubmenu(path: path) == true { return }
        if path.count > 1 {
            if presenter?.openSubmenu(path: Array(path.dropLast())) == true { owner?.hover?(row.item.id) }
            return
        }
        content.runtime.set("hovered", .int(path[0]))
    }
}

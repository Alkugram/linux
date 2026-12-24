import Foundation
import LoomPlatform
import LoomUI
import LoomUICore

/// The main window's content, laid out as Telegram for macOS's single-window mode: the chat list on the left and
/// the open chat on the right (its header, the history over the chat background, the composer).
public final class ShellView: LoomCoreView {
    public let list: LoomCoreView
    public let header: LoomCoreView
    public let history: LoomCoreView
    public let input: LoomCoreView
    private let divider: LoomCoreView
    private let listBackground: LoomCoreView
    public let chatBackground: LoomCoreView
    /// The shades over the messages at the chat's top and bottom.
    public let edges = ChatEdges(frame: .zero)
    /// Told when the panes were laid out, for the wallpaper beside the chat.
    public var onSides: (() -> Void)?
    /// Told the chat area's new size, for the wallpaper.
    public var onChatSize: ((CGSize) -> Void)?

    /// The panes' rules and the user's choices of the list's width (SplitLayout.swift).
    public private(set) var split = SplitLayout()
    /// The list's width now; the user's own (`preferredListWidth`) comes back when the window has room for it again.
    public var listWidth: CGFloat { split.listWidth }
    public var state: SplitLayout.State { split.state }
    public var preferredListWidth: CGFloat {
        get { split.preferred }
        set { change { $0.preferred = newValue } }
    }
    /// The list as avatars only.
    public var isCompact: Bool {
        get { split.isCompact }
        set { change { $0.isCompact = newValue } }
    }
    /// The least the window can be with what it shows now.
    public var minimumSize: CGSize { split.minimumSize }
    /// Told when the panes became one, two, or two with the narrow list, or the folders column came or went.
    public var onSplit: (() -> Void)?
    public func dragDivider(to x: CGFloat) { change { $0.drag(to: x) } }
    private func change(_ body: (inout SplitLayout) -> Void) {
        let before = split, from = listShown
        body(&split)
        guard split != before else { return }
        // The list becomes its avatars, or gets its texts back: the chat's edge goes there in 0.2 seconds, as the emoji panel's column does.
        let flips = split.isCompact != before.isCompact
        if flips, split.width == before.width, split.folders == before.folders { moveList(from: from) }
        // What the list shows changes in the same frame as its width.
        settled(quiet: flips) {
            layoutPanes()
            if split.state != before.state || split.minimumSize != before.minimumSize { onSplit?() }
        }
    }
    /// The list's room on the screen: on its way from the avatars to the whole list, or back, between the two.
    private var listShown: CGFloat { listMoves ?? listWidth }
    private var listMoves: CGFloat?
    private let listTween = Tween()
    private func moveList(from: CGFloat) {
        guard window?.isVisible == true, bounds.width > 0, state != .single, !slider.isRunning, !Motion.isHeld, slides(), Motion.allowed else { return stopList() }
        listMoves = from
        stackList(-1)
        listTween.run(seconds: Self.columnSeconds) { [weak self] progress in
            guard let self else { return }
            // The pointer may still drag the divider.
            self.listMoves = progress >= 1 ? nil : (from + (self.listWidth - from) * progress).rounded()
            if self.listMoves == nil { self.stackList(0) }
            self.settled { self.layoutPanes() }
            LoomTransaction.flush()
        }
    }
    private func stopList() {
        listTween.stop()
        if listMoves != nil { listMoves = nil; stackList(0) }
    }
    /// While the chat's edge moves over it, everything of the list stands under the wallpaper too.
    private func stackList(_ depth: CGFloat) {
        let views = [listBackground, list, divider, folders, listTop, storyStrip, tabBar, searchResults, searchTabs].compactMap { $0 } + pages.values.map(\.view)
        for view in views { view.layer?.zPosition = depth }
    }
    /// A press here drags the divider: 5 points on either side of it (LoomSplitView's handle).
    public func dividerContains(_ point: CGPoint) -> Bool {
        state != .single && overlay == nil && abs(point.x - edge - listWidth) <= 5 && bounds.contains(point)
    }
    /// Whether something laid over the window (a modal, a menu, the viewer) takes a press at this point.
    public func isCovered(_ point: CGPoint) -> Bool {
        // A bare container lays nothing over the window itself, only what stands in it.
        overlays.contains { view in !view.isHidden && view.hitTest(point).map { $0 !== view || view is LoomView } == true }
    }
    /// Whether a chat is open: in one column it lies over the list.
    public var chatIsOpen = false { didSet { if chatIsOpen != oldValue { slide { layoutPanes() } } } }
    /// Whether the list and the chat slide in one column: only in a window, and not in a shot.
    public var slides: () -> Bool = { false }
    private let slider = PaneSlide()
    /// Runs `body` now, or once the chat has slid away: until then it is still to be seen.
    public func afterSlide(_ body: @escaping () -> Void) { slider.after(body) }
    /// Runs a change of what is shown, sliding between the list and the page over it.
    private func slide(leaving: LoomCoreView? = nil, _ change: () -> Void) {
        let before = shownPane
        slider.finish()
        change()
        guard before != showsPane, state == .single, window != nil, slides() else { leaving?.removeFromSuperview(); return }
        let page = [chatBackground, history, edges, header, empty, topicStrip, input, info, trailing?.panel, forum?.panel, detail, leaving].compactMap { $0 }
        let list = [listBackground, listTop, storyStrip, folders, self.list, searchTabs, searchResults, tabBar].compactMap { $0 } + pages.values.map(\.view)
        func visible(_ views: [LoomCoreView]) -> [LoomCoreView] { views.filter { !$0.isHidden } }
        // What is on screen on one side of the change is what `change` has hidden on it: laid out as if both were.
        let shown = showsPane
        both = true
        layoutPanes()
        let pages = visible(page), lists = visible(list)
        both = false
        slider.onFinish = { [weak self] in self?.layoutPanes() }
        slider.start(page: pages, list: lists, opening: shown, room: bounds.width - edge, leading: edge)
        layoutPanes()
        if let leaving { slider.after { [weak self, weak leaving] in if leaving !== self?.detail { leaving?.removeFromSuperview() } } }
    }
    /// Laying out the list and the page over it together, for the slide.
    private var both = false
    private var shownPane = false
    /// Whether the list's column and the chat's are on screen; in one column it is one of them.
    public var showsPane: Bool { state != .single || both || chatIsOpen || detail != nil || infoWidth > 0 }
    public var showsList: Bool { state != .single || both || !showsPane }
    /// What the player bar takes above the chat's header, or above a page over the chat (Player+Host.swift).
    public var playerHeight: CGFloat = 0 { didSet { if playerHeight != oldValue { layoutPanes() } } }
    /// The folder tabs above the list (`chatlist.folders.loom`), shown when the user has folders.
    public var folders: LoomCoreView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let folders { addSubview(folders) }
            layoutPanes()
        }
    }
    /// Drawn over the chat pane when no chat is open (the document hides itself once one is).
    public var empty: LoomCoreView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let empty { addSubview(empty) }
            layoutPanes()
        }
    }
    public var showsFolders = false { didSet { if showsFolders != oldValue { layoutPanes() } } }
    /// The folders column (`sidebar.folders.loom`) with its footer and glass-like fill, left of the list; shown
    /// instead of the tabs when `showsSidebar` is set (Telegram for macOS's "folders on the left").
    public var sidebar: (list: LoomCoreView, footer: LoomCoreView, fill: LoomCoreView)? {
        didSet {
            if let oldValue { for view in [oldValue.fill, oldValue.list, oldValue.footer] { view.removeFromSuperview() } }
            if let sidebar { for view in [sidebar.fill, sidebar.list, sidebar.footer] { addSubview(view) } }
            layoutPanes()
            measure()
        }
    }
    /// The list's top bar (title, compose, search), 90 points, above the folder tabs and the list.
    public var listTop: LoomCoreView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let listTop { addSubview(listTop) }
            layoutPanes()
        }
    }
    /// The stories above the list (StoryStrip): its frame in the list column (nil hides it) and how far it is open;
    /// open, the search field, the folder tabs and the list sit 75 points lower.
    public var storyStrip: LoomCoreView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let storyStrip { addSubview(storyStrip) }
            raiseFloating()
            layoutPanes()
        }
    }
    public func setStories(frame: CGRect?, progress: CGFloat) {
        storyFrame = frame
        storyProgress = frame == nil ? 0 : progress
        layoutPanes()
    }
    /// The room above the narrow list: for the archive's back button.
    public var compactTop: CGFloat = 0 { didSet { if compactTop != oldValue { layoutPanes() } } }
    private var storyFrame: CGRect?
    private var storyProgress: CGFloat = 0
    /// main.tabbar.loom over the list: it floats its capsule 64 points above the list's bottom.
    public var tabBar: LoomCoreView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let tabBar { addSubview(tabBar) }
            layoutPanes()
        }
    }
    /// Told the list column's size, for the tab bar's `layout` event.
    public var onListSize: ((CGSize) -> Void)?
    public var showsSidebar = false { didSet { if showsSidebar != oldValue { layoutPanes(); measure() } } }
    /// chatlist.search.loom, over the list (below its top bar) while `searching`.
    public var searchResults: LoomCoreView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let searchResults { addSubview(searchResults) }
            raiseFloating()
            layoutPanes()
        }
    }
    /// chatlist.search-tabs.loom, 30 points between the list's top bar and the results while `searching`.
    public var searchTabs: LoomCoreView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let searchTabs { addSubview(searchTabs) }
            raiseFloating()
            layoutPanes()
        }
    }
    public var searching = false { didSet { if searching != oldValue { layoutPanes() } } }
    /// The bottom tabs' pages other than the chats (contacts, calls, settings, news), by tab key. A page that
    /// `coversTop` draws its own header (settings, calls) and takes the whole column; the others sit under the top
    /// bar as the list does.
    public var pages: [String: (view: LoomCoreView, coversTop: Bool)] = [:] {
        didSet {
            for (_, page) in oldValue where !pages.values.contains(where: { $0.view === page.view }) { page.view.removeFromSuperview() }
            for (_, page) in pages where page.view.superview == nil { addSubview(page.view) }
            raiseFloating()
            layoutPanes()
        }
    }
    /// The shown tab: "chats" shows the list, any other key its page.
    public var page = "chats" { didSet { if page != oldValue { layoutPanes() } } }
    /// Drawn over everything (a menu); nil when none is open.
    public var overlay: LoomCoreView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let overlay { addSubview(overlay) }
            layoutPanes()
        }
    }

    /// Keeps the tab capsule, then the overlay, above the pages and the search results.
    private func raiseFloating() {
        for view in [tabBar, overlay].compactMap({ $0 }) where view.superview === self {
            view.removeFromSuperview()
            addSubview(view)
        }
    }
    public var sidebarWidth: CGFloat = 90 { didSet { layoutPanes(); measure() } }
    public var headerHeight: CGFloat = 62 { didSet { if headerHeight != oldValue { layoutPanes() } } }
    /// The composer floats over the bottom of the history (its glass blurs the messages under it).
    public var inputHeight: CGFloat = 64 { didSet { if inputHeight != oldValue { layoutPanes() } } }
    /// Told the history's new width before anything gets it, so that the rows made for it, the header and the composer take it together.
    public var onHistoryWidth: ((CGFloat) -> Void)?

    /// `backdrop(color)` makes a view filled with a colour (a theme name or `#rrggbbaa`).
    public init(list: LoomCoreView, header: LoomCoreView, history: LoomCoreView, input: LoomCoreView,
                backdrop: (String) -> LoomCoreView, border: String, listColor: String, chatColor: String) {
        self.list = list
        self.header = header
        self.history = history
        self.input = input
        slider.keeps = input
        divider = backdrop(border)
        listBackground = backdrop(listColor)
        chatBackground = backdrop(chatColor)
        super.init(frame: .zero)
        for view in [chatBackground, listBackground, list, divider, history, edges, header, input] { addSubview(view) }
    }

    public required init?(coder: NSCoder) { nil }

    // The chat's actions: the info panel at the right of the chat and views over the whole window (the menu).
    /// The chat info panel, `infoWidth` wide when that is above 0: beside the chat where there is room for both, else over
    /// it with the rest of the chat dimmed (a click there closes it), or over all of it where little would be left.
    public var info: LoomCoreView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let info { addSubview(info) }
            layoutPanes()
        }
    }
    public var infoWidth: CGFloat = 0 {
        didSet {
            guard infoWidth != oldValue else { return }
            infoIsPage && (infoWidth == 0 || oldValue == 0) ? slideInfo(from: oldValue) : settled { layoutPanes() }
        }
    }
    /// The profile's page comes over the chat and leaves it again as a page of the pane (PeerInfoController.push).
    private func slideInfo(from before: CGFloat) {
        let opening = before == 0
        slider.finish()
        guard let info, detail == nil, chatIsOpen, window != nil, bounds.width > 0, slides(), Motion.allowed else { return layoutPanes() }
        func chat() -> [LoomCoreView] {
            [chatBackground, history, edges, header, input, empty, topicStrip, trailing?.fill, trailing?.panel, forum?.fill, forum?.panel].compactMap { $0 }.filter { !$0.isHidden }
        }
        var under = opening ? chat() : []
        if !opening { leavingInfo = info.frame }
        layoutPanes()
        if !opening { under = chat() }
        slider.onFinish = { [weak self] in self?.leavingInfo = nil; self?.layoutPanes() }
        slider.start(page: [info], list: under, opening: opening, room: pane, leading: bounds.width - pane)
        layoutPanes()
    }
    private var leavingInfo: CGRect?
    /// A page shown in place of the chat (a Settings section), over the chat area; nil shows the chat.
    public var detail: LoomCoreView? {
        didSet {
            let leaving = detail == nil ? oldValue : nil
            if leaving == nil { slider.finish(); oldValue?.removeFromSuperview() }
            if let detail { addSubview(detail) }
            raiseFloating()
            for view in overlays where view.superview === self { view.removeFromSuperview(); addSubview(view) }
            slide(leaving: leaving) { layoutPanes() }
            onDetail?()
        }
    }
    /// Told when the chat area shows something else: a page, or (main.swift's openChat) another chat.
    public var onDetail: (() -> Void)?
    /// The emoji panel's column at the chat's right (EntertainmentSidebarPane: `trailingWidth` wide, the panel 8 in
    /// from the top, right and bottom) over its fill; shown while `trailingWidth` is above 0 and there is room for it beside
    /// the chat. Without it the panel is a popover over the emoji button (Panel+Host.swift).
    public var trailing: (fill: LoomCoreView, panel: LoomCoreView)? {
        didSet {
            if let oldValue { for view in [oldValue.fill, oldValue.panel] { view.removeFromSuperview() } }
            if let trailing { for view in [trailing.fill, trailing.panel] { addSubview(view) } }
            raiseFloating()
            for view in overlays where view.superview === self { view.removeFromSuperview(); addSubview(view) }
            layoutPanes()
        }
    }
    /// A forum's topics at the chat's right (ForumSidebar: 358 wide with 8 around it). A window too narrow for both lays
    /// it over the chat. Of the topics and the emoji panel, the one shown last has the place (TrailingSidebarStack).
    public var forum: (fill: LoomCoreView, panel: LoomCoreView)? {
        didSet {
            if let oldValue { for view in [oldValue.fill, oldValue.panel] { view.removeFromSuperview() } }
            if let forum { for view in [forum.fill, forum.panel] { addSubview(view) } }
            raiseFloating()
            for view in overlays where view.superview === self { view.removeFromSuperview(); addSubview(view) }
            layoutPanes()
        }
    }
    /// A forum's topics as a strip of glass at the chat's left, between its header and its composer (TopicStrip.swift).
    public var topicStrip: LoomCoreView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let topicStrip { addSubview(topicStrip) }
            raiseFloating()
            for view in overlays where view.superview === self { view.removeFromSuperview(); addSubview(view) }
            covers = []
            layoutPanes()
        }
    }
    public var showsTopicStrip = false { didSet { if showsTopicStrip != oldValue { layoutPanes() } } }
    /// The strip's place: 12 from the chat's side, under the header's bar, ending 10 above the composer's glass.
    public var topicStripFrame: CGRect {
        let chat = chatFrame, top = playerHeight + 62
        return CGRect(x: chat.minX + 12, y: top, width: 80, height: max(0, chat.maxY - inputHeight + 12 - 10 - top))
    }
    public var onTopicStrip: ((CGSize) -> Void)?
    public var showsForum = false { didSet { if showsForum != oldValue { topicsLast = showsForum; settled { layoutPanes() } } } }
    /// The topics and the emoji panel share the column at the right: the one shown last has it (TrailingSidebarStack).
    private var topicsLast = false
    /// Puts the emoji panel's column before the topics.
    public func raisePanel() { if topicsLast { topicsLast = false; layoutPanes() } }
    static let forumWidth: CGFloat = 358
    /// What is left of the window right of the list.
    private var pane: CGFloat { max(0, bounds.width - edge - (state == .single ? 0 : listShown + 1)) }
    /// The Mac pushes a profile over the chat at every width (PeerInfoController.push).
    public var infoIsPage = false { didSet { if infoIsPage != oldValue { layoutPanes() } } }
    private var infoBeside: CGFloat { !infoIsPage && SplitLayout.fits(infoWidth, in: pane) ? infoWidth : 0 }
    /// Whether the info panel lies over the chat, and its width then: all of the chat where the strip beside it is too narrow.
    public var infoCoversChat: Bool { infoWidth > 0 && infoBeside == 0 }
    public var infoShownWidth: CGFloat { infoIsPage && infoWidth > 0 ? pane : !infoCoversChat ? infoWidth : pane - 56 >= infoWidth ? infoWidth : pane }
    private var infoFillsPane: Bool { infoCoversChat && infoShownWidth == pane }
    /// Only two full panes have the emoji panel beside the chat (TrailingSidebarStack.selected).
    private var trailingBeside: CGFloat { trailingTarget > 0 && fitsPanel && !(topicsLast && showsForum && forum != nil) ? trailingTarget : 0 }
    public static let panelWidth: CGFloat = 358
    /// What the column takes of the chat while it comes or goes: LoomSplitView's showTween, 0.2 seconds on easeOut, the chat
    /// laid out again at every step.
    private var trailingShown: CGFloat { columnMoves ?? trailingBeside }
    private var columnMoves: CGFloat?
    private let columnTween = Tween()
    static let columnSeconds = 0.2
    /// Runs a change of the column at the right; `animated` as LoomSplitView's setTrailing.
    private func moveColumn(_ change: () -> Void) {
        let from = trailingShown, forumBefore = forumShown
        change()
        let to = trailingBeside
        guard from != to, window != nil, bounds.width > 0, showsPane, detail == nil, !infoFillsPane, !forumBefore, !forumShown, !slider.isRunning, !Motion.isHeld,
              slides(), Motion.allowed else { stopColumn(); return settled { layoutPanes() } }
        columnMoves = from
        columnTween.run(seconds: Self.columnSeconds) { [weak self] progress in
            guard let self else { return }
            self.columnMoves = progress >= 1 ? nil : (from + (to - from) * progress).rounded()
            self.settled { self.layoutPanes() }
            LoomTransaction.flush()
        }
    }
    private func stopColumn() { columnTween.stop(); columnMoves = nil }
    /// Whether the emoji panel's column has room at the chat's right (isEntertainmentSidebarAvailable).
    public var fitsPanel: Bool { state == .dual && SplitLayout.fits(Self.panelWidth, in: pane - infoBeside) }
    /// Whether the column is there now.
    public var showsPanel: Bool { trailing != nil && trailingBeside > 0 }
    /// Whether the topics lie over the chat instead of beside it.
    public var forumCoversChat: Bool { !SplitLayout.fits(Self.forumWidth, in: pane - infoBeside) }
    var forumShown: Bool { showsForum && forum != nil && trailingBeside == 0 && !infoCoversChat }
    /// Whether something lies over the chat, or another page has its place: what floats on the chat (its round buttons,
    /// the bar of a selection) leaves the screen then.
    public var chatIsCovered: Bool { detail != nil || !showsPane || infoCoversChat || forumShown && forumCoversChat }
    /// Told when that changed, in the same layout.
    public var onCovered: (() -> Void)?
    private var toldCovered = false
    /// The dimmed chat beside a panel that lies over it (LoomSplitView's backdrop).
    private let shade = ShadeView(frame: .zero)
    /// A click on the dimmed chat: closes the info panel or the topics.
    public var onShade: (() -> Void)?
    private var covers: [Bool] = []
    /// Puts what lies over the chat above it and its dimming.
    private func stackCovers() {
        let now = [infoCoversChat, forumShown && forumCoversChat]
        guard now != covers else { return }
        covers = now
        guard now.contains(true) else { shade.removeFromSuperview(); return }
        var views: [LoomCoreView] = [shade]
        if now[1], let forum { views.append(forum.panel) }
        if now[0], let info { views.append(info) }
        for view in views + overlays.filter({ $0.superview === self }) + [overlay].compactMap({ $0 }) { view.removeFromSuperview(); addSubview(view) }
    }
    /// Where files dragged over the chat go: the drop overlay (alkugram.chat.drop.loom), whose zone lets clicks
    /// through. Drags are told from clicks by `pointerEvents`, which the window raises while it handles a pointer
    /// or key event; a hit test outside of those comes from drag-and-drop.
    public var dropCatcher: LoomCoreView?
    public static var pointerEvents = 0
    public override func hitTest(_ point: CGPoint) -> LoomCoreView? {
        if Self.pointerEvents == 0, let dropCatcher, dropCatcher.superview === self, chatFrame.contains(point) { return dropCatcher }
        return super.hitTest(point)
    }
    public var trailingWidth: CGFloat {
        get { trailingTarget }
        set {
            guard newValue != trailingTarget else { return }
            moveColumn { if trailingTarget == 0 { topicsLast = false }; trailingTarget = newValue }
        }
    }
    private var trailingTarget: CGFloat = 0
    /// Views laid over the whole window, above everything else (set them last).
    public var overlays: [LoomCoreView] = [] {
        didSet {
            for view in oldValue { view.removeFromSuperview() }
            for view in overlays { addSubview(view) }
            layoutPanes()
        }
    }

    public override func setFrameSize(_ newSize: CGSize) {
        // A window that is not shown yet is still being put together.
        guard window?.isVisible != false else { return resize(to: newSize) }
        ResizePass.run(in: self, window: true) { resize(to: newSize) }
    }

    private func resize(to newSize: CGSize) {
        if newSize != frame.size, window != nil { Motion.hold() }
        super.setFrameSize(newSize)
        slider.finish()
        stopColumn()
        stopList()
        let before = split
        measure()
        if split == before { layoutPanes() }
        onWindowSize?(newSize)
    }

    /// Changes the panes' sizes with everything in them, for one frame (ResizePass.swift), once the window is shown.
    private func settled(quiet: Bool = false, _ change: () -> Void) {
        if window?.isVisible != true { change() } else { ResizePass.run(in: self, quiet: quiet, change) }
    }
    /// The width the history was told last.
    private var toldWidth: CGFloat?

    /// Told the window's new size.
    public var onWindowSize: ((CGSize) -> Void)?

    /// The split's window and folders' widths as they are now.
    private func measure() { change { $0.width = bounds.width; $0.folders = edge } }

    /// Where the folders column ends.
    private var edge: CGFloat { showsSidebar && sidebar != nil ? sidebarWidth : 0 }
    /// Where the list starts, and how far from the window's top.
    public var listX: CGFloat { edge + split.listInset }
    public var listY: CGFloat { split.listInset }

    public var chatFrame: CGRect {
        CGRect(x: bounds.width - pane, y: 0, width: max(0, pane - infoBeside - trailingShown - (forumShown && !forumCoversChat ? Self.forumWidth : 0)), height: bounds.height)
    }

    private func layoutPanes() {
        let size = bounds.size
        let x0 = listX, y0 = listY, bottom0 = size.height - listY
        if !both { shownPane = showsPane }
        if ProcessInfo.processInfo.environment["ALKUGRAM_DEBUG_LAYOUT"] != nil { FileHandle.standardError.write(Data("layout \(size)\n".utf8)) }
        if let sidebar {
            let shown = edge > 0
            for view in [sidebar.fill, sidebar.list, sidebar.footer] { view.isHidden = !shown }
            // LeftSidebarView: the list from contentTop (8; the Mac's 30 leaves room for the window buttons, which
            // a Linux title bar keeps above the content) to the 50-point footer.
            let footer = min(50, size.height)
            sidebar.fill.frame = CGRect(x: 0, y: 0, width: sidebarWidth, height: size.height)
            sidebar.list.frame = CGRect(x: 0, y: 8, width: sidebarWidth, height: max(0, size.height - footer - 8))
            sidebar.footer.frame = CGRect(x: 0, y: size.height - footer, width: sidebarWidth, height: footer)
        }
        let listWidth = listWidth, compact = state == .compact
        let top: CGFloat = listTop == nil ? 0 : compact ? compactTop : 90 + 75 * storyProgress
        let shownPage = page == "chats" || compact ? nil : pages[page], hidden = !showsList
        listTop?.frame = CGRect(x: x0, y: y0, width: listWidth, height: top)
        listTop?.isHidden = shownPage?.coversTop == true || hidden || top == 0
        storyStrip?.isHidden = storyFrame == nil || shownPage != nil || hidden || compact
        if let storyFrame { storyStrip?.frame = storyFrame.offsetBy(dx: x0, dy: y0) }
        let tabs: CGFloat = showsFolders && folders != nil && edge == 0 && !compact ? 40 : 0
        folders?.frame = CGRect(x: x0, y: y0 + top, width: listWidth, height: tabs)
        let searching = searching && !compact
        let covered = shownPage != nil || (searching && searchResults != nil) || hidden
        folders?.isHidden = tabs == 0 || covered
        list.frame = CGRect(x: x0, y: y0 + top + tabs, width: listWidth, height: max(0, bottom0 - y0 - top - tabs))
        list.isHidden = covered
        let searchTop = y0 + top + (searchTabs == nil ? 0 : 30)
        searchTabs?.frame = CGRect(x: x0, y: y0 + top, width: listWidth, height: 30)
        searchTabs?.isHidden = !searching || hidden
        searchResults?.frame = CGRect(x: x0, y: searchTop, width: listWidth, height: max(0, bottom0 - searchTop))
        searchResults?.isHidden = !searching || hidden
        for (key, entry) in pages {
            let y: CGFloat = y0 + (entry.coversTop ? 0 : top)
            entry.view.frame = CGRect(x: x0, y: y, width: listWidth, height: max(0, bottom0 - y))
            entry.view.isHidden = key != page || searching && !entry.coversTop || hidden || compact
        }
        overlay?.frame = CGRect(origin: .zero, size: size)
        let column = CGRect(x: x0, y: y0, width: listWidth, height: max(0, bottom0 - y0))
        if let tabBar, tabBar.frame != column {
            tabBar.frame = column
            onListSize?(column.size)
        }
        tabBar?.isHidden = hidden || compact
        listBackground.isHidden = hidden
        divider.isHidden = state == .single
        // In one column the wallpaper shows around the list.
        let shown = listShown
        listBackground.frame = CGRect(x: x0, y: y0, width: shown, height: max(0, bottom0 - y0))
        divider.frame = CGRect(x: x0 + shown, y: 0, width: 1, height: size.height)
        let chat = chatFrame
        if toldWidth != chat.width { toldWidth = chat.width; ResizePass.timed("width") { onHistoryWidth?(chat.width) } }
        if chatBackground.frame.size != chat.size { ResizePass.timed("background") { chatBackground.frame = chat }; ResizePass.timed("size") { onChatSize?(chat.size) } }
        // Rows and records first: the documents then lay themselves out once, at their new size.
        ResizePass.settleModels()
        chatBackground.frame = chat
        empty?.frame = chat
        let paneHidden = !showsPane || infoFillsPane
        for view in [chatBackground, history, header, empty].compactMap({ $0 }) { view.isHidden = paneHidden }
        if !showsPane, listY > 0 { chatBackground.isHidden = false }
        edges.frame = chat
        edges.isHidden = paneHidden || !chatIsOpen
        edges.update(top: playerHeight + headerHeight, input: size.height - inputHeight, x: chat.minX, window: size.width)
        header.frame = CGRect(x: chat.minX, y: playerHeight, width: chat.width, height: headerHeight)
        // Others hide the composer for reasons of their own: with the chat away it only leaves the window.
        input.frame = CGRect(x: paneHidden && !slider.isRunning ? size.width + 1 : chat.minX, y: size.height - inputHeight, width: chat.width, height: inputHeight)
        // The header's glass floats over the history too.
        ResizePass.timed("history") { history.frame = CGRect(x: chat.minX, y: 0, width: chat.width, height: size.height) }
        if let trailing {
            trailing.fill.frame = CGRect(x: chat.maxX, y: 0, width: trailingShown, height: size.height)
            // Hidden, the panel keeps its size: its lists would lose their place without one.
            trailing.panel.frame = CGRect(x: chat.maxX, y: 8, width: Self.panelWidth - 8, height: max(0, size.height - 16))
            trailing.fill.isHidden = trailingShown == 0 || paneHidden
            trailing.panel.isHidden = trailingShown == 0 || paneHidden
        }
        if let topicStrip {
            let frame = topicStripFrame, resized = topicStrip.frame.size != frame.size
            topicStrip.frame = frame
            topicStrip.isHidden = !showsTopicStrip || paneHidden || detail != nil
            if resized { onTopicStrip?(frame.size) }
        }
        if let forum {
            let width = forumCoversChat ? SplitLayout.overlayWidth(Self.forumWidth, in: pane - infoBeside) : Self.forumWidth
            let x = size.width - infoBeside - width
            forum.fill.frame = CGRect(x: x, y: 0, width: width, height: size.height)
            forum.panel.frame = CGRect(x: x, y: 8, width: max(0, width - 8), height: max(0, size.height - 16))
            forum.fill.isHidden = !forumShown || forumCoversChat
            forum.panel.isHidden = !forumShown || paneHidden || forumCoversChat && detail != nil
        }
        let infoWidth = infoShownWidth
        // In the chat's whole place it stands below the player, as the Mac's pages do; beside the chat the player is not over it.
        let infoTop = infoFillsPane ? playerHeight : 0
        info?.frame = leavingInfo ?? CGRect(x: size.width - infoWidth, y: infoTop, width: infoWidth, height: size.height - infoTop)
        info?.isHidden = infoWidth == 0
        shade.frame = CGRect(x: edge, y: 0, width: size.width - edge, height: size.height)
        shade.isHidden = !(infoCoversChat && !infoFillsPane || forumShown && forumCoversChat && !paneHidden && detail == nil)
        shade.onClick = onShade
        stackCovers()
        detail?.frame = CGRect(x: chat.minX, y: playerHeight, width: bounds.width - chat.minX, height: size.height - playerHeight)
        for view in overlays { view.frame = CGRect(origin: .zero, size: size) }
        slider.hold()
        ResizePass.timed("sides") { onSides?() }
        if chatIsCovered != toldCovered { toldCovered = chatIsCovered; onCovered?() }
    }
}

/// Black at 0.22 over the chat; a click that starts and ends on it is told.
private final class ShadeView: LoomCoreView {
    var onClick: (() -> Void)?
    private var pressed = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = LoomCGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.22)
    }
    required init?(coder: NSCoder) { nil }

    override func mouseDownCanMoveWindow(at point: CGPoint) -> Bool { false }
    override func mouseDown(with event: LoomInputEvent) { pressed = true }
    override func mouseUp(with event: LoomInputEvent) {
        defer { pressed = false }
        if pressed, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
}

import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// The emoji, sticker and GIF panel's two places, as on the Mac: a column at the chat's right, which the emoji button turns on
/// and off where two panes have room for it (ApplicationContext.updateEntertainmentSidebar; the choice is kept, on at first), and
/// a popover over the button where they do not, or when the pointer rests on the button (ChatInputActionsShared.showEntertainment,
/// LoomNative's Popover). Both show the same panel, so its tab, its search and its place in the lists stay when it moves.
final class PanelHost {
    let app: AppContext
    private let columnSlot: PanelSlot, emojiSlot: PanelSlot
    private let popoverSlot = PanelSlot(frame: .zero)
    private let card: LoomView, layer: FloatingHost
    private(set) var isOpen = false
    /// The popover shows the emoji alone, for the text of a message being edited.
    private var emojiOnly = false
    private var frame = CGRect.zero
    private var turn = 0
    private var hovering = false, hoverTurn = 0
    private var leaving = false

    /// The user's choice of the column (FastSettings.sidebarShown).
    private(set) var wantsColumn: Bool

    init(_ app: AppContext, column: PanelSlot, emoji: PanelSlot) {
        self.app = app
        columnSlot = column
        emojiSlot = emoji
        wantsColumn = app.demo == nil && LocalSettings.shared.bool("panel.column")
        entertainment.permissions = { [pane = app.pane] in pane.permissions($0) }
        card = makeView("alkugram.panel.popover")
        layer = FloatingHost(card) { CGRect(origin: .zero, size: $0) }
        let control = EmbeddedView(popoverSlot)
        card.media = { element, _ in element.style.image == "panel:popover" ? control : nil }
        card.isHidden = true
        app.shell.overlays.insert(layer, at: 0) // under the modals and the peek

        if app.demo == nil, let kept = LocalSettings.shared.string("panel.tab") { entertainment.select(kept) }
        entertainment.onTab = { [weak self] tab in
            if app.demo == nil { LocalSettings.shared.set("panel.tab", tab) }
            self?.showButton()
        }
        entertainment.onClose = { [weak self] in self?.close() }
        entertainment.onSelectPack = { pack in _ = entertainmentPages["emoji"]?.handle("selectPackTab", [.string(pack)]) }
        // The tabs' strip lies over the end of the lists (EntertainmentViewController's bottomInset).
        for name in ["stickers", "gifs"] { entertainmentPages[name]?.runtime.set("bottomInset", .double(56)) }

        let pointer = app.window.onPointer
        app.window.onPointer = { [weak self] event in
            pointer?(event)
            self?.follow(event)
        }
        let key = app.window.onKey
        app.window.onKey = { [weak self] event in
            if self?.takes(event) == true { return true }
            if key?(event) == true { return true }
            return self?.takesTab(event) == true
        }
        let resized = app.shell.onChatSize
        app.shell.onChatSize = { [weak self] size in
            resized?(size)
            self?.close(animated: false)
        }
        app.onChatLayout { [weak self] in self?.layout() }
        let detailed = app.shell.onDetail
        app.shell.onDetail = { [weak self] in detailed?(); self?.close() }
        layout()
    }

    // MARK: - The column

    /// Where the button leads to the column (isEntertainmentSidebarAvailable).
    private var hasColumn: Bool { app.shell.fitsPanel && app.pane.chatId != nil && app.shell.detail == nil && entertainment.canSend }

    func layout() {
        entertainment.chatId = app.pane.writeChatId
        entertainment.refreshChat()
        preload()
        app.shell.trailingWidth = wantsColumn && app.pane.chatId != nil && entertainment.canSend && app.actions.selected == nil ? ShellView.panelWidth : 0
        if app.pane.chatId == nil || !entertainment.canSend { close() }
        if app.shell.showsPanel, columnSlot.content == nil { close(animated: false) }
        if emojiOnly, isOpen, app.pane.editing == nil { close() }
        if app.shell.showsPanel { entertainment.isWanted = true; entertainment.loadGroup() }
        showButton()
    }

    private var preloads = false
    /// The packs are read a moment after the first chat opened, not when the panel shows: a window made wide enough for the
    /// column, or the first click on its button, had an empty panel for up to two seconds.
    private func preload() {
        guard !preloads, app.pane.chatId != nil else { return }
        preloads = true
        app.after(wantsColumn ? 0 : 2) { entertainment.isWanted = true }
    }

    private func setColumn(_ on: Bool) {
        wantsColumn = on
        if app.demo == nil { LocalSettings.shared.set("panel.column", on) }
        if on { app.shell.raisePanel() }
        layout()
        if on { entertainment.willAppear(); startAtSmileys() }
    }

    /// Escape in the chat closes the column, once its search is closed.
    func closeColumn() -> Bool {
        guard app.shell.showsPanel else { return false }
        if !takesEscape() { setColumn(false) }
        return true
    }

    /// The emoji button was clicked.
    func click() {
        if hasColumn {
            close(animated: false)
            setColumn(!app.shell.showsPanel)
        } else { open() }
    }

    /// `--panel`: as the button would.
    func show() { if hasColumn { setColumn(true) } else { open() } }

    private var hasShown = false
    /// The Mac's panel opens at its top with the smileys' tab selected and their sections unfolded beside it, until it is scrolled.
    private func startAtSmileys() {
        guard !hasShown, let page = entertainmentPages["emoji"] else { return }
        hasShown = true
        app.after(0.05) { [weak page] in
            guard let page, (page.listScroll()?.scrollOffset.y ?? 0) < 1 else { return }
            page.runtime.set("activeTab", .string("segments"))
        }
    }

    // MARK: - The popover

    /// The emoji button's 40 points in the window; nil while it is not to be seen.
    private var button: CGRect? {
        guard app.pane.chatId != nil, app.pane.canWrite || app.pane.editing != nil, app.shell.detail == nil, app.actions.selected == nil, inputView.frame.minX < app.shell.bounds.width,
              !inputView.isHidden, let element = inputView.element(id: "emoji"), !element.style.hidden else { return nil }
        return app.shell.convert(inputView.convert(inputView.absoluteFrame(element), to: nil), from: nil).insetBy(dx: -5, dy: -5)
    }

    func open() {
        guard !isOpen, !app.modals.isOpen, !app.menu.isOpen, let button else { return }
        isOpen = true
        leaving = false
        emojiOnly = app.pane.editing != nil
        frame = Entertainment.popoverFrame(button: button, window: app.shell.bounds.size)
        if emojiOnly {
            popoverSlot.content = emojiSlot.lend()
        } else {
            popoverSlot.content = columnSlot.lend()
        }
        entertainment.setPlace(emojiOnly ? .emojiAlone : .popover)
        for page in entertainmentPages.values { page.runtime.set("menuPanel", .bool(!emojiOnly)) }
        card.runtime.set("p", .record(["x": .double(Double(frame.minX)), "y": .double(Double(frame.minY)), "w": .double(Double(frame.width)), "h": .double(Double(frame.height))]))
        card.isHidden = false
        layer.relayout()
        // Laid out before it shows: a busy computer would draw its first frames in the window's corner.
        card.updateNow()
        turn += 1
        startAtSmileys()
        if !PowerSaving.isOn(.shared) { grow(from: CGPoint(x: button.midX, y: button.midY)) }
        entertainment.willAppear()
        showButton()
        LoomTransaction.flush()
    }

    func close(animated: Bool = true) {
        guard isOpen else { return }
        isOpen = false
        leaving = false
        turn += 1
        let mine = turn
        showButton()
        let end = { [weak self] in
            guard let self, mine == self.turn else { return }
            self.card.isHidden = true
            self.card.layer?.removeAllAnimations()
            // The panel goes back to its column.
            self.popoverSlot.content = nil
            self.emojiSlot.takeBack()
            self.columnSlot.takeBack()
            entertainment.setPlace(.column)
            for page in entertainmentPages.values { page.runtime.set("menuPanel", .bool(false)) }
            LoomTransaction.flush()
        }
        // The search's field gives the keys back to the composer.
        if let focused = app.window.firstResponder as? LoomCoreView, focused.isDescendant(of: popoverSlot) { app.window.makeFirstResponder(nil) }
        guard animated, !PowerSaving.isOn(.shared), let layer = card.layer else { return end() }
        let fade = LoomCABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.15
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        layer.add(fade, forKey: "panel.fade")
        app.after(0.15, end)
    }

    /// Popover's classic opening: it springs from a tenth of its size out of the button in 0.4 seconds and fades in in half of that.
    private func grow(from point: CGPoint) {
        guard let layer = card.layer else { return }
        layer.removeAllAnimations()
        let scale: CGFloat = 0.1, middle = CGPoint(x: layer.bounds.width * layer.anchorPoint.x, y: layer.bounds.height * layer.anchorPoint.y)
        let from = CATransform3DScale(CATransform3DMakeTranslation((point.x - middle.x) * (1 - scale), (point.y - middle.y) * (1 - scale), 0), scale, scale, 1)
        let spring = LoomCASpringAnimation(keyPath: "transform")
        spring.mass = 3
        spring.stiffness = 1000
        spring.damping = 500
        spring.duration = 0.5
        spring.speed = Float(0.5 / 0.4)
        spring.fromValue = from
        spring.toValue = CATransform3DIdentity
        layer.add(spring, forKey: "panel.grow")
        let fade = LoomCABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.2
        layer.add(fade, forKey: "panel.fade")
    }

    // MARK: - Pointer and keys

    private func inside(_ point: CGPoint) -> Bool { frame.insetBy(dx: -27, dy: -27).contains(point) || button?.contains(point) == true }
    private var isBusy: Bool { app.menu.isOpen || app.modals.isOpen || MediaPeek.shared.isOpen }

    private func follow(_ event: LoomInputEvent) {
        let point = app.shell.convert(event.locationInWindow, from: nil)
        switch event.type {
        case .mouseMoved:
            hover(!isBusy && button?.contains(point) == true)
            guard isOpen, !isBusy else { return }
            if inside(point) { leaving = false } else if !leaving { leaving = true; leave() }
        case .leftMouseDown, .rightMouseDown:
            hover(false)
            if isOpen, !isBusy, !inside(point) { close() }
        case .scrollWheel:
            if isOpen, !isBusy, !inside(point) { close() }
        case .leftMouseDragged: hover(false)
        default: break
        }
    }

    /// 0.2 seconds away from it the popover closes, unless a menu of it is open.
    private func leave() {
        let mine = turn
        app.after(0.2) { [weak self] in
            guard let self, self.isOpen, self.leaving, mine == self.turn else { return }
            if self.isBusy { self.leave() } else { self.close() }
        }
    }

    /// The pointer resting on the button for 0.3 seconds opens the popover (ChatInputHoverDelay).
    private func hover(_ on: Bool) {
        guard on != hovering else { return }
        hovering = on
        hoverTurn += 1
        let mine = hoverTurn
        guard on else { return }
        app.after(0.3) { [weak self] in
            guard let self, self.hovering, mine == self.hoverTurn, !self.isBusy, !self.app.shell.showsPanel else { return }
            self.open()
        }
    }

    private var page: LoomView? { entertainmentPages[emojiOnly && isOpen ? "emoji" : entertainment.tab] }
    /// The page's search takes Escape first.
    private func takesEscape() -> Bool {
        guard let page, page.handleTaking("key", [.string("escape")]) else { return false }
        if page.focusedFieldId != nil { app.window.makeFirstResponder(nil) }
        return true
    }

    private func takes(_ event: LoomInputEvent) -> Bool {
        guard isOpen, !isBusy else { return false }
        if event.keyCode == 53 {
            if !takesEscape() { close() }
            return true
        }
        if takesTab(event) { return true }
        // Typing goes to the page's search (`meta typeFocus`); Return and Backspace stay the composer's.
        guard let page, let text = event.characters, let first = text.unicodeScalars.first, first.value >= 0x20, first.value != 0x7F, !(0xF700...0xF8FF).contains(first.value),
              event.modifierFlags.isDisjoint(with: [.control, .command, .option]) else { return false }
        let id = emojiOnly || entertainment.tab == "emoji" ? "searchField" : "search"
        guard let field = page.textInputResponder(id: id), app.window.firstResponder !== field else { return false }
        startTyping(page, id, event)
        return true
    }

    /// Tab goes to the next of the panel's tabs (EntertainmentViewController.showNextSection).
    private func takesTab(_ event: LoomInputEvent) -> Bool {
        guard event.keyCode == 48, event.modifierFlags.isDisjoint(with: [.control, .command, .option, .shift]), !isBusy, isOpen && !emojiOnly || app.shell.showsPanel else { return false }
        entertainment.selectNext()
        return true
    }

    // MARK: - The button

    /// The composer's button: a sticker while the panel is at its stickers or GIFs, highlighted under the pointer and while the panel is open.
    func showButton() {
        inputView.runtime.set("ent", .record(["sticker": .bool(entertainment.tab != "emoji" && app.pane.editing == nil), "on": .bool(isOpen || app.shell.showsPanel)]))
    }
}

/// A key that starts a search: the field takes the focus and the letter. The page opens its search with it, which gives the field
/// the focus again and would select the letter, for the next one to replace.
func startTyping(_ page: LoomView, _ id: String, _ event: LoomInputEvent) {
    focusAtEnd(page, id)?.keyDown(with: event)
    LoomTransaction.flush()
    page.updateNow()
    page.textInputResponder(id: id)?.keyDown(with: LoomInputEvent(type: .keyDown, locationInWindow: .zero, timestamp: event.timestamp, window: nil, modifierFlags: .command,
                                                                  keyCode: 119, characters: "\u{F72B}", charactersIgnoringModifiers: "\u{F72B}"))
}

/// A place of a view that can be lent to another place: the panel is in its column or in the popover.
final class PanelSlot: LoomCoreView {
    var content: LoomCoreView? {
        didSet {
            if let oldValue, oldValue !== content, oldValue.superview === self { oldValue.removeFromSuperview() }
            guard let content else { return }
            if content.superview !== self {
                content.removeFromSuperview()
                addSubview(content)
            }
            content.frame = bounds
        }
    }
    private var home: LoomCoreView?

    func lend() -> LoomCoreView? {
        home = home ?? content
        content = nil
        return home
    }
    func takeBack() {
        guard let home else { return }
        self.home = nil
        content = home
    }

    override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        content?.frame = bounds
    }
}

private(set) var panelHost: PanelHost?

func installPanel(_ app: AppContext) {
    let host = PanelHost(app, column: panelSlot, emoji: emojiPageSlot)
    panelHost = host
    let sticker = entertainment.onSendSticker, gif = entertainment.onSendGif
    entertainment.onSendSticker = { sticker?($0, $1); host.close() }
    entertainment.onSendGif = { gif?($0, $1); host.close() }
}

import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import TDClient

/// AlkuGram's chat features in the window: the unread counts on avatars, "Hide All Chats", long texts, the button back to the
/// first unread message, held buttons and links, voice as text, Delete Unread.
func installAlkuGramChats(_ app: AppContext) {
    let settings = LocalSettings.shared, account = app.account, history = app.history, pane = app.pane
    appTheme.generated["alkuUnread"] = { AvatarUnread.image($0, scale: appTheme.scale) }

    // MARK: Long texts
    pane.onLongText = { [unowned app] length, parts, answer in
        app.modals.openAlert(text: alkuL("Сообщение длиннее \(pane.textLimit) символов (\(length)).", "The message is longer than \(pane.textLimit) characters (\(length))."),
                             buttons: [.init("file", alkuL("Отправить файлом .txt", "Send as .txt File"), .accent), .init("split", alkuL("Разбить на \(parts)", "Split into \(parts)")),
                                       .init("cancel", app.strings("Modal.Cancel", fallback: "Cancel"))]) { button, _ in
            if button == "file" { answer(.file) } else if button == "split" { answer(.split) }
        }
        LoomTransaction.flush()
    }

    // MARK: Hide All Chats
    func leaveAllChats() {
        guard account.hidesAllChats, chatList.list == .main else { return }
        // Not one that asks for the passcode, if there is another.
        let kinds = account.shownFolders
        let open = kinds.first { if case let .folder(id) = $0 { return chatLock?.locks.isOpen(folder: id) != false } else { return true } }
        guard let first = open ?? kinds.first else { return }
        folders.select(first)
        sidebar.select(first)
    }

    // MARK: What is on screen
    let transcribes = shot == nil || app.demo != nil
    var checks = false
    func look() {
        checks = false
        let shown = toUnread(settings) != nil
        if shown != showsToUnread { showsToUnread = shown; layoutNavigation() }
        guard AlkuGramSwitch.voiceAsText.isOn, history.thread?.log != true, let chat = history.chatId, let viewport = historyViewport() else { return }
        let ids = Set(viewport.messageFrames().filter { $0.maxY > viewport.top && $0.minY < viewport.height - viewport.bottom }.map(\.id))
        for message in account.history.messages(chat) where ids.contains(message.id) { history.transcriptions?.reveal(message, asks: transcribes) }
    }
    func lookSoon() {
        guard !checks else { return }
        checks = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MainActor.assumeIsolated { look(); LoomTransaction.flush() } }
    }
    let scrolled = historyView.onScroll
    historyView.onScroll = { element in scrolled?(element); lookSoon() }
    let rows = history.onRows
    history.onRows = { value in rows?(value); lookSoon() }

    // MARK: Changes
    let changed = settings.onChange
    settings.onChange = { key in
        changed?(key)
        switch key {
        case AlkuGramSwitch.hideGroupAvatars.key, AlkuGramSwitch.unreadCountOnAvatars.key, AlkuGramSwitch.disableBotWidgets.key: history.setNeedsUpdate()
        case AlkuGramSwitch.hideAllChatsFolder.key:
            leaveAllChats()
            folders.update()
            sidebar.update()
            layoutListUp()
        case AlkuGramSwitch.voiceAsText.key, AlkuGramNumber.unreadButtonMode.key: lookSoon()
        default: break
        }
    }
    let change = account.onChange
    account.onChange = { type in
        change?(type)
        if type == "updateChatFolders" { leaveAllChats() }
        if ["updateNewMessage", "updateChatReadInbox", "updateChatLastMessage", "updateNewChat"].contains(type) { history.updateAvatarUnread() }
    }
    app.after(0) { leaveAllChats() } // the demo has its folders by then

    // MARK: Delete Unread
    let unread = UnreadAutoDelete(account: account, settings: settings)
    let autosave = MediaAutosave(account: account, settings: settings)
    let raw = account.onRawUpdate
    account.onRawUpdate = { update in raw?(update); unread.handle(update); autosave.handle(update) }

    chatMenu.onNotice = { app.modals.toast($0) } // Block All Members
    installHold(app)
}

// MARK: Back to the first unread message (AlkuGramUnreadButton)

/// The "Unread messages" row when it is above what shows and the setting wants the button in this chat.
private func toUnread(_ settings: LocalSettings) -> Int? {
    guard history.thread == nil, let chat = history.chatId, let viewport = historyViewport(), let key = history.unreadRowKey,
          let index = viewport.rows.firstIndex(where: { $0.key == key }) else { return nil }
    let isPrivate = ["chatTypePrivate", "chatTypeSecret"].contains(account.store.chats[chat]?.type ?? "")
    switch AlkuGramNumber.unreadButtonMode.value(in: settings) {
    case 1: if !isPrivate { return nil }
    case 2: if isPrivate { return nil }
    case 3: return nil
    default: break
    }
    let top = max(0, viewport.height - viewport.contentHeight) - viewport.offset + viewport.rows[..<index].reduce(0) { $0 + $1.height }
    return top + viewport.rows[index].height <= viewport.top ? key : nil
}

func backToUnread() {
    guard let key = toUnread(.shared) else { return }
    scrollHistory(toRow: key, offset: history.topInset)
    LoomTransaction.flush()
}

// MARK: A bot button's menu

/// "Copy Button Text", "Copy Link", "Copy Callback Data": for the target under the click. False: not a button, or switched off.
func openBotButtonMenu(_ target: String?, at point: CGPoint) -> Bool {
    let parts = (target ?? "").split(separator: ":").map(String.init)
    guard AlkuGramSwitch.buttonContextMenu.isOn, parts.count == 4, parts[0] == "markup", let id = Int64(parts[1]), let row = Int(parts[2]), let column = Int(parts[3]), let chat = history.chatId,
          let button = account.history.messages(chat).first(where: { $0.id == id })?.inlineMarkup?.button(row, column) else { return false }
    let copies = button.copies
    guard !copies.isEmpty else { return false }
    app.showMenu(copies.enumerated().map { MenuItem("\($0.offset)", "", $0.element.title, icon: "menu_copy") }, at: point) { picked in
        guard let index = Int(picked) else { return }
        TextClipboard.copy(copies[index].text)
        print("alkugram: bot button: copied \(copies[index].text.count) characters")
        app.modals.toast(strings("Share.Link.Copied", fallback: "Copied to Clipboard"))
    }
    return true
}

/// Holding a link or a bot's button opens the menu of the right click (AlkuGram's alkuGramHoldDelay: 0.45 s).
private func installHold(_ app: AppContext) {
    var press: (point: CGPoint, turn: Int)?
    /// Nothing covers the history there.
    func onHistory(_ point: CGPoint) -> Bool {
        // The pointer's hit test, not drag-and-drop's (AppWindow.sendEvent).
        ShellView.pointerEvents += 1
        defer { ShellView.pointerEvents -= 1 }
        var hit = app.shell.hitTest(app.shell.convert(point, from: nil))
        while let view = hit { if view === historyView { return true }; hit = view.superview }
        return false
    }
    var turn = 0
    let pointer = app.window.onPointer
    app.window.onPointer = { event in
        pointer?(event)
        switch event.type {
        case .leftMouseDown:
            press = nil
            let place = historyView.convert(event.locationInWindow, from: nil)
            guard event.clickCount == 1, event.modifierFlags.isDisjoint(with: [.control, .command, .shift, .option]), !app.menu.isOpen, !app.modals.isOpen, onHistory(event.locationInWindow),
                  let hit = historyClicks.hit(in: historyView, at: place), ["markup", "url", "mention", "user", "hashtag", "cashtag", "command", "phone", "email"].contains(where: { hit.target.hasPrefix($0 + ":") }) else { return }
            turn += 1
            let mine = turn
            press = (event.locationInWindow, mine)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                MainActor.assumeIsolated {
                    guard press?.turn == mine else { return }
                    press = nil
                    textSelector.cancel()
                    historyClicks.cancel()
                    openRowMenu(hit.row, at: event.locationInWindow, place: place)
                    LoomTransaction.flush()
                }
            }
        case .leftMouseDragged: if let from = press?.point, hypot(event.locationInWindow.x - from.x, event.locationInWindow.y - from.y) > 4 { press = nil }
        case .leftMouseUp: press = nil
        default: break
        }
    }
}

// MARK: Send Several Times (alkuGramRepeatSendItem)

extension AppContext {
    var repeatSendItem: MenuItem? {
        pane.mayRepeat ? MenuItem("repeat", "", alkuL("Отправить несколько раз", "Send Several Times"), icon: "menu_forward", submenu: true) : nil
    }

    var repeatSendMenu: MenuSubmenu {
        MenuSubmenu(items: [2, 3, 5, 10, 25, 50, 100].map { MenuItem("\($0)", "", alkuL("\($0) \($0 % 10 == 2 || $0 % 10 == 3 ? "раза" : "раз")", "\($0) Times")) }, title: { $0.fallback }) { [pane] picked in
            guard let count = Int(picked) else { return }
            pane.submitRepeatedly(count, pause: Double(max(0, AlkuGramNumber.repeatSendIntervalMs.value)) / 1000) { seconds, send in
                if seconds == 0 { send() } else { DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated { send(); LoomTransaction.flush() } } }
            }
            LoomTransaction.flush()
        }
    }
}

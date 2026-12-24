import AlkuCore
import AlkuLoom
import Foundation
import LoomPlatform
import LoomUI

/// AlkuGram's privacy: Spy Mode, Ghost Mode, Always Online, locked chats and folders, "Watch secretly?" before stories.
func installAlkuGramPrivacy(_ app: AppContext, stories: StoryViewer, asksInShots: Bool) {
    let settings = LocalSettings.shared, account = app.account
    account.client.holdsBack = { [unowned account] in PrivacyGate.holdsBack($0, rules: ChatRules(settings), myId: account.store.myId) }

    let online = OnlineStatus(account: account, settings: settings), locks = ChatLockHost(app, settings: settings)
    chatLock = locks
    // AlkuGram is in front while any window of it has the keyboard: a call and a mini app have windows of their own.
    var front: Set<ObjectIdentifier> = app.window.isKeyWindow ? [ObjectIdentifier(app.window)] : []
    func moved(_ object: Any?, _ isKey: Bool) {
        guard let window = object as? LoomWindow else { return }
        if isKey { front.insert(ObjectIdentifier(window)) } else { front.remove(ObjectIdentifier(window)) }
        // From one window to another there is a moment without any.
        app.after(0.3) {
            if online.inForeground, front.isEmpty { locks.locks.lockAll() }
            online.inForeground = !front.isEmpty
        }
    }
    NotificationCenter.default.addObserver(forName: LoomWindow.didBecomeKeyNotification, object: nil, queue: nil) { moved($0.object, true) }
    NotificationCenter.default.addObserver(forName: LoomWindow.didResignKeyNotification, object: nil, queue: nil) { moved($0.object, false) }
    NotificationCenter.default.addObserver(forName: LoomWindow.willCloseNotification, object: nil, queue: nil) { moved($0.object, false) }
    online.inForeground = !front.isEmpty
    let changed = settings.onChange
    settings.onChange = { key in
        changed?(key)
        if [AlkuGramSwitch.ghostMode.key, AlkuGramSwitch.alwaysOnline.key].contains(key) { online.update() }
        // Out of Spy Mode, what is on screen is read again.
        if [AlkuGramSwitch.spyMode.key, ChatRules.key].contains(key) { reading.setNeedsUpdate() }
    }
    let auth = account.onAuthState
    account.onAuthState = { auth?($0); online.update() }
    online.update()

    // The Mac's alkuGramAskSpyStories.
    guard asksInShots else { return }
    stories.ask = { [unowned app] chat, open in
        guard !AlkuGramSwitch.spyMode.isOn, AlkuGramSwitch.askSpyStories.isOn, chat != app.account.store.myId else { return open() }
        app.modals.openAlert(title: alkuL("Смотреть незаметно?", "Watch secretly?"),
                             text: alkuL("Включить Spy-режим? Автор не увидит, что вы смотрели историю.", "Turn on Spy Mode? The author won’t see that you viewed the story."),
                             buttons: [.init("spy", alkuL("Смотреть незаметно", "Watch Secretly"), .accent), .init("open", alkuL("Смотреть обычно", "Watch Normally")),
                                       .init("never", alkuL("Обычно и больше не спрашивать", "Normally, Don’t Ask Again"))]) { button, _ in
            switch button {
            case "spy": settings.set(AlkuGramSwitch.spyMode.key, true)
            case "never": settings.set(AlkuGramSwitch.askSpyStories.key, false)
            case "open": break
            // Escape: nothing opens.
            default: return
            }
            open()
        }
        LoomTransaction.flush()
    }
}

/// Set once the features are installed.
var chatLock: ChatLockHost?

/// Asks for the passcode before a locked chat or folder opens.
final class ChatLockHost {
    let locks: ChatLocks
    private let app: AppContext, settings: LocalSettings
    private var asking = false

    init(_ app: AppContext, settings: LocalSettings) {
        self.app = app
        self.settings = settings
        locks = ChatLocks(settings)
        // A folder picked in the strip or the column: until the passcode is right, the list shown stays.
        let tab = folders.onSelect, side = sidebar.onSelect
        folders.onSelect = { [unowned self] kind in self.select(kind) { tab?(kind) } }
        sidebar.onSelect = { [unowned self] kind in self.select(kind) { side?(kind) } }
    }

    private func select(_ kind: ChatListKind, _ open: @escaping () -> Void) {
        let shown = chatList.list
        guard case let .folder(id) = kind, kind != shown, asks(folder: id, then: { folders.select(kind); sidebar.select(kind); open() }) else { return open() }
        folders.select(shown)
        sidebar.select(shown)
    }

    private var hasPasscode: Bool { windowLock?.store.isSet == true }

    /// True: the chat is locked and the passcode is asked for; `then` runs once it was right.
    func asks(chat: Int64, then open: @escaping () -> Void) -> Bool {
        guard hasPasscode, !locks.isOpen(chat: chat) else { return false }
        ask(alkuL("Открыть защищённый чат", "Open a Locked Chat")) { [locks] in locks.opened(chat: chat); open() }
        return true
    }

    func asks(folder: Int64, then open: @escaping () -> Void) -> Bool {
        guard hasPasscode, !locks.isOpen(folder: folder) else { return false }
        ask(alkuL("Открыть защищённую папку", "Open a Locked Folder")) { [locks] in locks.opened(folder: folder); open() }
        return true
    }

    /// "Open with Passcode" in the chat's menu. Turning it off asks too, or anyone at the computer could.
    func toggles(_ item: String, _ chat: Int64) -> Bool {
        guard item == "rule.locked" else { return false }
        let rules = ChatRules(settings)
        if rules.has(ChatRules.locked, chat) {
            guard hasPasscode else { rules.toggle(item, chat); return true }
            ask(alkuL("Снять защиту с чата", "Remove the Chat’s Lock")) { rules.toggle(item, chat) }
        } else if needsPasscode() {
            // The chat is open right now: it locks the next time it opens.
            locks.opened(chat: chat)
            rules.toggle(item, chat)
        }
        return true
    }

    func folderItem(_ id: Int64) -> MenuItem {
        MenuItem("lock", "", locks.isLocked(folder: id) ? alkuL("Снять замок с папки", "Unlock Folder") : alkuL("Замок на папку", "Lock Folder"), icon: "menu_lock")
    }

    func toggle(folder id: Int64) {
        guard locks.isLocked(folder: id) else { if needsPasscode() { locks.setLocked(folder: id, true) }; return }
        guard hasPasscode else { locks.setLocked(folder: id, false); return }
        ask(alkuL("Снять замок с папки", "Unlock the Folder")) { [locks] in locks.setLocked(folder: id, false) }
    }

    /// A lock needs a passcode: without one, offers to set it.
    private func needsPasscode() -> Bool {
        if hasPasscode { return true }
        Task { @MainActor [app] in
            if await app.modals.confirm(title: alkuL("Нужен код-пароль", "A Passcode Is Needed"),
                                        text: alkuL("Чаты и папки на замке открываются код-паролем AlkuGram. Сначала задайте его в настройках.", "Locked chats and folders open with AlkuGram’s passcode. Set one in Settings first."),
                                        ok: alkuL("Открыть настройки", "Open Settings")) { app.openSettings("passcode") }
            LoomTransaction.flush()
        }
        return false
    }

    private func ask(_ title: String, _ done: @escaping () -> Void) {
        guard !asking, let store = windowLock?.store else { return }
        asking = true
        Task { @MainActor [app] in
            var form = ModalForm(title: title, sections: [.init(rows: [.text("passcode", placeholder: app.strings("Passcode.EnterPasscodePlaceholder", fallback: "Enter your passcode"), secure: true)])], ok: "OK")
            form.check = { values in
                await withCheckedContinuation { next in
                    store.check(values.text("passcode")) { answer in
                        switch answer {
                        case .right: next.resume(returning: nil)
                        case .wrong: next.resume(returning: .init("passcode"))
                        case let .wait(seconds): next.resume(returning: .init("passcode", alkuL("Подождите \(seconds) с", "Wait \(seconds) s")))
                        }
                    }
                }
            }
            let answer = await app.modals.form(form)
            asking = false
            if answer != nil { done() }
            LoomTransaction.flush()
        }
    }
}

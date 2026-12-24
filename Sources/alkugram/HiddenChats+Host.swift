import AlkuCore
import AlkuDesktop
import AlkuLoom
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Chats behind a phrase (HiddenChatsCoordinator of the Mac): the phrase typed in the chat search opens their space, which is
/// then the only list; Ctrl+L, the lock, sleep, five idle minutes or another account close it. What keeps the chats out of
/// everything else is TDVeil. In demo mode the phrases are in the demo's own folder.
///   --hidden-chats <ids>          (demo) hides these chats behind the phrase "correct horse battery"
///   --hidden-open                 (demo) starts in that space
///   --hidden-about                opens How safe is this?
///   --hidden-idle <seconds>       (demo) shortens the five minutes
@MainActor
func installHiddenChats(_ app: AppContext) {
    let host = HiddenChatsHost(app)
    hiddenSpace = host
    host.install()
}

nonisolated(unsafe) var hiddenSpace: HiddenChatsHost?

final class HiddenChatsHost {
    static let demoPhrase = "correct horse battery"
    let app: AppContext
    let store: HiddenSpaceStore
    private let gate: HiddenSpaceGate
    private(set) var slot: HiddenSpaceSlot?
    /// The card in the empty chat while a space is open.
    var card: LoomView? { isOpen ? cardView : nil }
    private var cardView: LoomView?
    private var tipsWereShown = false
    private var idleLimit = 300.0
    var lastInput = WindowLock.clock()
    private var systemBus: DBusConnection?
    private var hidden: HiddenChats { app.account.hidden }
    private var strings: Strings { app.strings }
    private static let hintKey = "hiddenchats.hint"
    private var hintLayout = Value.null

    init(_ app: AppContext) {
        self.app = app
        let folder = demo ? URL(fileURLWithPath: directory) : accountsDirectory.root
        store = HiddenSpaceStore(directory: folder.appendingPathComponent("hidden-space"))
        gate = HiddenSpaceGate(store: store)
    }

    var isOpen: Bool { slot != nil }
    private var user: Int64? { app.account.store.myId }

    @MainActor func install() {
        app.settings.onProtectionPage = { [weak self] id in MainActor.assumeIsolated { self?.openPage(id) } }
        installList()
        do {
            let libraries = Screens.declarations(["widgetHiddenSpace"])
            for (name, body) in [("explain", { [weak self] in self?.explain() }), ("hideChats", { [weak self] in self?.choose() }), ("leave", { [weak self] in _ = self?.leave() })] as [(String, @MainActor () -> Void)] {
                libraries.implementAction("widgetHiddenSpace." + name) { _, call in call.reply(); MainActor.assumeIsolated { body() } }
            }
            cardView = try app.makeView("widget.hiddenspace", libraries: libraries)
        } catch { print("alkugram: widget.hiddenspace: \(error)") }

        // A shot of a real account reads which chats are hidden, and opens nothing.
        guard demo || shot == nil else { return }
        chatSearch.gate = { [weak self] text, passes in self?.check(text, opens: true, passes) }
        searchHost?.gateSwitcher { [weak self] text, passes in self?.check(text, opens: false, passes) }
        if case let .success(bus) = DBusConnection.system() {
            bus.subscribe(sender: nil, path: "/org/freedesktop/login1", interface: "org.freedesktop.login1.Manager", signal: "PrepareForSleep") { [weak self] _, args in
                if args[0] == .bool(true) { DispatchQueue.main.async { MainActor.assumeIsolated { _ = self?.leave() } } }
            }
            systemBus = bus
        }
        // Hidden while AlkuGram was closed on this chat, or by another account's window: it must not stay on the screen.
        app.after(0) { [weak self] in self?.closeConcealed() }
        demoOptions()
    }

    // MARK: The phrase

    /// `passes(false)`: the text opens a space (or something newer was typed), and no request may carry it.
    private func check(_ text: String, opens: Bool, _ passes: @escaping (Bool) -> Void) {
        guard store.isPrepared else { passes(true); return }
        gate.evaluate(text) { [weak self] outcome in
            switch outcome {
            case .notMatched: passes(true)
            case .superseded: passes(false)
            case let .matched(slot):
                passes(false)
                if opens { MainActor.assumeIsolated { self?.enter(slot) } }
            }
        }
    }

    @MainActor func enter(_ slot: HiddenSpaceSlot) {
        guard let user, windowLock?.isLocked != true else { return }
        // The phrase goes from the field first.
        closeSearch()
        app.window.makeFirstResponder(nil)
        if self.slot?.index == slot.index { return }
        if isOpen { shut() } else { tipsWereShown = emptyTips.shown }
        self.slot = slot
        lastInput = WindowLock.clock()
        app.openTab("chats")
        hidden.enter(slot.chats(of: user))
        card(shown: true)
        app.modals.closeAll()
        refresh()
        LoomTransaction.flush()
        rewrite()
        print("alkugram: hidden chats are open")
    }

    /// True: a space was open. Everything of it leaves the screen before the chats go.
    @discardableResult
    func leave() -> Bool { MainActor.assumeIsolated { leaves() } }

    @MainActor private func leaves() -> Bool {
        guard isOpen else { return false }
        shut()
        slot = nil
        card(shown: tipsWereShown)
        refresh()
        LoomTransaction.flush()
        print("alkugram: hidden chats are closed")
        return true
    }

    /// The space's card and the everyday one share a place: it is emptied first.
    @MainActor private func card(shown: Bool) {
        if emptyTips.shown { emptyTips.toggle(); LoomTransaction.flush() }
        if shown { emptyTips.toggle() }
    }

    @MainActor private func shut() {
        let chats = hidden.space.map(hidden.with) ?? []
        nativeMenus.close()
        viewerMenus.close()
        app.menu.close()
        app.modals.closeAll()
        viewer.close()
        stories.close()
        instantViewHost?.close()
        closeSettings()
        if chatSearch.isActive { closeSearch() }
        close(chats)
        hidden.leave()
    }

    /// Takes chats from the screen: the open one, the profile, what plays, the notifications.
    @MainActor private func close(_ chats: Set<Int64>) {
        if let peer = profile.current?.peer, chats.contains(peer) { profile.close() }
        if let chat = history.chatId, chats.contains(chat) {
            // At once, not after a slide.
            shell.chatIsOpen = false
            history.close()
            pane.show(nil)
            shell.onDetail?()
            _ = listView.handle("select", [.string("")])
        }
        if let playing = voice.track?.chatId, chats.contains(playing) { voice.stop() }
        for chat in chats { desktopNotifier?.withdraw(chat) }
    }

    @MainActor private func closeConcealed() { close(app.account.client.veil.hiddenNow) }

    /// All places are written again, so that their dates do not tell which one was used.
    private func rewrite() {
        guard let user else { return }
        DispatchQueue.global(qos: .utility).async { [store] in try? store.refresh(names: HiddenSpaceSlot.files(of: user)) }
    }

    func checkIdle() {
        if isOpen, WindowLock.clock() - lastInput >= idleLimit { leave() }
    }

    private func refresh() {
        chatList.setNeedsUpdate()
        loadFolders()
        folders.update()
        sidebar.update()
        emptyTips.update()
        launcherBadge?.schedule()
    }

    // MARK: Which chats

    /// Add Chats of the menus.
    func addChats() { MainActor.assumeIsolated { choose() } }

    /// The picker shows everything outside the space, and the contacts that have no chat yet.
    @MainActor func choose() {
        guard let slot, let user else { return }
        Task { @MainActor in
            let store = app.account.store
            let contacts = ((try? await app.account.client.request(TDObject("getContacts")))?["user_ids"]).map(Self.ids) ?? []
            var ids = store.everydayList(.main) + store.everydayList(.archive)
            let known = Set(ids)
            ids = (ids + contacts.filter { !known.contains($0) }).filter { $0 != user && !hidden.with(hidden.ids).contains($0) }
            var request = PeerPickerRequest(title: strings("HiddenChats.HideChats"), source: .peers(ids), kinds: [.users, .bots, .groups, .channels], limit: 100)
            request.excluded = [user]
            guard let chosen = await app.pickers.pick(request), !chosen.isEmpty, self.slot === slot else { return }
            let chats = Set(chosen)
            do {
                try slot.setChats(slot.chats(of: user).union(chats), of: user)
                guard hidden.hide(chats) else { throw HiddenSpaceError.slotChanged }
            } catch { saveFailed(); return }
            for chat in chats { desktopNotifier?.withdraw(chat) }
            refresh()
            rewrite()
        }
    }

    @MainActor func show(_ chat: Int64) {
        guard let slot, let user else { return }
        // A chat that belongs to a hidden one comes with it.
        let owners = hidden.ids.filter { hidden.with([$0]).contains(chat) }
        close(hidden.with(owners))
        do {
            try slot.setChats(slot.chats(of: user).subtracting(owners), of: user)
            guard hidden.unhide(owners) else { throw HiddenSpaceError.slotChanged }
        } catch { saveFailed(); return }
        refresh()
        rewrite()
    }

    @MainActor private func saveFailed() { app.modals.toast(strings("HiddenChats.Phrase.SaveFailed")) }

    static func ids(_ value: Any) -> [Int64] { (value as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.int64Value } }

    /// The row menu's Show in Main List, without what would show on other lists; the line that says to choose chats.
    private func installList() {
        let change = listActions.changeItems, pick = listActions.pickItem
        listActions.changeItems = { [weak self] chat, items in
            let items = change?(chat, items) ?? items
            guard self?.isOpen == true else { return items }
            let gone: Set = ["pin", "unpin", "archive", "unarchive", "folders", "removeFromFolder"]
            var rest: [MenuItem] = []
            for item in items where !gone.contains(item.id) {
                if item.kind == .separator, rest.isEmpty || rest.last?.kind == .separator { continue }
                rest.append(item)
            }
            return [MenuItem("showInMainList", "HiddenChats.ShowInMainList", "Show in Main List", icon: "menu_eye"), .separator] + rest
        }
        listActions.pickItem = { [weak self] chat, id in
            if id == "showInMainList" { MainActor.assumeIsolated { self?.show(chat) }; return true }
            return pick?(chat, id) ?? false
        }
        app.after(0) { [weak self] in
            // After Birthdays, whose place in the list this takes while a space is open.
            let banner = chatList.banner, tapped = chatList.onBanner
            chatList.banner = {
                guard let self, self.isOpen else { return banner?() }
                return self.hint()
            }
            chatList.onBanner = { key, close in
                guard key == Self.hintKey else { tapped?(key, close); return }
                MainActor.assumeIsolated {
                    guard let self, let user = self.user else { return }
                    if close { self.slot?.dismissHint(of: user); chatList.setNeedsUpdate(); self.rewrite() } else { self.choose() }
                }
            }
        }
    }

    private func hint() -> Value? {
        guard let slot, let user, !slot.hintDismissed(of: user) else { return nil }
        let words = ListBanner(title: strings("HiddenChats.Widget.AddChats"), info: strings("HiddenChats.AddChats.Info"), lines: 4)
        let layout = words.layout(width: CGFloat(chatList.width))
        if layout != hintLayout {
            hintLayout = layout
            app.after(0) { listView.runtime.set("birthdayBanner", layout) }
        }
        return words.row(id: Self.hintKey, width: CGFloat(chatList.width), palette: app.palette)
    }

    // MARK: Privacy ▸ Hidden Chats

    @MainActor func openPage(_ id: String) {
        guard id == "hiddenChats" else { return }
        page(change: false)
    }

    @MainActor private func page(change: Bool) {
        app.pushSettingsPage("hiddenchats.phrase", change ? "HiddenChats.Phrase.ChangeTitle" : "HiddenChats.Phrase.Title",
                             ["change": .bool(change), "spaceActions": .bool(!change && isOpen), "minLength": .int(HiddenSpacePhrase.minimumLength)])
        guard let view = settingsDetail.top else { return }
        view.onEmit = { [weak self, weak view] name, args in
            guard let self, let view else { return }
            MainActor.assumeIsolated {
                switch name {
                case "submit", "save": self.save(view, change: change)
                case "link": self.explain()
                case "open" where args.first?.text == "change": if self.isOpen { self.page(change: true) } else { self.closed() }
                case "open" where args.first?.text == "delete": self.delete()
                default: break
                }
            }
        }
    }

    @MainActor private func closed() { app.modals.openAlert(text: strings("HiddenChats.Phrase.Closed"), buttons: [.init("ok", strings("Alert.OK", fallback: "OK"), .accent)]) { _, _ in } }
    @MainActor private func say(_ key: String) { app.modals.openAlert(text: strings(key), buttons: [.init("ok", strings("Alert.OK", fallback: "OK"), .accent)]) { _, _ in } }

    @MainActor private func save(_ view: LoomView, change: Bool) {
        // What is typed stays in the page's secret fields until here.
        let phrase = view.secretField("hiddenchats.phrase").text, again = view.secretField("hiddenchats.repeat").text
        guard let normalized = HiddenSpacePhrase.normalize(phrase) else { view.shake(id: "phrase"); return }
        guard HiddenSpacePhrase.normalize(again) == normalized else { view.shake(id: "repeat"); return }
        guard !change || slot != nil else { closed(); return }
        // A shot of a real account changes nothing.
        guard demo || shot == nil else { print("alkugram: a phrase is set in demo mode only for shots"); return }
        Task { @MainActor in
            guard await app.modals.confirm(title: strings("HiddenChats.Phrase.RememberHeader"), text: strings("HiddenChats.Phrase.RememberText"), ok: strings("HiddenChats.Phrase.RememberOK")) else { return }
            guard !change || slot != nil else { closed(); return }
            let result = await write(normalized, over: change ? slot : nil)
            switch result {
            case let .success(updated):
                if change, slot?.index == updated.index { slot = updated }
                for name in ["phrase", "repeat"] { view.secretField("hiddenchats." + name).clear() }
                if settingsDetail.top === view { settingsBack() }
                app.modals.toast(strings(change ? "HiddenChats.Phrase.Changed" : "HiddenChats.Phrase.SetDone"))
            case .failure(HiddenSpaceError.phraseInUse): say("HiddenChats.Phrase.InUse")
            case .failure(HiddenSpaceError.headerUnavailable), .failure(HiddenSpaceError.lockUnavailable): say("HiddenChats.Phrase.Unavailable")
            case .failure: say("HiddenChats.Phrase.SaveFailed")
            }
            LoomTransaction.flush()
        }
    }

    /// Off the main thread: the phrase takes 64 MB and a moment to derive.
    private func write(_ phrase: String, over slot: HiddenSpaceSlot?) async -> Result<HiddenSpaceSlot, Error> {
        let names = user.map(HiddenSpaceSlot.files) ?? []
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [store] in
                let result = Result<HiddenSpaceSlot, Error> {
                    try store.prepare()
                    let updated = try slot.map { try store.changePhrase(of: $0, to: phrase) } ?? store.create(phrase: phrase).slot
                    try? store.refresh(names: names)
                    return updated
                }
                DispatchQueue.main.async { continuation.resume(returning: result) }
            }
        }
    }

    @MainActor private func delete() {
        guard isOpen else { closed(); return }
        Task { @MainActor in
            guard await app.modals.confirm(title: strings("HiddenChats.Phrase.DeleteHeader"), text: strings("HiddenChats.Phrase.DeleteText"), ok: strings("HiddenChats.Phrase.DeleteOK"), destructive: true) else { return }
            guard let slot, let user else { closed(); return }
            // The chats first: a list that cannot be written leaves the space as it was.
            guard hidden.unhide(slot.chats(of: user)) else { saveFailed(); return }
            do { try store.remove(slot, user: user) } catch { saveFailed() }
            leave()
            rewrite()
        }
    }

    // MARK: How safe is this?

    @MainActor func explain() {
        func fact(_ icon: String, _ name: String) -> AboutFeature.Fact {
            .init(icon: "hidden.about." + icon, title: strings("HiddenChats.About.\(name)Title"), text: strings("HiddenChats.About.\(name)Text"))
        }
        app.modals.open(AboutFeature(sticker: "monkey_unsee", title: strings("HiddenChats.Phrase.Title"), text: strings("HiddenChats.About.Description"), facts: [
            fact("eye", "OutOfSight"), fact("key", "Phrase"), fact("computer", "ThisMac"), fact("stack", "Spaces"), fact("phone", "Calls"), fact("warning", "Forget"), fact("lock", "Closes"),
        ], footer: strings("HiddenChats.About.Footer")), button: strings("Monetization.Intro.Understood", fallback: "Understood"))
    }

    // MARK: Demo

    @MainActor private func demoOptions() {
        if app.flag("--hidden-about") { app.after(1) { [weak self] in self?.explain() } }
        guard demo else { return }
        if let seconds = app.option("--hidden-idle").flatMap(Double.init) { idleLimit = seconds }
        guard let list = app.option("--hidden-chats") else { return }
        let chats = Set(list.split(separator: ",").compactMap { Int64($0) })
        app.after(0.3) { [weak self] in
            guard let self, let user = self.user, case let .success(slot) = await self.write(Self.demoPhrase, over: nil) else { return }
            try? slot.setChats(chats, of: user)
            self.hidden.hide(chats)
            self.refresh()
            print("alkugram: hidden in the demo: \(chats.count)")
            if self.app.flag("--hidden-open") { self.enter(slot) }
        }
    }
}

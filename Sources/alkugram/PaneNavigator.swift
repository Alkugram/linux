import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// Shows what `PaneNavigation` says is open right of the list: the chat, the profile over it (in the shell's `info`
/// place, or in `detail` when it lies over a Settings page), or Settings. Every way to open or close one of them comes
/// through here, so that Back, Escape and the rest agree (docs/profile-navigation.md).
final class PaneNavigator {
    private(set) var state = PaneNavigation()
    /// Set once there is a profile column (main.swift); a chat can be open before.
    private var profiles: (library: ProfileLibrary, column: ProfileColumnView)?
    /// A page in the profile's place, over the profile: the Edit pages of a group (Admin+Host).
    var over: LoomCoreView? { didSet { if over !== oldValue { placeColumn() } } }
    /// Settings' section that is open (its row in the list is marked).
    var settingsScreen: String?

    private var isShowing = false
    /// Where a chat under other pages was: its topic and how far it was scrolled, by its place in the stack.
    private struct Left { var thread: HistoryThread?, title: (String, String), scroll: (key: Int, offset: CGFloat)? }
    private var left: [Int: Left] = [:]

    func use(_ library: ProfileLibrary, _ column: ProfileColumnView) {
        profiles = (library, column)
        library.onProfile = { [unowned self] in self.openProfile($0) }
        library.onBack = { [unowned self] in self.back(); return true }
        // Closed by itself (hidden chats, …).
        library.onClose = { [unowned self] in
            guard !self.isShowing else { return }
            self.state.closeProfiles()
            self.show()
        }
        // The header's title and Info in the menu ask for the chat's own profile (ChatPaneLibrary.showInfo).
        let laidOut = pane.onLayout
        pane.onLayout = { [unowned self] in
            if !self.isShowing, pane.infoShown != self.showsInfo {
                if pane.infoShown, let chat = pane.chatId { self.openProfile(chat) } else { self.state.closeProfiles(); self.show() }
            }
            laidOut?()
        }
    }

    // MARK: - Opening

    func openChat(_ id: Int64) {
        let hadSettings = state.hasSettings
        left = [:]
        state.openChat(id)
        show(again: true)
        if hadSettings { forgetSettings() }
    }

    /// Opens a chat over what is shown: Back leads back here.
    func pushChat(_ id: Int64) {
        guard state.top != .chat(id) else { openChatAgain(); return }
        leaveChat()
        state.pushChat(id)
        show(again: true)
    }
    private func openChatAgain() { if let chat = state.chat { display(chat) } }

    /// Runs `body`; the chat it opens goes over what is shown.
    func over(_ body: () -> Void) {
        let before = opensOver
        opensOver = true
        body()
        opensOver = before
    }
    private(set) var opensOver = false

    func openProfile(_ peer: Int64) {
        guard state.openProfile(peer) else {
            // That one is on top: the Mac beeps and shakes it.
            if let column = profiles?.column { Shake.view(column) }
            return
        }
        composeHost?.close()
        show()
    }

    func openSettings(_ screen: String) {
        settingsScreen = screen
        state.openSettings()
        show()
    }
    /// The page just pushed on Settings' pages covers the profile it was opened from.
    func pushSettings() {
        state.pushSettings(from: max(0, settingsDetail.stack.count - 1))
        show()
    }

    /// Shows a chat: the one under the open profile again, else over what is shown.
    func showChat(_ id: Int64) {
        if state.top != .chat(id), state.pages.dropLast().last == .chat(id) { back() } else { alkugram.openChat(id, over: true) }
    }

    // MARK: - Closing

    /// One page back; false when nothing was open.
    @discardableResult
    func back() -> Bool {
        guard let top = state.top else { return false }
        if case .settings(let from) = top {
            if settingsDetail.stack.count > from + 1 { settingsDetail.pop(); return true }
            state.back()
            show()
            if from > 0 {
                while settingsDetail.stack.count > from { settingsDetail.pop() }
                profiles?.library.reloadInfo() // the form changed it
            } else {
                forgetSettings()
                // The list shows the tab it had before Settings again (MainViewController.navigationWillChangeController).
                returnFromSettings()
            }
        } else {
            state.back()
            show()
        }
        return true
    }

    /// Settings' pages go; what they covered, or a profile over them, stays.
    func leaveSettings() {
        guard state.hasSettings else {
            if shell.detail != nil, shell.detail !== profiles?.column { shell.detail = nil }
            return
        }
        state.leaveSettings()
        show()
        forgetSettings()
    }

    /// A chat left the lists (deleted, left): so do its pages.
    func remove(_ id: Int64) {
        if state.pages.contains(where: { $0 == .chat(id) }) || state.profiles.contains(where: { $0.peer == id }) {
            state.remove(id)
            left = [:]
            show()
        } else if history.chatId == id { show() }
    }

    func close() {
        let hadSettings = state.hasSettings
        state.close()
        left = [:]
        show()
        if hadSettings { forgetSettings() }
    }

    /// The chat again, when a profile covers it (a message of it is to be seen).
    func uncoverChat() {
        guard state.top?.isProfilePage == true, let chat = pane.chatId, state.chat == chat else { return }
        let hadSettings = state.hasSettings
        left = [:]
        state.openChat(chat)
        show()
        if hadSettings { forgetSettings() }
    }

    /// The search in a profile's shared media or in the chat, before the page itself.
    func endSearch() -> Bool {
        if state.top?.isProfilePage == true { return profiles?.library.endSearch() == true }
        return !shell.chatIsCovered && pane.search != nil && pane.unwindSearch(closing: true)
    }

    /// Left (NavigationViewController.backKeyAction): back, unless a text is being written or the chat has a search.
    func leftKey() -> Bool {
        if state.top?.isProfilePage == true {
            return !isWriting && back()
        }
        guard case .chat = state.top, shell.page == "chats", !shell.chatIsCovered, pane.field.text.isEmpty, pane.editing == nil, pane.replyTo == nil, pane.search == nil,
              !isWriting || inputView.focusedFieldId == "chat.input.text" else { return false }
        return back()
    }
    private var isWriting: Bool { LiveRestyle.loomViews(in: shell).contains { $0.focusedFieldId != nil } }

    /// One column or two: the chat's back button is there when there is something to go back to.
    func layoutChanged() { placed() }

    // MARK: - Showing

    private var showsInfo: Bool { state.top?.isProfilePage == true && !state.isOverSettings }

    private func show(again: Bool = false) {
        isShowing = true
        defer { isShowing = false; placed() }
        if let chat = state.chat {
            if again || pane.chatId != chat || !shell.chatIsOpen {
                display(chat)
                if !again { comeBack(chat) }
            }
        }
        if let profiles {
            let entries = state.profiles
            if entries.isEmpty { if profiles.library.isOpen { profiles.library.close() } } else { profiles.library.show(entries) }
        }
        // What takes the place first, then what leaves it: one column does not slide the list in between.
        if state.isOverSettings {
            placeColumn()
            pane.showInfo(false)
        } else if case .settings = state.top {
            if shell.detail !== settingsDetail { shell.detail = settingsDetail }
            placeColumn()
            pane.showInfo(false)
        } else {
            if !showsInfo { pane.showInfo(false) }
            placeColumn()
            if showsInfo { pane.showInfo(true) }
            if shell.detail != nil, shell.detail === profiles?.column || shell.detail === settingsDetail { shell.detail = nil }
        }
        if state.chat == nil { hideChat() }
    }

    /// The column (or the page over it) in the place that the profile has now.
    private func placeColumn() {
        guard let column = profiles?.column else { return }
        let view = over ?? column, was = isShowing
        isShowing = true
        defer { isShowing = was }
        if state.isOverSettings {
            guard shell.detail !== view else { return }
            if shell.info != nil { shell.info = nil }
            view.isHidden = false
            shell.detail = view
        } else {
            if let detail = shell.detail, detail === view || detail === column { shell.detail = nil }
            if shell.info !== view { shell.info = view }
        }
    }

    /// After every change: the marks and the keyboard follow.
    private func placed() {
        let own = tabBar.selectedKey == "settings" && state.profiles.last.map { $0.peer == account.store.myId && !$0.fromChat } == true && state.top?.isProfilePage == true
        let screen = own ? "ownProfile" : state.hasSettings ? settingsScreen : nil
        if tabPages.settingsScreen != screen { tabPages.settingsScreen = screen }
        let back = shell.state == .single || state.pages.count > 1
        if pane.panels.backToList != back { pane.panels.backToList = back; pane.update() }
        // Typing goes to what is seen.
        if state.top?.isProfilePage == true, inputView.focusedFieldId != nil { window.makeFirstResponder(nil) }
        LoomTransaction.flush()
    }

    /// Someone else gave the chat's place away or back (a room, the archive's settings).
    func detailChanged() {
        guard !isShowing else { return }
        if shell.detail === settingsDetail {
            if case .settings = state.top { return }
            state.openSettings()
            isShowing = true
            pane.showInfo(false)
            isShowing = false
        } else if shell.detail == nil {
            if case .settings = state.top { state.leaveSettings() }
            // What was open under a page of someone else's (New Group) comes back.
            if state.isOverSettings || showsInfo { show() }
        }
    }

    /// Once the pages have slid away.
    private func forgetSettings() { shell.afterSlide { [unowned self] in if !self.state.hasSettings { settingsDetail.clear() } } }

    // MARK: - The chat

    private func display(_ id: Int64) {
        composeHost?.close()
        // The other chat stands there at once: its composer, its header and its messages.
        for view in [inputView, headerView, historyView] { Motion.settle(view, for: 0.35) }
        history.show(id)
        pane.show(id)
        shell.chatIsOpen = true
        shell.onDetail?()
        _ = listView.handle("select", [.string(ChatListLibrary.key(id))])
    }

    private func hideChat() {
        guard let id = history.chatId else { return }
        // In one column it slides away with its messages.
        shell.chatIsOpen = false
        shell.afterSlide {
            guard history.chatId == id, !shell.chatIsOpen else { return }
            history.close()
            pane.show(nil)
        }
        shell.onDetail?()
        _ = listView.handle("select", [.string("")])
    }

    /// The Mac keeps a covered chat's controller; here its topic and its place are noted, to stand there again.
    private func leaveChat() {
        guard let index = state.pages.lastIndex(where: { $0 == .chat(pane.chatId ?? 0) }) else { return }
        let place = historyScrolledUp ? historyView.scrollPosition() : nil
        left[index] = Left(thread: history.thread, title: pane.panels.thread.map { ($0.title, $0.status) } ?? ("", ""),
                           scroll: place.flatMap { place in place.key.asDouble.map { (Int($0), place.offset) } })
    }

    private func comeBack(_ id: Int64) {
        guard let index = state.pages.lastIndex(of: .chat(id)), let was = left.removeValue(forKey: index) else { return }
        left = left.filter { $0.key < index }
        if let thread = was.thread, !thread.scheduled { topics.enter(thread, title: was.title) }
        // After the place a chat takes by itself when it opens.
        if let scroll = was.scroll { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { if pane.chatId == id { scrollHistory(toRow: scroll.key, offset: scroll.offset) } } }
    }
}

let navigator = PaneNavigator()

extension PaneNavigation.Page {
    var isProfilePage: Bool { if case .profile = self { true } else { false } }
}

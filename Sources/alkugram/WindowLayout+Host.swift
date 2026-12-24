import AlkuLoom
import Foundation
import LoomPlatform
import LoomUI
import LoomUICore

/// The window as it gets narrower and wider (SplitLayout.swift has the Mac's rules, ShellView the frames): what each layout
/// means for the chat list, the header's back button, the keys, the panels over the chat, and what is kept for the next start.
/// `--compact-list` starts with the narrow list; `size:<w>:<h>` in a `--do` script resizes the window.
func installWindowLayout(_ app: AppContext) {
    let shell = app.shell, pane = app.pane, settings = LocalSettings.shared

    /// Ends whatever lies over the list in one column (MainRouting's closeRoot).
    func showList() {
        composeHost?.close()
        navigator.close()
    }
    /// The list with its texts again (needFullsize), where something else than chats is to be shown in it.
    func widen() {
        guard shell.isCompact else { return }
        shell.isCompact = false
        if app.demo == nil { settings.set("list.compact", false) }
    }

    shell.slides = { !PowerSaving.isOn(.shared) }

    func applyMinimum() {
        // A smaller --width or --height keeps its own size.
        FullScreen.setMinimumSize(width: min(width, Double(shell.minimumSize.width)), height: min(height, Double(shell.minimumSize.height)))
    }
    func splitChanged() {
        let compact = shell.isCompact
        chatList.isCompact = compact
        listTop.runtime.set("compact", .bool(compact))
        if compact {
            if chatSearch.isActive { closeSearch() }
            if listTop.focusedFieldId != nil { app.window.makeFirstResponder(nil) }
            if tabBar.selectedKey != "chats" { tabBar.select("chats") }
        }
        applyMinimum()
        syncStories()
        paneChanged()
    }
    /// Which of the column's things are on screen now.
    var single: Bool?, listShown: Bool?, covered = false
    func paneChanged() {
        let one = shell.state == .single
        if one != single {
            single = one
            navigator.layoutChanged()
        }
        if shell.showsList != listShown {
            listShown = shell.showsList
            connectingView.isHidden = connecting.text == nil || !shell.showsList
            layoutListUp()
        }
        if shell.chatIsCovered != covered {
            covered = shell.chatIsCovered
            layoutChatActions()
            layoutNavigation()
            if app.actions.selected != nil { publishSelection() }
        }
        if shell.detail !== profileColumn { profile.width = Double(max(shell.infoShownWidth, shell.infoWidth == 0 ? 380 : 0)) }
        shell.compactTop = chatList.list == .archive ? 50 : 0
    }

    var listWidth: CGFloat = 0
    func listSized() {
        guard shell.listWidth != listWidth || chatList.width != Double(listWidth) else { return }
        listWidth = shell.listWidth
        chatList.width = Double(listWidth)
        chatList.setNeedsUpdate()
    }
    let sized = shell.onListSize
    shell.onListSize = { size in sized?(size); listSized(); paneChanged() }
    app.after(0) { listSized() } // it may have its size already
    let chatSized = shell.onChatSize
    shell.onChatSize = { size in chatSized?(size); paneChanged() }
    let split = shell.onSplit
    shell.onSplit = { split?(); splitChanged() }
    app.onChatLayout { paneChanged() }
    let detailed = shell.onDetail
    shell.onDetail = { detailed?(); navigator.detailChanged(); paneChanged() }
    let listed = chatList.onList
    chatList.onList = { listed?(); paneChanged() }

    // The dimmed chat closes what lies over it.
    func closeCover() -> Bool {
        if shell.infoCoversChat { return navigator.back() }
        if shell.forumCoversChat, shell.showsForum { pane.onForumButton?(); return true }
        return false
    }
    shell.onShade = { _ = closeCover() }

    // MARK: Back to the list

    let back = pane.panels.onBack
    pane.panels.onBack = {
        if pane.panels.thread == nil, pane.panels.backToList { navigator.back() } else { back?() }
    }
    // After everyone else: a menu, a modal, a search or an edit takes Escape first. Then it goes back one page, the chat
    // itself last (MajorNavigationController.escapeKeyAction); Left does too where no text is being written, and
    // Ctrl+[ and Alt+Left everywhere (the Mac's Cmd+[).
    let key = app.window.onKey
    app.window.onKey = { event in
        if key?(event) == true { return true }
        let mods = event.modifierFlags.intersection([.control, .command, .option, .shift])
        guard event.type == .keyDown, !app.menu.isOpen, !app.modals.isOpen, shell.overlay == nil else { return false }
        if (mods == .control || mods == .command) && event.charactersIgnoringModifiers == "[" || mods == .option && event.keyCode == 123 {
            if shell.detail === settingsDetail, settingsDetail.handlesBack() { return true }
            return navigator.back()
        }
        if event.keyCode == 123, mods.isEmpty { return navigator.leftKey() }
        guard event.keyCode == 53, mods.isEmpty, shell.detail == nil else { return false }
        if navigator.endSearch() || closeCover() || panelHost?.closeColumn() == true { return true }
        return navigator.back()
    }

    // A tab opened by a link or a key: the list shows it.
    let openTab = app.openTab
    app.openTab = { tab in
        if tab != "chats" { widen() }
        if shell.state == .single { showList() }
        openTab(tab)
    }

    // A folder is chosen to be seen: the Chats tab, and in one column nothing over the list (navigateToChatListFilter).
    func folderShown() {
        if tabBar.selectedKey != "chats" { tabBar.select("chats") }
        if shell.state == .single, !shell.showsList { showList() }
    }
    let tabbed = folders.onSelect, picked = sidebar.onSelect
    folders.onSelect = { kind in tabbed?(kind); folderShown() }
    sidebar.onSelect = { kind in picked?(kind); folderShown() }

    // MARK: Kept for the next start

    if keepsWindowSize {
        var saving = false
        app.shell.onWindowSize = { _ in
            guard !saving else { return }
            saving = true
            // Not each step of a drag, and not the full screen's size.
            app.after(1) {
                saving = false
                guard !FullScreen.fillsScreen else { return }
                let size = FullScreen.restorableSize ?? app.window.contentSize
                settings.set("window.width", Double(size.width))
                settings.set("window.height", Double(size.height))
            }
        }
    }
    listWidth = shell.listWidth
    splitChanged()
}

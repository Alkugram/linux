import AlkuCore
import AlkuLoom
import Foundation
import LoomUI
import TDClient

private(set) var roomHost: RoomHost?

/// Rooms (QuickReplies) in the chat's own pane: a quick reply's messages and the text of a link to chat are written like
/// any chat, with the way back to the page that opened them.
@MainActor
final class RoomHost {
    let app: AppContext
    let library: BusinessLibrary
    /// The shown room.
    private(set) var room: Int64?
    /// Whether the settings page waits under it.
    private var returns = false
    private var pane: ChatPaneLibrary { app.pane }
    /// The text of the open link, as the server has it.
    private var written = FormattedText()

    init(_ app: AppContext, _ library: BusinessLibrary) {
        self.app = app
        self.library = library
        roomHost = self
        library.openRoom = { [weak self] in self?.open($0) }
        let back = app.pane.panels.onBack
        app.pane.panels.onBack = { [weak self] in if self?.room != nil { self?.back() } else { back?() } }
        let more = app.pane.onMore
        app.pane.onMore = { [weak self] in if self?.room != nil { self?.menu() } else { more?() } }
        library.onLinkSaved = { [weak self] link, failed in
            guard let self, case .link(link, _)? = self.pane.room else { return }
            if let failed { if self.pane.field.content.isEmpty { self.pane.field.set(failed) } } else { self.leave() }
        }
        let switched = app.pane.onSwitch
        app.pane.onSwitch = { [weak self] chat in
            switched?(chat)
            MainActor.assumeIsolated { self?.switched(chat) }
        }
        let changed = app.account.replies.onChange
        app.account.replies.onChange = { [weak self] in
            changed?()
            MainActor.assumeIsolated { self?.update() }
        }
        app.onKey { [weak self] event in
            guard event.keyCode == 53 else { return false }
            return MainActor.assumeIsolated {
                guard let self, self.room != nil, !self.app.menu.isOpen, !self.app.shell.chatIsCovered, self.app.shell.overlay == nil, self.pane.editing == nil, self.pane.replyTo == nil,
                      botSuggestions?.context.isShown != true else { return false }
                self.back()
                return true
            }
        }
        // More messages change what can be written (the limit).
        app.onChatLayout { [weak self] in MainActor.assumeIsolated { self?.title() } }
    }

    func open(_ chat: Int64) {
        let fromPage = app.shell.detail === settingsDetail
        app.account.replies.enter(chat)
        returns = fromPage
        if fromPage { app.shell.detail = nil }
        room = chat
        // The page that opened it may stand in the profile's column, and a room has no profile.
        if profile.isOpen { profile.close() }
        app.openChat(chat)
        title()
        if case let .link(link, _)? = pane.room {
            written = library.link(link)?.text ?? FormattedText()
            pane.field.set(written)
        }
        if pane.canWrite { pane.field.focus() }
        LoomTransaction.flush()
    }

    private func title() {
        guard let room, pane.chatId == room, let words = pane.roomTitle, pane.panels.thread?.title != words.title || pane.panels.thread?.status != words.status else { return }
        pane.setThread(words)
    }

    private func update() {
        guard let room, pane.chatId == room else { return }
        title()
        pane.publishComposer()
        LoomTransaction.flush()
    }

    /// The back button: asks first when an empty reply would be lost, as on the Mac.
    func back() {
        guard let room else { return }
        if case .link? = pane.room {
            guard pane.field.content.readingMarkdown.trimmed != written else { leave(); return }
            let text = app.strings("Chat.Alert.Unsaved", fallback: "You have unsaved changes.\nReset?"), ok = app.strings("Chat.Alert.Unsaved.Reset", fallback: "Reset")
            Task { @MainActor [weak self, modals = app.modals] in
                guard await modals.confirm(text: text, ok: ok), self?.room == room else { return }
                self?.leave()
            }
            return
        }
        guard let question = pane.roomQuestion else { leave(); return }
        let ok = app.strings("QuickReply.ChatRemoveGeneric.DeleteAction", fallback: "Delete")
        Task { @MainActor [weak self, modals = app.modals] in
            guard await modals.confirm(title: question.title, text: question.text, ok: ok, destructive: true), self?.room == room else { return }
            self?.leave()
        }
    }

    private func leave() {
        guard let room, pane.chatId == room else { return }
        let back = returns
        var owner: Int64?
        if case .welcome(let chat)? = pane.room { owner = chat }
        returns = false
        closeChat(room)
        if back, !settingsDetail.stack.isEmpty { app.shell.detail = settingsDetail }
        // Back to the group's Edit page, where the room was opened.
        if let owner {
            app.openChat(owner)
            app.openProfile(owner)
            adminHost?.edit(owner)
        }
        LoomTransaction.flush()
    }

    /// The pane shows something else: the room's chat goes.
    private func switched(_ chat: Int64?) {
        guard let old = room, chat != old else { return }
        room = nil
        app.account.replies.leave(old)
        if returns {
            returns = false
            settingsDetail.clear()
        }
    }

    private func menu() {
        guard let target = pane.room else { return }
        switch target {
        case .tag: break
        case .welcome(let owner):
            guard !app.account.replies.welcome(owner).isEmpty else { return }
            app.showMenu([MenuItem("off", "AlkuGram.Welcome.TurnOff", "Turn Off", destructive: true, icon: "menu_delete")], at: corner) { [weak self, app] _ in
                Task { @MainActor in
                    guard await app.modals.confirm(title: app.strings("WelcomeMessage.Disable.Title", fallback: "Turn Off Welcome Messages?"),
                                                   text: app.strings("WelcomeMessage.Disable.Text", fallback: "Turning this off will delete all configured welcome messages."),
                                                   ok: app.strings("AlkuGram.Welcome.TurnOff", fallback: "Turn Off"), destructive: true), self?.pane.room == .welcome(owner) else { return }
                    do { try await app.account.client.request(TDObject("deleteAllChatWelcomeMessages", ["chat_id": owner])) } catch { app.modals.toast(peerError(error, app.strings)) }
                }
            }
        case .shortcut(let name):
            // `customChatContents` of ChatController+Menus.swift.
            var items: [MenuItem] = []
            if QuickReplies.Kind(name: name) == .reply, app.account.replies.shortcut(named: name) != nil {
                items += [MenuItem("name", "Business.QuickReply.EditName", "Edit Name", icon: "menu_edit"), .separator]
            }
            items.append(MenuItem("edit", "Chat.Context.Edit1", "Edit", icon: "menu_edit"))
            app.showMenu(items, at: corner) { [library] item in
                if item == "name" { library.askName(name) } else if let room = self.room { chatMenu.onSelect?(room) }
            }
        case .link(let link, _):
            app.showMenu([MenuItem("name", "Chat.Context.BusinessLink.EditName", "Edit Link Name", icon: "menu_edit")], at: corner) { [library] _ in library.rename(link: link) }
        }
    }
    private var corner: CGPoint { CGPoint(x: app.shell.chatFrame.maxX - 200, y: 60) }
}

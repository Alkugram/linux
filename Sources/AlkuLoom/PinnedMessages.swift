import AlkuCore
import Foundation
import TDClient

/// The open chat's pinned messages: which of them the header shows (the last one above the top of the screen, and the
/// one before it after a click), the list with "Unpin all", and hiding them where the user may not unpin
/// (ChatController+PinnedAndInitialData.swift, +PinnedActions.swift).
public final class PinnedMessages {
    let account: Account
    let history: ChatHistoryLibrary
    let pane: ChatPaneLibrary
    let settings: LocalSettings
    let strings: Strings
    public private(set) var chatId: Int64?
    /// Oldest first.
    public private(set) var messages: [TDObject] = []
    /// The message clicked last: the header shows one above it until it is off the screen (`tempPinnedMaxId`).
    var clicked: Int64?
    /// The history's messages on screen, oldest first.
    public var visible: () -> [Int64] = { [] }
    public var reveal: (Int64) -> Void = { _ in }
    public var ask: (_ title: String, _ text: String, _ ok: String, _ then: @escaping () -> Void) -> Void = { _, _, _, _ in }
    public var onClose: ((Int64) -> Void)?
    private var generation = 0
    private var thumbnail: String?
    private var focusedAt = Date.distantPast

    public init(account: Account, history: ChatHistoryLibrary, pane: ChatPaneLibrary, strings: Strings, settings: LocalSettings = .shared) {
        (self.account, self.history, self.pane, self.strings, self.settings) = (account, history, pane, strings, settings)
        pane.panels.thumbnail = { [weak history] message in history?.replyImage(HistoryMessage(message), anyFile: true) }
    }

    /// The history was drawn anew: the bar's picture may have arrived with it.
    public func published() {
        let name = pane.panels.pinned.flatMap { pane.panels.thumbnail?($0) }
        guard name != thumbnail else { return }
        thumbnail = name
        pane.update()
    }

    public var isListOpen: Bool { pane.panels.pinnedList != nil }

    // MARK: Loading

    public func load(_ chat: Int64?) {
        generation += 1
        chatId = chat
        clicked = nil
        messages = []
        pane.panels.pinnedList = nil
        reload()
    }

    /// Asks for up to 100 pinned messages (a read), as the Mac's pinned history view.
    public func reload() {
        guard let chat = chatId else { return }
        generation += 1
        let turn = generation
        Task { @MainActor [weak self] in
            guard let self, let result = try? await self.account.client.request(TDObject("searchChatMessages", [
                "chat_id": chat, "topic_id": NSNull(), "query": "", "sender_id": NSNull(), "from_message_id": 0, "offset": 0, "limit": 100,
                "filter": ["@type": "searchMessagesFilterPinned"],
            ])), result.type == "foundChatMessages", turn == self.generation else { return }
            self.set(result.objects("messages"))
        }
    }

    func set(_ found: [TDObject]) {
        messages = found.filter { $0.int("id") != nil }.sorted { $0.int("id")! < $1.int("id")! }
        if isListOpen {
            if messages.isEmpty { closeList() } else { showList(focus: nil) }
        }
        publish()
    }

    // MARK: The header

    /// The place of the message to show among `ids` (oldest first): the last one at or above the top of the screen, or
    /// after a click the one before the clicked, not dismissed; the newest when there is none.
    static func shown(_ ids: [Int64], top: Int64?, clicked: Int64?, dismissed: Set<Int64>) -> Int? {
        guard !ids.isEmpty else { return nil }
        var found: Int?
        for (i, id) in ids.enumerated() {
            guard !dismissed.contains(id) else { continue }
            if let clicked { if id >= clicked { continue } } else { guard let top, id <= top else { continue } }
            found = i
        }
        return found ?? ids.count - 1
    }

    var dismissed: Set<Int64> {
        get { Set((settings.lists("pinned.dismissed")[chatId.map(String.init) ?? ""] ?? []).compactMap(Int64.init)) }
        set {
            guard let chatId else { return }
            var all = settings.lists("pinned.dismissed")
            all[String(chatId)] = newValue.map(String.init).sorted()
            settings.set("pinned.dismissed", all)
        }
    }

    /// The header's pinned message again: the history scrolled, or the messages changed.
    public func publish() {
        guard chatId != nil, chatId == pane.chatId, !isListOpen else { return }
        let ids = messages.map { $0.int("id")! }
        let hidden = dismissed
        guard let at = Self.shown(ids, top: visible().min(), clicked: clicked, dismissed: hidden), !hidden.contains(ids[at]) else {
            show(nil, count: 0, index: 0)
            return
        }
        show(messages[at], count: ids.count, index: ids.count - 1 - at)
    }

    private func show(_ message: TDObject?, count: Int, index: Int) {
        let panels = pane.panels
        guard panels.pinned?.int("id") != message?.int("id") || panels.pinnedCount != count || panels.pinnedIndex != index
                || panels.pinned?.json() != message?.json() else { return }
        let layout = (panels.pinned == nil) != (message == nil)
        // Another message slides in from where it lies in the chat, the old one goes the other way (ChatPinnedLoomLibrary.swift:458).
        if let old = panels.pinned, let from = old.int("id"), let to = message?.int("id"), from != to, Motion.allowed {
            let leaving = ChatHeaderPanels.LeavingPin(message: old, header: pane.pinnedHeader(panels.pinnedCount, panels.pinnedIndex), up: to > from)
            panels.pinnedLeaving = leaving
            Motion.after(0.2) { [weak self] in
                guard let panels = self?.pane.panels, panels.pinnedLeaving === leaving else { return }
                panels.pinnedLeaving = nil
                self?.pane.update()
            }
        } else if message == nil {
            panels.pinnedLeaving = nil
        }
        (panels.pinned, panels.pinnedCount, panels.pinnedIndex) = (message, count, index)
        pane.update()
        if layout { pane.onLayout?() }
    }

    public func scrolled() {
        guard let clicked, Date().timeIntervalSince(focusedAt) > 0.8, !visible().contains(clicked) else { publish(); return }
        self.clicked = nil
        publish()
    }

    /// A click on the panel: goes to the message, and shows the one before it.
    public func open() {
        guard let id = pane.panels.pinned?.int("id") else { return }
        focusedAt = Date()
        reveal(id)
        clicked = id
        publish()
    }

    /// The panel's icon: the list, or with one message Unpin / Hide.
    public func icon() { pane.panels.pinnedCount > 1 ? showList(focus: pane.panels.pinned?.int("id")) : hide() }

    /// "Hide pinned message": unpins it for everyone after a question where the user may, else hides it here.
    public func hide() {
        guard let chat = chatId, let id = pane.panels.pinned?.int("id") else { return }
        guard canPin else { dismissed.insert(id); clicked = nil; publish(); return }
        ask(strings("Chat.Confirm.Unpin.Header", fallback: "Unpin message"), strings("Chat.Confirm.Unpin", fallback: "Would you like to unpin this message?"),
            strings("Chat.Confirm.Unpin.OK", fallback: "Unpin")) { [weak self] in self?.account.unpinMessage(chat, id) }
    }

    /// Whether the user may pin in the open chat: private chats, the creator, admins with the right, and members where
    /// the group lets them.
    public var canPin: Bool {
        guard let chatId, let chat = account.store.chats[chatId] else { return false }
        let type = chat.raw.object("type")
        let status: TDObject?
        switch type?.type {
        case "chatTypePrivate", "chatTypeSecret": return true
        case "chatTypeSupergroup": status = account.store.supergroups[type?.int("supergroup_id") ?? 0]?.object("status")
        case "chatTypeBasicGroup": status = account.store.basicGroups[type?.int("basic_group_id") ?? 0]?.object("status")
        default: return false
        }
        let isChannel = type?.bool("is_channel") == true
        switch status?.type {
        case "chatMemberStatusCreator": return true
        case "chatMemberStatusAdministrator":
            let rights = status?.object("rights")
            return isChannel ? rights?.bool("can_edit_messages") == true : rights?.bool("can_pin_messages") == true
        case "chatMemberStatusRestricted": return !isChannel && status?.object("permissions")?.bool("can_pin_messages") == true
        case "chatMemberStatusLeft", "chatMemberStatusBanned": return false
        default: return !isChannel && chat.raw.object("permissions")?.bool("can_pin_messages") == true
        }
    }

    // MARK: The list

    /// The pinned messages alone in the history, "N pinned messages" in the header and "Unpin all" below.
    public func showList(focus: Int64?) {
        guard let chat = chatId, !messages.isEmpty else { return }
        account.history.insert(messages)
        let count = messages.count
        history.showThread(HistoryThread(channelId: chat, postId: focus ?? 0, chatId: chat, threadId: 0, rootIds: [],
                                         ids: Set(messages.compactMap { $0.int("id") }), replyCount: count))
        pane.panels.pinnedList = canPin ? strings.plural("Chat.Pinned.UnpinAll", count) : strings("Chat.Pinned.DontShow", fallback: "Don't show pinned messages")
        pane.setThread((strings.plural("Chat.Title.PinnedMessages", count), ""))
        pane.publishComposer()
        if let focus { reveal(focus) }
    }

    public func closeList() {
        guard let chat = chatId, isListOpen else { return }
        pane.panels.pinnedList = nil
        history.show(chat)
        pane.setThread(nil)
        pane.publishComposer()
        publish()
        onClose?(chat)
    }

    /// The list's button: unpins all after a question, or hides them all here.
    public func unpinAll() {
        guard let chat = chatId, isListOpen else { return }
        guard canPin else {
            dismissed.formUnion(messages.compactMap { $0.int("id") })
            closeList()
            return
        }
        ask("", strings.plural("Chat.UnpinAllMessagesConfirmation", messages.count), strings("Chat.Confirm.Unpin.OK", fallback: "Unpin")) { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                guard (try? await self.account.client.request(TDObject("unpinAllChatMessages", ["chat_id": chat])))?.type == "ok", self.chatId == chat else { return }
                self.set([])
            }
        }
    }
}

extension LocalSettings {
    func lists(_ key: String) -> [String: [String]] { (value(key) as? [String: Any] ?? [:]).compactMapValues { $0 as? [String] } }
}

import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The open chat's menus: a message's context menu (right click on a row of chat.history.list.drawn.loom, which
/// emits `drawnRow(key, "menu", 0)`) and the header's chat menu (⋯), both drawn by `MenuOverlay`.
/// The items and the quick reactions over a message's menu come from TDLib (getMessageProperties,
/// getMessageAvailableReactions: reads). Reply, Copy Text, Copy Message Link and the character count work; a reaction
/// clicked in the strip is sent with addMessageReaction (the only item here that changes anything on the server); the
/// Mac's other items are listed and logged.
public final class ChatActions {
    let account: Account
    let strings: Strings
    let pane: ChatPaneLibrary
    let history: ChatHistoryLibrary
    public let menu: MenuOverlay
    /// Puts text on the clipboard.
    public var copy: (String) -> Void = { _ in }
    /// Where the items that do nothing yet are reported.
    public var log: (String) -> Void = { FileHandle.standardError.write(Data("alkugram: \($0)\n".utf8)) }
    /// Tells the user what an action came to (a toast).
    public var say: (String) -> Void = { _ in }
    /// Whether Copy Message Link may ask TDLib (off in demo mode).
    public var loadsFromServer = true
    /// The confirmations and report pages (alkugram.chat.modal.loom) and the forward picker (alkugram.chat.share.loom).
    public let modal = ChatModal()
    public let share: ChatShare
    /// The selected messages in the history's order while selecting (the Mac's selectionState), nil otherwise.
    public internal(set) var selected: [Int64]?
    var dragged: (base: [Int64], takes: Bool) = ([], true)
    var selectionAnchor: Int64?
    /// Called when selecting starts, ends or the selection changes.
    public var onSelection: (() -> Void)?
    /// An administrator deletes what others wrote in a group: true when a window of its own takes it from here.
    public var onModerate: ((_ messages: [HistoryMessage], _ delete: @escaping () -> Void) -> Bool)?
    /// AlkuGram's Edit History: shows every stored version of the message.
    public var onEditHistory: ((HistoryMessage) -> Void)?
    /// Demo mode forgot these messages (a real account hears it from TDLib).
    public var onDemoDelete: ((Int64, [Int64]) -> Void)?
    /// Prints what an action would send in demo mode (stdout, for the checks).
    public var announce: (String) -> Void = { print("alkugram: \($0)") }

    public init(account: Account, strings: Strings, pane: ChatPaneLibrary, history: ChatHistoryLibrary, menu: MenuOverlay) {
        self.account = account
        self.strings = strings
        self.pane = pane
        self.history = history
        self.menu = menu
        share = ChatShare(account: account, avatars: pane.avatars, strings: strings, pane: pane)
    }

    /// The strip's expand button: the host opens the full picker (ReactionPicker) with these reactions; it answers with
    /// the one picked and whether to send it large.
    public var onMoreReactions: ((MessageReactions, @escaping (String, Bool) -> Void) -> Void)?

    func title(_ item: MenuItem) -> String {
        if let title = extras?.title(item) { return title }
        if item.id == "history" { return alkuL("История правок", "Edit History") }
        return item.key.isEmpty ? item.fallback : strings(item.key, fallback: item.fallback)
    }

    var russian: Bool { strings.language.hasPrefix("ru") }

    // MARK: - Message menu

    struct ChatKind {
        var isPrivate: Bool
        var isSupergroup: Bool
        var canPin: Bool
        var canDeleteOthers: Bool
    }

    func kind(_ chat: ChatSummary) -> ChatKind {
        let type = chat.raw.object("type")?.type ?? ""
        let isPrivate = type == "chatTypePrivate" || type == "chatTypeSecret"
        let permissions = chat.raw.object("permissions")
        return ChatKind(isPrivate: isPrivate, isSupergroup: type == "chatTypeSupergroup",
                        canPin: isPrivate || (permissions?.fields["can_pin_messages"] as? Bool ?? false),
                        canDeleteOthers: isPrivate || account.chatRights(chat.id)?.has("deleteMessages") == true)
    }

    func editedAt(_ message: HistoryMessage) -> String? {
        guard message.editDate > 0 else { return nil }
        return strings("Chat.Context.EditedAt", fallback: "edited %@").replacingFirst("%@", with: TimeFormat.relative(message.editDate, today: strings("Time.TodayAt", fallback: "today at %@"),
                                                                                                                                locale: TimeFormat.locale(language: strings.language)))
    }

    /// Translate, Copy Media, readers, stickers and the rest (MessageMenuExtras.swift).
    public var extras: MessageMenuExtras?

    /// The items for a message of the open chat, with permissions guessed from the chat (no server).
    public func items(for message: HistoryMessage, extras: MessageExtras = MessageExtras()) -> [MenuItem] {
        guard let chat = account.store.chats[message.chatId] else { return [] }
        let k = kind(chat)
        let permissions = MessagePermissions.guess(message, canSend: pane.canSend(chat), isPrivate: k.isPrivate, canPin: k.canPin,
                                                   canLink: k.isSupergroup, canDeleteOthers: k.canDeleteOthers)
        return MessageMenu.items(for: message, permissions: permissions, editedAt: editedAt(message), quotes: canQuote?(message) == true, extras: extras).filter { $0.id != "history" || showsEditHistory(message) }
    }

    private func showsEditHistory(_ message: HistoryMessage) -> Bool { AlkuGramSwitch.showEditHistory.isOn && (AlkuGramSwitch.trackBotMessages.isOn || !account.isBotMessage(message)) }

    /// The items and reactions as TDLib gives them: getMessageProperties, getMessage (is_pinned) and
    /// getMessageAvailableReactions, all reads. Falls back to the guessed items when a request fails.
    @MainActor func serverMenu(for message: HistoryMessage) async -> (items: [MenuItem], reactions: MessageReactions) {
        guard let chat = account.store.chats[message.chatId] else { return ([], MessageReactions()) }
        let k = kind(chat)
        let ids: [String: Any] = ["chat_id": message.chatId, "message_id": message.id]
        var items = self.items(for: message)
        let full = try? await account.client.request(TDObject("getMessage", ids))
        if let properties = try? await account.client.request(TDObject("getMessageProperties", ids)) {
            var permissions = MessagePermissions(properties: properties.fields, message: message, isPrivate: k.isPrivate,
                                                 isPinned: full?.bool("is_pinned") ?? false)
            if chat.raw.bool("has_protected_content") { permissions.isProtected = true }
            if permissions.isProtected { permissions.unprotect(message, isSecret: isSecret(message.chatId)) }
            let more = await extras?.load(message, properties: properties, full: full, protected: permissions.isProtected)
            items = MessageMenu.items(for: message, permissions: permissions, editedAt: editedAt(message), quotes: canQuote?(message) == true && !isSecret(message.chatId), extras: more ?? MessageExtras()).filter { $0.id != "history" || showsEditHistory(message) }
        }
        return (items, message.isService ? MessageReactions() : await serverReactions(for: message, chat: chat, interaction: full?.object("interaction_info")))
    }

    /// The available reactions (getMessageAvailableReactions); all of them may be sent, as the Mac's `accessToAll`, outside
    /// channels and where the chat allows every reaction.
    @MainActor func serverReactions(for message: HistoryMessage, chat: ChatSummary, interaction: TDObject?) async -> MessageReactions {
        guard let available = try? await account.client.request(TDObject("getMessageAvailableReactions",
                                                                        ["chat_id": message.chatId, "message_id": message.id, "row_size": 8])) else { return MessageReactions() }
        let isChannel = chat.raw.object("type")?.bool("is_channel") ?? false
        let limited = chat.raw.object("available_reactions")?.type == "chatAvailableReactionsSome"
        return MessageReactions(available, chosen: MessageReactions.chosen(interaction), accessToAll: !isChannel && !limited)
    }

    /// Opens a message's menu for the history row `row` at `point` (window coordinates); `local`: the point in the row,
    /// which picks a picture of an album.
    @discardableResult
    public func openMessageMenu(row: Int, at point: CGPoint, local: CGPoint? = nil, in bounds: CGSize) -> Bool {
        guard let id = local.flatMap({ history.message(row: row, at: $0) }) ?? history.messageId(forRow: row) else { return false }
        return openMessageMenu(message: id, at: point, in: bounds)
    }

    /// The menu of a scheduled message (ChatState+Host.swift).
    public var onScheduledMenu: ((Int64, CGPoint) -> Void)?
    /// Whether a part of this message is selected and may be quoted (TextSelection+Host.swift).
    public var canQuote: ((HistoryMessage) -> Bool)?
    /// Quote: replies with the selected part, here or in another chat (Accessory+Host.swift).
    public var onQuote: ((_ message: HistoryMessage, _ elsewhere: Bool) -> Void)?
    public var onReplyElsewhere: ((HistoryMessage) -> Void)?
    func isSecret(_ chat: Int64) -> Bool { account.store.chats[chat]?.type == "chatTypeSecret" }
    /// Save As… (HistoryFiles.save).
    public var onSave: ((HistoryMessage) -> Void)?
    /// "addOption" of a poll and "addTasks" of a checklist (Attach+Host.swift).
    public var onAdd: ((HistoryMessage) -> Void)?
    /// "poll.retract" and "poll.stop" (HistoryPolls).
    public var onPoll: ((_ item: String, _ message: HistoryMessage) -> Void)?

    /// Called once a message's menu is open, with its item ids (the command line prints them).
    public var onMessageMenu: (([MenuItem]) -> Void)?

    @discardableResult
    public func openMessageMenu(message id: Int64, at point: CGPoint, in bounds: CGSize) -> Bool {
        if history.thread?.scheduled == true { onScheduledMenu?(id, point); return onScheduledMenu != nil }
        guard let chatId = history.chatId, let message = account.history.messages(chatId).first(where: { $0.id == id }) else { return false }
        guard loadsFromServer || TDRooms.contains(chatId) else {
            guard let extras else { return openDemoMenu(items(for: message), message, at: point, in: bounds) }
            Task { @MainActor [weak self] in
                let more = await extras.load(message, properties: nil, full: nil, protected: false)
                guard let self, self.history.chatId == chatId else { return }
                _ = self.openDemoMenu(self.items(for: message, extras: more), message, at: point, in: bounds)
                LoomTransaction.flush()
            }
            return true
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let (items, reactions) = await self.serverMenu(for: message)
            guard !items.isEmpty, self.history.chatId == chatId else { return }
            self.show(items, reactions: reactions, message: message, at: point, in: bounds)
        }
        return true
    }

    private func openDemoMenu(_ items: [MenuItem], _ message: HistoryMessage, at point: CGPoint, in bounds: CGSize) -> Bool {
        guard !items.isEmpty else { return false }
        var reactions = message.isService ? MessageReactions() : MessageReactions.demo
        if !message.isService {
            reactions.allowsCustom = true
            reactions.rest.insert(MessageReactions.customPrefix + String(DemoStickers.star), at: 0)
        }
        let mine = Set(message.reactions.filter(\.chosen).map { MessageReactions.display($0.emoji) })
        reactions.chosen = Set(reactions.all.filter { mine.contains(MessageReactions.display($0)) })
        show(items, reactions: reactions, message: message, at: point, in: bounds)
        return true
    }

    /// Called with a message's reactions just before its menu opens (the host reads the custom emoji's pictures).
    public var onReactions: ((MessageReactions) -> Void)?

    /// Items other features add to a message's menu, and what picking one does (true: it was theirs).
    public var moreItems: ((HistoryMessage, [MenuItem]) -> [MenuItem])?
    public var pickMore: ((String, HistoryMessage) -> Bool)?

    /// Adds to `moreItems` and `pickMore`, keeping what is there.
    public func addMenu(_ items: @escaping (HistoryMessage, [MenuItem]) -> [MenuItem], pick: @escaping (String, HistoryMessage) -> Bool) {
        let before = moreItems, picked = pickMore
        moreItems = { items($0, before?($0, $1) ?? $1) }
        pickMore = { pick($0, $1) || picked?($0, $1) == true }
    }

    func show(_ items: [MenuItem], reactions: MessageReactions, message: HistoryMessage, at point: CGPoint, in bounds: CGSize) {
        let items = moreItems?(message, items) ?? items
        onReactions?(reactions)
        // The strip leaves out what the user may not send (the Mac locks those in the picker).
        let premium = account.store.myId.flatMap { account.store.users[$0]?.isPremium } ?? false
        let offered = premium ? reactions.all : reactions.all.filter { !reactions.premium.contains($0) }
        let react: (String, Bool) -> Void = { [weak self] key, big in self?.react(key, big: big, chosen: reactions.chosen.contains(key), message: message) }
        menu.open(items, at: point, in: bounds, title: title, submenu: { [weak self] in self?.submenu($0, message) }, reactions: offered, chosen: reactions.chosen, react: { react($0, false) },
                  moreReactions: reactions.showsMore ? { [weak self] in self?.onMoreReactions?(reactions, react) } : nil) { [weak self] picked in
            self?.pick(picked, message: message, at: point, in: bounds)
        }
        onMessageMenu?(items)
    }

    /// Sets (or, when it is already the user's, removes) a reaction (`big`: with the large animation): addMessageReaction /
    /// removeMessageReaction, as the Mac's strip and picker do. In demo mode DemoServer answers.
    public func react(_ key: String, big: Bool, chosen: Bool, message: HistoryMessage) {
        if key == MessageReactions.paid { onPaidReaction?(message); return }
        if !chosen { onReact?(key, big, message) }
        let type = MessageReactions.type(key)
        let request = chosen
            ? TDObject("removeMessageReaction", ["chat_id": message.chatId, "message_id": message.id, "reaction_type": type])
            : TDObject("addMessageReaction", ["chat_id": message.chatId, "message_id": message.id, "reaction_type": type,
                                              "is_big": big, "update_recent_reactions": true])
        account.client.send(request) { [weak self] result in
            if result.type == "error" { self?.log("reaction \(key): \(result.string("message") ?? "failed")"); self?.account.client.tell(result) }
        }
    }

    /// A click on a reaction chip of the history row `row` (`id`: "r<index>:<emoji>"): puts the same reaction or takes the
    /// user's own back. The paid star reaction spends Stars: its click opens its page (StarReactions).
    public func tapReaction(row: Int, id: String) {
        guard selected == nil, let index = id.dropFirst().split(separator: ":").first.flatMap({ Int($0) }),
              let chatId = history.chatId, let own = history.messageId(forRow: row) else { return }
        let ids = Set(history.albums[own] ?? [own])
        guard let message = account.history.messages(chatId).first(where: { ids.contains($0.id) && !$0.reactions.isEmpty }),
              message.reactions.indices.contains(index), message.deletedAt == nil else { return }
        let reaction = message.reactions[index]
        guard let key = reaction.key else { onPaidReaction?(message); return }
        if pickReaction?(key, message) == true { return }
        react(key, big: false, chosen: reaction.chosen, message: message)
    }
    /// The user puts a reaction (ReactionLanding).
    public var onReact: ((_ key: String, _ big: Bool, HistoryMessage) -> Void)?
    /// The star reaction was picked (Payments+Host.swift).
    public var onPaidReaction: ((HistoryMessage) -> Void)?
    /// Takes a click on a chip (a tag of Saved Messages has a menu); true: done.
    public var pickReaction: ((String, HistoryMessage) -> Bool)?

    func pick(_ item: String, message: HistoryMessage, at point: CGPoint, in bounds: CGSize) {
        if pickMore?(item, message) == true { return }
        switch item {
        case "reply":
            pane.setReply(message.id)
        case "quote", "quoteElsewhere":
            onQuote?(message, item == "quoteElsewhere")
        case "replyElsewhere":
            onReplyElsewhere?(message)
        case "copy":
            copy(HiddenMessages.shared?.reveal(message.text)?.hidden ?? MessageMenu.copyText(message))
        case "link":
            guard loadsFromServer else { log("Copy Message Link: no server in demo mode"); return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let result = try await self.account.client.request(TDObject("getMessageLink", ["chat_id": message.chatId, "message_id": message.id]))
                    guard let link = result.string("link") else { return }
                    self.copy(link)
                    self.say(self.strings("Share.Link.Copied", fallback: "Copied to Clipboard"))
                } catch {
                    self.log("Copy Message Link: \(error)")
                    self.account.client.tell(error)
                }
            }
        case "save":
            onSave?(message)
        case "poll.retract", "poll.stop":
            onPoll?(item, message)
        case "addOption", "addTasks":
            onAdd?(message)
        case "history":
            onEditHistory?(message)
        case "edit", "pin", "unpin", "forward", "select", "report", "delete":
            perform(item, message: message)
        case "count":
            // The Mac's plugin shows a toast; here the count shows in a small menu at the same place.
            let text = MessageMenu.characterCountText(message)
            print("alkugram: \(text)")
            menu.open([MenuItem("countResult", "", text, kind: .info, icon: "menu_apps")], at: point, in: bounds, title: title) { _ in }
        default:
            if extras?.pick(item, message, at: point, in: bounds, menu: menu) == true { return }
            NotHere.tell("message menu \(item) for message \(message.id)")
        }
    }

    // MARK: - Chat menu

    /// Opens the chat menu with its top-right corner at `point` (under the header's ⋯ button).
    public func openChatMenu(at point: CGPoint, in bounds: CGSize) {
        guard let chatId = pane.chatId, let chat = account.store.chats[chatId] else { return }
        let type = chat.raw.object("type")
        let isPrivate = type?.type == "chatTypePrivate" || type?.type == "chatTypeSecret"
        let isChannel = type?.bool("is_channel") ?? false
        let items = MessageMenu.chatItems(muted: chat.muted, isPrivate: isPrivate, isChannel: isChannel, isGroup: !isPrivate && !isChannel)
        menu.open(items, at: point, alignRight: true, in: bounds, title: title) { [weak self] picked in
            guard let self else { return }
            switch picked {
            case "info": self.pane.showInfo(true)
            default: NotHere.tell("chat menu \(picked)")
            }
        }
    }
}

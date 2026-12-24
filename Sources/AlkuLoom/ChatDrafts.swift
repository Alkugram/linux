import AlkuCore
import Foundation
import TDClient

/// One draft per chat, as Telegram for macOS keeps them (ChatInterfaceInteraction.saveState): the composer's text and
/// reply are saved when the chat is left, and ten seconds after the last change while typing; the next chat's own
/// draft takes their place in the same step, so a text can never be sent to a chat it was not written for. A draft
/// changed on another device shows in the open chat while its composer is untouched. A topic (a forum's, a post's
/// comments, a reply thread) has a draft of its own.
public final class ChatDrafts {
    let account: Account
    unowned let pane: ChatPaneLibrary
    /// The composer's text; `readContent` and `writeContent` also carry its formatting (`pane.field`).
    public var readText: () -> String = { "" }
    public var writeText: (String) -> Void = { _ in }
    public lazy var readContent: () -> FormattedText = { [unowned self] in FormattedText(self.readText()) }
    public lazy var writeContent: (FormattedText) -> Void = { [unowned self] in self.writeText($0.text) }
    /// The Mac's delay before a changed text is saved.
    public var delay: TimeInterval = 10

    /// The chat whose draft is in the composer, and that draft as last loaded or saved.
    public private(set) var chatId: Int64?
    public private(set) var topic: SendOptions.Topic?
    /// The topics' drafts, by chat and topic: what the server said when they were opened, and what was typed since.
    private var topicDrafts: [String: ChatDraft] = [:]
    private var synced = ChatDraft()
    /// The draft put aside while a message is edited in the composer.
    private var beforeEdit: FormattedText?
    /// Drafts sent to TDLib whose updateChatDraftMessage has not come back yet, by chat.
    private var echoes: [Int64: [ChatDraft]] = [:]
    private var timer: Timer?

    public init(account: Account, pane: ChatPaneLibrary) {
        self.account = account
        self.pane = pane
    }

    /// The draft as the composer has it now (while editing: the one put aside).
    private var current: ChatDraft {
        ChatDraft(beforeEdit ?? readContent(), reply: pane.editing == nil ? pane.reply : synced.reply)
    }

    /// The open chat is about to change: saves its draft. `pane` still has the old chat's reply and edit.
    public func willLeave() { save() }

    private static func key(_ chat: Int64, _ topic: SendOptions.Topic) -> String { "\(chat) \(topic)" }

    /// The server's draft of a topic (its info was loaded or changed). The open topic takes it while its composer is
    /// untouched; one saved here in the meantime comes back as its own echo.
    public func noteTopicDraft(_ chat: Int64, _ topic: SendOptions.Topic, _ draft: TDObject?) {
        let draft = ChatDraft(draft), key = Self.key(chat, topic)
        guard topicDrafts[key] ?? ChatDraft() != draft else { return }
        if chat == chatId, topic == self.topic {
            guard beforeEdit == nil, pane.editing == nil, current == synced else { return }
            synced = draft
            topicDrafts[key] = draft
            writeContent(draft.content)
            setReply(draft.reply)
        } else {
            topicDrafts[key] = draft
        }
    }

    public func topicDraft(_ chat: Int64, _ topic: SendOptions.Topic) -> ChatDraft? { topicDrafts[Self.key(chat, topic)] }

    /// `id` (or its `topic`) is open now: its draft replaces whatever the composer had.
    public func didOpen(_ id: Int64?, topic: SendOptions.Topic? = nil) {
        timer?.invalidate()
        timer = nil
        beforeEdit = nil
        chatId = id
        self.topic = topic
        if let id, let topic { synced = topicDrafts[Self.key(id, topic)] ?? ChatDraft() }
        else { synced = ChatDraft(id.flatMap { account.store.chats[$0]?.draft }) }
        writeContent(synced.content)
        setReply(synced.reply)
    }

    /// Shows a draft's reply; its message is fetched (a read) when the loaded history lacks it.
    private func setReply(_ given: SendOptions.Reply?) {
        guard given != pane.reply else { return }
        guard case let .message(reply, from, quote)? = given else { pane.setReply(nil); return }
        pane.setReply(reply, quote: quote, from: from)
        guard let chatId, pane.loadsFromServer, !account.history.messages(from ?? chatId).contains(where: { $0.id == reply }) else { return }
        account.client.send(TDObject("getMessage", ["chat_id": from ?? chatId, "message_id": reply])) { [weak self] result in
            guard let self, self.chatId == chatId, self.pane.replyTo == reply else { return }
            // The message was deleted: the draft stays, without its reply.
            guard result.type == "message" else { self.pane.setReply(nil); return }
            self.pane.replyFallback = HistoryMessage(result)
            self.pane.publishReply()
        }
    }

    /// The composer's text changed.
    public func textChanged() {
        guard chatId != nil, pane.editing == nil, beforeEdit == nil else { return }
        timer?.invalidate()
        timer = nil
        let now = current
        guard now != synced else { return }
        // An emptied (or just sent) text clears the draft at once.
        if now.isEmpty { save(); return }
        let timer = Timer.after(delay) { [weak self] _ in self?.save() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// A message's text goes into the composer to be edited (nil: editing ended); the draft waits meanwhile.
    public func editing(_ content: FormattedText?) {
        if let content {
            if beforeEdit == nil { beforeEdit = readContent() }
            writeContent(content)
        } else {
            let draft = beforeEdit ?? FormattedText()
            beforeEdit = nil
            writeContent(draft)
        }
    }

    /// The edited text was sent and the document emptied the field: the draft comes back.
    public func editSent() {
        guard let draft = beforeEdit else { return }
        beforeEdit = nil
        writeContent(draft)
    }

    public func save() {
        timer?.invalidate()
        timer = nil
        guard let chatId, let chat = account.store.chats[chatId] else { return }
        let draft = current
        guard draft != synced, !(draft.isEmpty && synced.isEmpty) else { return }
        synced = draft
        let td = draft.td()
        if let topic {
            topicDrafts[Self.key(chatId, topic)] = draft
            guard account.client.tellsOthers else { return }
            account.client.send(TDObject("setChatDraftMessage", ["chat_id": chatId, "topic_id": topic.td, "draft_message": td ?? NSNull()]))
            return
        }
        if draft.isEmpty, chat.hasForeignDraft { return }
        // The store changes first: the chat list and the next opening read it, also where nothing is sent.
        var local: [String: Any] = ["chat_id": chatId]
        if let td { local["draft_message"] = td }
        account.store.apply(TDObject("updateChatDraftMessage", local))
        account.onChange?("updateChatDraftMessage")
        // What is to be hidden does not lie on Telegram's servers as a draft either.
        guard account.client.tellsOthers, draft.content.isEmpty || !pane.hidesText(chatId) else { return }
        echoes[chatId, default: []].append(draft)
        account.client.send(TDObject("setChatDraftMessage", ["chat_id": chatId, "draft_message": td ?? NSNull()])) { [weak self] result in
            if result.type == "error" { self?.echoes[chatId] = nil }
        }
    }

    /// `updateChatDraftMessage` (from `onRawUpdate`): this client's own save coming back, or another device's draft.
    public func handle(_ update: TDObject) {
        guard update.type == "updateChatDraftMessage", let id = update.int("chat_id") else { return }
        let draft = ChatDraft(update.object("draft_message"))
        if let index = echoes[id]?.firstIndex(of: draft) {
            echoes[id]?.removeSubrange(0...index)
            return
        }
        guard id == chatId, topic == nil, beforeEdit == nil, pane.editing == nil else { return }
        // Only where the user has changed nothing since: their typing wins.
        guard current == synced, draft != synced else { return }
        synced = draft
        writeContent(draft.content)
        setReply(draft.reply)
    }
}

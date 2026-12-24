import AlkuCore
import Foundation
import TDClient

/// The one way out of the composer. Text, media from the preview, stickers, polls and the rest pass here, so the
/// reply, the topic and every other option hold for all of them, and one place can refuse a send (slow mode).
extension ChatPaneLibrary {
    /// One request: a message, or 2 to 10 as an album.
    public typealias Batch = [[String: Any]]

    public var textLimit: Int { account.option("message_text_length_max", 4096) }

    /// Sends (or saves, while editing) the field's text and empties the field. `change` adds what the send menu
    /// chose: silent, a schedule. A refused send keeps the text.
    @discardableResult
    public func submit(_ change: ((inout SendOptions) -> Void)? = nil) -> Bool {
        let content = field.content.readingMarkdown.trimmed
        guard let chatId = writeChatId else { return false }
        if let editing {
            // ChatInteraction.saveEditingMessage: the edited text goes to the message, the panel closes.
            guard saveEdit(chatId, editing, content) else { return false }
            setEdit(nil, keepDraft: true)
            field.clear()
            return true
        }
        guard !content.isEmpty else { return false }
        let written = LocalSettings.shared.bool("general.emojiReplacements") ? EmojiReplacements.apply(content) : content
        if place == .scheduled, !schedules(change) {
            askSchedule { [weak self] schedule in self?.submit { change?(&$0); $0.schedule = schedule } }
            return false
        }
        if isHidden {
            // Never in the clear: what the hook does not take is refused here with its reason.
            if let sent = submitThroughHook(written, change) { return sent }
            var asked = sendDefaults
            change?(&asked)
            onNotice?(refusal(asked, [[["@type": "inputMessageText", "text": written.td]]]) ?? alkuL("Скрытое сообщение сейчас не отправить.", "A hidden message cannot be sent now."))
            return false
        }
        if rewriter?.takes(change) == true { return false }
        if handlesLongText(written, change) { return false }
        if let sent = submitThroughHook(written, change) { return sent }
        // A link's text is one: too long, it is refused as a whole.
        var parts = [written]
        if case .link? = room {} else { parts = written.parts(limit: textLimit) }
        if parts.count == 1 { onLeaving?() }
        let sent = send(parts.map { [["@type": "inputMessageText", "text": $0.td]] }, change)
        if sent { field.clear() }
        return sent
    }

    /// Sends messages and albums in order to where the composer writes (`place`): the first with the reply, all with the other options.
    /// False when the chat does not take them now.
    /// While the scheduled messages show, everything waits for a date: the send then goes on by itself (true).
    @discardableResult
    public func send(_ batches: [Batch], _ change: ((inout SendOptions) -> Void)? = nil) -> Bool {
        guard let chatId = writeChatId else { return false }
        let batches = batches.filter { !$0.isEmpty }.map { $0.count == 1 && room == nil ? [account.rolled($0[0], to: chatId)] : $0 }
        guard !batches.isEmpty else { return false }
        if place == .scheduled, !schedules(change) {
            askSchedule { [weak self] schedule in self?.send(batches) { change?(&$0); $0.schedule = schedule } }
            return true
        }
        var asked = sendDefaults
        change?(&asked)
        if let refusal = refusal(asked, batches) { onNotice?(refusal); return false }
        guard mayWrite?(asked, batches) ?? true else { return false }
        var options = optionsForSending(change)
        for batch in batches {
            if batch.count == 1 { account.send(content: batch[0], to: chatId, options: options) } else { account.sendAlbum(batch, to: chatId, options: options) }
            options = options.following
        }
        onSent?(options)
        return true
    }

    /// What becomes of a typed text after `onOutgoingText`.
    public enum OutgoingText {
        case send(String)
        case drop
        /// Goes as it is: a hidden text behind its cover. No formatting, no link preview, one message.
        case sealed(String)
        /// Not sent: the text goes back into the field, and the user is told why.
        case back(String)
    }

    /// Hands a typed text to `onOutgoingText`. Nil: it goes the usual way. The field is empty while the text waits; what it is
    /// sent with (the reply, the topic, a date, silently) is what was chosen when it was sent, wherever the user is by then.
    /// `form` is what the text goes as, for what may refuse it (its messages when nil); `deliver` sends the answered text in
    /// another way than as messages, and false gives it back (AlkuGram's file and Send Several Times).
    func submitThroughHook(_ written: FormattedText, _ change: ((inout SendOptions) -> Void)?, as form: [Batch]? = nil,
                           deliver: ((FormattedText, SendOptions) -> Bool)? = nil) -> Bool? {
        guard let onOutgoingText, room == nil, let chatId = writeChatId, !HistoryStore.isSecret(chatId), account.store.chats[chatId]?.type != "chatTypeSecret" else { return nil }
        func batches(_ text: FormattedText) -> [Batch] { text.parts(limit: textLimit).map { [["@type": "inputMessageText", "text": $0.td]] } }
        // Everything that can refuse comes first: a refused text stays in the field and plugins never see it.
        var asked = sendDefaults
        change?(&asked)
        let form = form ?? batches(written)
        if refusal(asked, form) != nil { return nil }
        guard mayWrite?(asked, form) ?? true else { return false }
        var options = sendOptions, answered: Int64?
        if case let .message(id, chat, _)? = options.reply, chat == nil || chat == chatId { answered = id }
        let place = destination
        if form.count == 1 { onLeaving?() }
        let isTaken = onOutgoingText(written.text, chatId, answered) { [weak self] result in
            guard let self else { return }
            func giveBack(_ notice: String) {
                if self.destination == place, self.field.content.text.isEmpty, self.editing == nil {
                    self.field.set(written)
                    if case let .message(id, chat, quote)? = options.reply, self.replyTo == nil { self.setReply(id, quote: quote, from: chat) }
                    self.onNotice?(notice + " " + alkuL("Текст возвращён в поле ввода.", "The text is back in the message field."))
                } else {
                    self.onTextLeft?(written)
                    self.onNotice?(notice + " " + alkuL("Текст скопирован в буфер обмена.", "The text was copied to the clipboard."))
                }
            }
            switch result {
            case .drop: break
            case .back(let notice): giveBack(notice)
            case .sealed(let text):
                if options.schedule == nil, self.destination == place { self.startSlowMode() }
                options.linkPreview = SendOptions.LinkPreview(disabled: true)
                self.account.send(content: ["@type": "inputMessageText", "text": FormattedText(text).td], to: chatId, options: options)
                options = options.following
                if self.destination == place { self.onSent?(options) }
            case .send(let text):
                let changed = text == written.text ? written : written.edited(to: text).readingMarkdown.trimmed
                guard !changed.text.isEmpty else { return }
                if let deliver {
                    guard deliver(changed, options) else { return giveBack(alkuL("Не удалось отправить.", "It could not be sent.")) }
                } else {
                    for batch in batches(changed) {
                        self.account.send(content: self.account.rolled(batch[0], to: chatId), to: chatId, options: options)
                        options = options.following
                    }
                }
                if options.schedule == nil, self.destination == place { self.startSlowMode() }
                if self.destination == place { self.onSent?(options) }
            }
        }
        guard isTaken else { return nil }
        // The reply bar and the field end now; the answer above always comes later.
        _ = takeSendOptions()
        if chatSendsSilently { options.silent = true }
        change?(&options)
        field.clear()
        return true
    }

    /// The options of a message that `send` cannot send, because its file is written first (a recording): the reply is
    /// taken from the bar and slow mode starts, so call it only when the message really goes, to `writeChatId`.
    public func optionsForSending(_ change: ((inout SendOptions) -> Void)? = nil) -> SendOptions {
        var options = takeSendOptions()
        if chatSendsSilently { options.silent = true }
        change?(&options)
        if options.schedule == nil { startSlowMode() }
        return options
    }

    private func schedules(_ change: ((inout SendOptions) -> Void)?) -> Bool {
        var options = sendDefaults
        change?(&options)
        return options.schedule != nil
    }

    /// Asks for a date, and goes on only if the composer still writes to the same place.
    public func askSchedule(_ then: @escaping (SendOptions.Schedule) -> Void) {
        guard room == nil else { return }
        let place = destination
        pickSchedule? { [weak self] schedule in
            guard let self, let schedule, self.destination == place else { return }
            then(schedule)
        }
    }
}

extension Account {
    /// An integer option of TDLib's (its JSON gives them as strings).
    public func option(_ name: String, _ fallback: Int) -> Int {
        switch store.options[name] {
        case let number as NSNumber: return number.intValue
        case let text as String: return Int(text) ?? fallback
        default: return fallback
        }
    }
}

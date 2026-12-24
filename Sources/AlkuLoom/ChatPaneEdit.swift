import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The composer's edit state (branch mac3-actions), as Telegram for macOS's: Edit puts the message's text in the
/// field and the edit panel over it where the reply panel goes (EditMessageModel: "Edit Message" in the accent
/// colour, medium, over the message's text); sending saves the edit (editMessageText, or editMessageCaption for a
/// caption) and the dismiss button gives up the edit and empties the field.
extension ChatPaneLibrary {
    /// Starts (or with nil ends) editing a message of the open chat. The reply panel gives way to the edit panel.
    /// Ending it without sending empties the field, unless `keepDraft` (the text was just sent).
    public func setEdit(_ id: Int64?, keepDraft: Bool = false) {
        let message = id.flatMap { id in shownMessages().first { $0.id == id } }
        if let message, editForm?(message) == true || HiddenCarrier.isIn(message.text) { return }
        let wasEditing = editing != nil
        editing = id
        editMedia = nil
        editCaptionAbove = message?.content?.bool("show_caption_above_media") ?? false
        if id != nil { replyTo = nil; replyChat = nil; replyQuote = nil }
        if let message, !Self.isCaption(message) { link.begin(message) } else { link.reset() }
        accessoryChanged()
        if let message {
            // The field keeps the text's formatting through the edit; code blocks are written out.
            onEditDraft?(Self.formatted(message).formatted.writingBlocks)
        } else if wasEditing, !keepDraft {
            onEditDraft?(nil)
        }
    }

    func editRecord() -> Value? {
        guard let editing, let message = shownMessages().first(where: { $0.id == editing }) else { return nil }
        let text = MessageMenu.copyText(message)
        return .record([
            "on": .bool(true), "id": .num(Double(editing)), "edit": .bool(true),
            "name": .string(strings("Chat.Input.Accessory.EditMessage", fallback: "Edit Message")),
            "text": .string((editMedia?.name ?? (text.isEmpty ? message.text : text)).replacingOccurrences(of: "\n", with: " ")),
        ])
    }

    /// A file takes the place of the edited message's media (nil: as it was). The text becomes its caption.
    public func setEditMedia(_ file: OutgoingFile?, asFile: Bool = false) {
        guard editing != nil else { return }
        editMedia = file
        editMediaAsFile = asFile
        updateLink()
        accessoryChanged()
    }

    public func setEditCaptionAbove(_ above: Bool) { editCaptionAbove = above }

    /// Whether the edited message shows (or will show) a photo or video its text can be above or under.
    public var editHasMedia: Bool {
        if let editMedia { return editMedia.isVisual && !editMediaAsFile }
        let type = editing.flatMap { id in shownMessages().first { $0.id == id } }?.contentType
        return ["messagePhoto", "messageVideo", "messageAnimation"].contains(type ?? "")
    }

    /// Whether a message's text is a caption (editMessageCaption) rather than a text message's.
    static func isCaption(_ message: HistoryMessage) -> Bool {
        message.content?.object("text") == nil && message.content?.object("caption") != nil
    }

    /// Saves the edit of the open message; false when it would leave nothing.
    func saveEdit(_ chatId: Int64, _ id: Int64, _ text: FormattedText) -> Bool {
        guard let message = shownMessages().first(where: { $0.id == id }) else { return false }
        let caption = Self.isCaption(message)
        // A caption may be emptied, a text message may not.
        guard !text.isEmpty || caption || editMedia != nil else { return false }
        var edit = MessageEdit(text, caption: caption)
        edit.captionAbove = editCaptionAbove && editHasMedia
        if !caption {
            edit.linkPreview = link.chosen
            // What the message has now is not what TDLib does by itself: say so when it was changed back.
            if edit.linkPreview == nil, message.content?.object("link_preview_options") != nil { edit.linkPreview = SendOptions.LinkPreview(url: link.options.url) }
        }
        let editor = place == .scheduled || room != nil ? nil : self.editor, account = account
        let save = { (edit: MessageEdit) in if let editor { editor(chatId, id, edit) } else { account.editMessage(chatId, id, edit) } }
        guard let file = editMedia else { save(edit); return true }
        // Reads and may resize the file.
        let asMedia = !editMediaAsFile
        DispatchQueue.global(qos: .userInitiated).async {
            let content = file.content(asMedia: asMedia, large: false)
            DispatchQueue.main.async {
                edit.media = content
                save(edit)
            }
        }
        return true
    }

    // MARK: - The keyboard

    /// The user's last messages that might be edited, newest first; an album is its message with a text.
    func lastOwnMessages(_ limit: Int = 10) -> [HistoryMessage] {
        var albums: Set<Int64> = [], found: [HistoryMessage] = []
        let messages = shownMessages()
        for message in messages.reversed() where message.isOutgoing && !message.isService && message.deletedAt == nil && message.poll == nil && message.content?.object("list") == nil {
            guard message.content?.object("text") != nil || message.content?.object("caption") != nil || message.contentType == "messageText" else { continue }
            var message = message
            if let album = message.albumId, album != 0 {
                guard albums.insert(album).inserted else { continue }
                message = messages.first { $0.albumId == album && !MessageMenu.copyText($0).isEmpty } ?? message
            }
            found.append(message)
            if found.count == limit { break }
        }
        return found
    }

    /// A message's text or caption with its entities, for the field.
    static func formatted(_ message: HistoryMessage) -> FormattedText {
        guard let content = message.content, let text = content.object("text") ?? content.object("caption") else { return FormattedText(MessageMenu.copyText(message)) }
        return FormattedText(text)
    }
}

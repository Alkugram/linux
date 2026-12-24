import Foundation
import TDClient

/// The message menu's server actions (branch mac3-actions): edit, delete, pin and report (forwarding is in
/// SendOptions.swift). Each changes
/// something on the server; the app calls them only when the user confirms (never in demo mode or in checks).
extension Account {
    func reportError(_ result: TDObject) {
        // What the user did is refused: they are told (`TDClient.onRefused`), whoever made the request.
        if TDClient.isTold(result) { client.onRefused?(result) }
        if result.type == "error", result.int("code") != 406 { onError?(TDError(code: result.int("code") ?? 0, message: result.string("message") ?? "")) }
    }

    /// Saves an edit.
    public func editMessage(_ chatId: Int64, _ id: Int64, _ edit: MessageEdit) {
        client.send(edit.request(chatId, id)) { [weak self] in self?.reportError($0) }
    }

    /// deleteMessages; the history forgets them at once (AlkuGram keeps only what others delete).
    public func deleteMessages(_ chatId: Int64, _ ids: [Int64], revoke: Bool) {
        let request = TDObject("deleteMessages", ["chat_id": chatId, "message_ids": ids, "revoke": revoke])
        client.clear(request) { [weak self] goes in
            guard goes, let self else { return }
            self.history.forget(chatId, ids)
            self.client.sendCleared(request) { [weak self] in self?.reportError($0) }
        }
    }

    public func pinMessage(_ chatId: Int64, _ id: Int64, silent: Bool, onlyForSelf: Bool) {
        client.send(TDObject("pinChatMessage", ["chat_id": chatId, "message_id": id, "disable_notification": silent,
                                                "only_for_self": onlyForSelf])) { [weak self] in self?.reportError($0) }
    }

    public func unpinMessage(_ chatId: Int64, _ id: Int64) {
        client.send(TDObject("unpinChatMessage", ["chat_id": chatId, "message_id": id])) { [weak self] in self?.reportError($0) }
    }

    /// One step of reportChat for messages: nil option first, then the option the user picked, then the text if
    /// asked. Returns TDLib's ReportChatResult (or an error).
    @MainActor public func reportMessages(_ chatId: Int64, _ ids: [Int64], option: String, text: String) async -> TDObject? {
        try? await client.request(TDObject("reportChat", ["chat_id": chatId, "option_id": option, "message_ids": ids, "text": text]))
    }
}

/// What an edit makes of a message.
public struct MessageEdit {
    public var text: FormattedText
    /// The text is a photo's, video's or file's caption.
    public var caption = false
    public var captionAbove = false
    /// nil: as TDLib does by itself.
    public var linkPreview: SendOptions.LinkPreview?
    /// The InputMessageContent that takes the message's place, without its caption.
    public var media: [String: Any]?

    public init(_ text: FormattedText, caption: Bool = false) {
        self.text = text
        self.caption = caption
    }

    /// editMessageMedia, editMessageCaption or editMessageText.
    public func request(_ chatId: Int64, _ id: Int64) -> TDObject {
        var fields: [String: Any] = ["chat_id": chatId, "message_id": id]
        if var media {
            media["caption"] = text.td
            if captionAbove, ["inputMessagePhoto", "inputMessageVideo", "inputMessageAnimation"].contains(media["@type"] as? String ?? "") { media["show_caption_above_media"] = true }
            fields["input_message_content"] = media
            return TDObject("editMessageMedia", fields)
        }
        if caption {
            fields["caption"] = text.td
            if captionAbove { fields["show_caption_above_media"] = true }
            return TDObject("editMessageCaption", fields)
        }
        var content: [String: Any] = ["@type": "inputMessageText", "text": text.td]
        if let linkPreview { content["link_preview_options"] = linkPreview.td }
        fields["input_message_content"] = content
        return TDObject("editMessageText", fields)
    }
}

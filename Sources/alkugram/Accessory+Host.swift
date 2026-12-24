import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The bar over the composer's field (ChatInputAccessoryLoom): a link's preview, an edit or a reply. A click on a
/// reply shows its message; a right click (or a click on the others) opens the bar's menu. Also
/// replies with a quote or in another chat; the keys (↑, Ctrl+↑) are in General+Host.swift. Command line, demo mode:
///   --type "https://loom.example.org/linux" --pointer "wait 2; input/reply"     the link's menu
///   --pointer "text:50001:20 double; text:50001:20 right; menu quote"            a quote of the selected part
@MainActor
final class AccessoryHost {
    let app: AppContext
    let input: LoomView
    private var pane: ChatPaneLibrary { app.pane }
    private var strings: Strings { app.strings }

    init(_ app: AppContext, input: LoomView) {
        self.app = app
        self.input = input
    }

    func install() {
        let emit = input.onEmit
        input.onEmit = { [weak self] name, args in
            let what = name == "composer" ? args.first?.asString : nil
            guard what == "accessory" || what == "accessoryMenu" else { emit?(name, args); return }
            MainActor.assumeIsolated { self?.clicked(menu: what == "accessoryMenu") }
        }
        let link = pane.link
        // SecretChats+Host.swift asks once; until then, and after a no, no link of a secret chat is looked up.
        link.allowsSecret = { LocalSettings.shared.value(LocalSettings.secretPreviews) == nil ? nil : LocalSettings.shared.bool(LocalSettings.secretPreviews) }
        let changed = LocalSettings.shared.onChange
        LocalSettings.shared.onChange = { key in
            changed?(key)
            if key == LocalSettings.secretPreviews { link.lookAgain() }
        }
        app.actions.onQuote = { [weak self] message, elsewhere in MainActor.assumeIsolated { self?.quote(message, elsewhere: elsewhere) } }
        app.actions.onReplyElsewhere = { [weak self] message in MainActor.assumeIsolated { self?.replyElsewhere(message, quote: nil) } }
    }

    // MARK: The bar

    private func clicked(menu: Bool) {
        if !menu, pane.accessory == .reply, let reply = pane.replyTo {
            if case let .message(_, chat?, _)? = pane.reply { app.openChat(chat); app.after(0.3) { [app] in app.revealMessage(reply) } } else { app.revealMessage(reply) }
            return
        }
        let items = items()
        guard !items.isEmpty else { return }
        let size = app.shell.bounds.size
        var point = CGPoint(x: size.width / 2, y: size.height - pane.inputHeight)
        if let event = input.menuEvent, menu { point = app.shell.convert(event.locationInWindow, from: nil) }
        else if let bar = input.element(id: "reply") { let rect = app.shell.convert(input.absoluteFrame(bar), from: input); point = CGPoint(x: rect.minX + 10, y: rect.minY) }
        print("alkugram: bar menu: \(items.map(\.id).joined(separator: " "))")
        app.showMenu(items, at: point) { [weak self] in self?.pick($0); LoomTransaction.flush() }
    }

    private func items() -> [MenuItem] {
        let link = pane.link
        func check(_ id: String, _ key: String, _ fallback: String, _ on: Bool) -> MenuItem { MenuItem(id, key, fallback, icon: on ? "menu_check_selected" : "") }
        switch pane.accessory {
        case .link?:
            let above = link.options.aboveText
            var items = [check("above", "ChatInput.EditLink.AboveTheMessage", "Above the Message", above), check("below", "ChatInput.EditLink.BelowTheMessage", "Below the Message", !above)]
            if link.canResize {
                items += [.separator, check("larger", "ChatInput.EditLink.LargerMedia", "Larger Media", link.isLarge), check("smaller", "ChatInput.EditLink.SmallerMedia", "Smaller Media", !link.isLarge)]
            }
            return items + [.separator, MenuItem("remove", "ChatInput.EditLink.RemovePreview", "Remove Link Preview", destructive: true, icon: "menu_delete")]
        case .edit?:
            var items: [MenuItem] = []
            if pane.editHasMedia {
                items.append(pane.editCaptionAbove ? MenuItem("textDown", "PreviewSender.MoveTextDown", "Move Caption Down", icon: "menu_sort_down")
                                                   : MenuItem("textUp", "PreviewSender.MoveTextUp", "Move Caption Up", icon: "menu_sort_up"))
            }
            if pane.editMedia != nil { items.append(MenuItem("removeMedia", "PreviewSender.RemoveMedia", "Remove Media", icon: "menu_clear_history")) }
            return items
        case .reply?:
            guard let message = repliedMessage, message.deletedAt == nil else { return [] }
            var items: [MenuItem] = []
            // A chat that protects its content keeps its messages.
            if app.account.store.chats[message.chatId]?.raw.bool("has_protected_content") != true, app.account.store.chats[message.chatId]?.type != "chatTypeSecret" {
                items.append(MenuItem("another", "ChatInput.Reply.ReplyToAnother", "Reply in Another Chat", icon: "menu_replace"))
            }
            return items
        case .suggestion?, nil: return []
        }
    }

    private var repliedMessage: HistoryMessage? { pane.repliedMessage }

    private func pick(_ id: String) {
        let link = pane.link
        switch id {
        case "above", "below": link.setAbove(id == "above")
        case "larger", "smaller": link.setLarge(id == "larger")
        case "remove": link.remove()
        case "textUp", "textDown": pane.setEditCaptionAbove(id == "textUp")
        case "removeMedia": pane.setEditMedia(nil)
        case "another":
            guard let message = repliedMessage, case let .message(_, _, quote)? = pane.reply else { return }
            Task { @MainActor in
                if app.demo == nil {
                    let properties = try? await app.account.client.request(TDObject("getMessageProperties", ["chat_id": message.chatId, "message_id": message.id]))
                    guard properties?.bool("can_be_replied_in_another_chat") == true else {
                        app.modals.toast(strings("Error.AnError", fallback: "An error occurred. Please try again later."))
                        return
                    }
                }
                replyElsewhere(message, quote: quote)
            }
        default: break
        }
    }

    // MARK: Quotes and other chats

    /// Replies with the part of the message that is selected in the history.
    func quote(_ message: HistoryMessage, elsewhere: Bool) {
        guard let (selected, part) = textSelection.quote, selected.id == message.id else { return }
        reply(to: message, FormattedText(message.formattedText), part, elsewhere: elsewhere)
    }

    private func reply(to message: HistoryMessage, _ content: FormattedText, _ part: Range<Int>, elsewhere: Bool) {
        let quoted = content.slice(part.lowerBound, part.upperBound).formatted
        guard !quoted.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard quoted.length <= app.account.option("message_reply_quote_length_max", 1024) else {
            app.modals.toast(strings("Chat.Message.Context.Quote.LimitExceed", fallback: "Too Long."))
            return
        }
        let quote = SendOptions.Quote(content, part)
        if elsewhere { replyElsewhere(message, quote: quote); return }
        let chat = message.chatId == pane.writeChatId ? nil : message.chatId
        pane.setReply(message.id, quote: quote, from: chat, message: message)
        pane.field.focus()
        LoomTransaction.flush()
    }

    /// Opens a chat of the user's choice with the reply over its field.
    func replyElsewhere(_ message: HistoryMessage, quote: SendOptions.Quote?) {
        Task { @MainActor in
            var request = PeerPickerRequest(title: strings("ChatInput.Reply.ReplyToAnother", fallback: "Reply in Another Chat"), source: .chats, limit: 1)
            request.canPost = true
            guard let picked = await app.pickers.pick(request)?.first, let chat = await app.pickers.chat(for: picked) else { return }
            // The reply leaves this chat's composer (and its draft) with the user.
            if pane.replyTo == message.id { pane.setReply(nil) }
            if pane.chatId != chat { app.openChat(chat) }
            guard pane.writeChatId == chat else { return }
            pane.setReply(message.id, quote: quote, from: message.chatId, message: message)
            pane.field.focus()
            LoomTransaction.flush()
        }
    }
}
private var accessoryHost: AccessoryHost?

@MainActor
func installAccessory(_ app: AppContext, input: LoomView) {
    let host = AccessoryHost(app, input: input)
    host.install()
    accessoryHost = host
}

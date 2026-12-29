import AlkuGramBase
import ChatCore
import Foundation
import InputDataUI
import LoomUI
import PlatformServices
import TelegramCore

/// The reactions of a triple click and the menu of a bot's inline button.
enum ChatClicksAlkuGram {
    static func tripleClickReactions(_ message: EngineRawMessage, interaction: ChatInteraction, settings: AlkuGramSettings = AlkuGramSettingsStore.shared.current) -> [UpdateMessageReaction] {
        guard settings.tripleTapEnabled, message.id.namespace == Namespaces.Message.Cloud, interaction.presentation.state != .selecting else { return [] }
        return AlkuGramTripleTap.reactions(settings.tripleTapReactions).map { reaction in
            switch reaction {
            case let .builtin(emoji): .builtin(emoji)
            case let .custom(fileId): .custom(fileId: fileId, file: nil)
            }
        }
    }

    /// Sets the reactions and takes back the reply that the double click before it began.
    static func react(_ message: EngineRawMessage, interaction: ChatInteraction) -> Bool {
        let reactions = tripleClickReactions(message, interaction: interaction)
        guard !reactions.isEmpty else { return false }
        if interaction.presentation.interfaceState.replyMessageId?.messageId == message.id { interaction.setupReplyMessage(nil, nil) }
        interaction.context.engine.messages.setMessageReactions(ids: [message.id], reactions: reactions)
        return true
    }

    /// What can be copied from the button of the anchor `markup:<row>:<column>`.
    static func buttonCopies(anchor: String, messages: [EngineRawMessage]) -> [(title: String, value: String)] {
        let place = anchor.split(separator: ":").dropFirst().compactMap { Int($0) }
        guard place.count == 2, let rows = messages.lazy.compactMap({ $0.attributes.lazy.compactMap { $0 as? ReplyMarkupMessageAttribute }.first }).first?.rows,
              rows.indices.contains(place[0]), rows[place[0]].buttons.indices.contains(place[1]) else { return [] }
        let button = rows[place[0]].buttons[place[1]], link = alkuL("Скопировать ссылку", "Copy Link")
        var copies = [(alkuL("Скопировать текст кнопки", "Copy Button Text"), button.title)]
        switch button.action {
        case let .url(url), let .urlAuth(url, _), let .openWebView(url, _): copies.append((link, url))
        case let .callback(_, data):
            let bytes = data.makeData()
            copies.append((alkuL("Скопировать данные кнопки", "Copy Callback Data"), String(data: bytes, encoding: .utf8) ?? bytes.map { String(format: "%02x", $0) }.joined()))
        case let .switchInline(_, query, _): copies.append((alkuL("Скопировать inline-запрос", "Copy Inline Query"), query))
        case let .copyText(payload): copies.append((alkuL("Скопировать текст", "Copy Text"), payload))
        default: break
        }
        return copies.filter { !$0.1.isEmpty }.map { (title: $0.0, value: $0.1) }
    }

    static func buttonMenu(anchor: String, messages: [EngineRawMessage], settings: AlkuGramSettings = AlkuGramSettingsStore.shared.current) -> [ContextMenuItem] {
        guard settings.buttonContextMenu else { return [] }
        return buttonCopies(anchor: anchor, messages: messages).map { copy in
            ContextMenuItem(copy.title, handler: { Platform.current.pasteboard.copy(copy.value) }, itemImage: "menu_copy")
        }
    }
}

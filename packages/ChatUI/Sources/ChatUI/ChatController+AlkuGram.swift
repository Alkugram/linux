import AppAnalytics
import ChatCore
import ChatModeTypes
import Foundation
import TelegramCore

extension ChatController {
    func rewriteOutgoing(_ sendMessage: @escaping (Bool, ChatInteraction.Schedule?, AvailableMessageEffects.MessageEffect?, AnalyticsMediaSubmission?, Int, ChatTextInputState?) -> Void) {
        guard let send = chatInteraction.sendMessageWithAnalytics else { return }
        var isWaiting = false
        chatInteraction.sendMessageWithAnalytics = { [weak self] silent, atDate, messageEffect, submission, part in
            guard let self else { submission?.discard(); return }
            let interaction = chatInteraction, presentation = interaction.presentation, draft = presentation.effectiveInput
            guard !isWaiting else { submission?.discard(); return }
            let text = AlkuGramChatHooks.Draft(context: context, peerId: interaction.peerId, peer: presentation.peer.map(EnginePeer.init), replyTo: presentation.interfaceState.replyMessageId?.messageId, text: draft.inputText)
            guard mode.customChatContents == nil, presentation.state == .normal, presentation.abilityToSend, presentation.interfaceState.editState == nil else { return send(silent, atDate, messageEffect, submission, part) }
            if interaction.richTextDraft != nil, let hidden = AlkuGramChatHooks.hidden, hidden.wants(text), let refuse = hidden.refuseFormatted {
                submission?.discard()
                return refuse(text)
            }
            guard interaction.richTextDraft == nil, !draft.inputText.trimmed.isEmpty else { return send(silent, atDate, messageEffect, submission, part) }
            let deferred = interaction.captureDeferredSendAction()
            isWaiting = true
            let isTaken = AlkuGramChatHooks.rewrite(text) { [weak interaction] outcome in
                isWaiting = false
                guard let interaction, deferred.takeIfCurrent(), interaction.presentation.effectiveInput.inputText == draft.inputText else { submission?.discard(); return }
                switch outcome {
                case .unchanged: send(silent, atDate, messageEffect, submission, part)
                case let .send(text): sendMessage(silent, atDate, messageEffect, submission, part, ChatTextInputState(inputText: text))
                case .clear:
                    submission?.discard()
                    interaction.updateInput(with: "")
                    interaction.update { $0.updatedInterfaceState { $0.withUpdatedReplyMessageId(nil).withUpdatedReplyMessage(nil) } }
                case .keep: submission?.discard()
                }
            }
            if !isTaken {
                isWaiting = false
                send(silent, atDate, messageEffect, submission, part)
            }
        }
    }
}

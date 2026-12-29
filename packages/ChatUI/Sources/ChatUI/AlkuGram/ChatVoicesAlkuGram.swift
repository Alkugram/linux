import AlkuGramBase
import ChatHistoryModel
import Foundation
import HostedRows
import TelegramCore

/// Incoming voices open as text as soon as they are seen.
enum ChatVoicesAlkuGram {
    enum Step: Equatable { case stay, reveal, transcribe }

    static func step(_ message: EngineRawMessage, isSeen: Bool, isKnown: Bool, canTranscribe: Bool) -> Step {
        guard message.flags.contains(.Incoming), !isSeen, !isKnown, message.voiceOrRoundVideoCaption == nil, LocalVoiceTranscript.voiceFile(in: message) != nil else { return .stay }
        return message.audioTranscription != nil ? .reveal : canTranscribe ? .transcribe : .stay
    }
}

extension ChatController {
    func showVoicesAsText(_ rows: Range<Int>) {
        guard AlkuGramSettingsStore.shared.current.voiceAsText else { return }
        let history = genericView.history, canTranscribe = context.isPremium || uiState.useLocalVoiceTranscription
        for message in rows.compactMap({ (history.optionalItem(at: $0) as? ChatHistoryMessageRow)?.firstMessage }) {
            let isKnown = uiState.transribe[message.id] != nil || uiState.localVoiceTranscriptions[message.id] != nil
            let step = ChatVoicesAlkuGram.step(message, isSeen: alkuGram.voicesSeen.contains(message.id), isKnown: isKnown, canTranscribe: canTranscribe)
            guard step != .stay else { continue }
            alkuGram.voicesSeen.insert(message.id)
            if step == .reveal {
                mutateState { $0.transribe[message.id] = .revealed(true) }
            } else {
                chatInteraction.transcribeAudio(message, .button)
            }
        }
    }
}

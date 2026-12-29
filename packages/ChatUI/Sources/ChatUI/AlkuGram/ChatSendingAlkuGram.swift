import AlkuGramBase
import AppAnalytics
import ChatCore
import ChatHistoryModel
import ChatModeTypes
import Foundation
import InputDataUI
import LoomCore
import SwiftSignalKit
import TelegramCore
import TelegramMedia
import TelegramUtils

/// What AlkuGram's features of one open chat remember.
struct ChatAlkuGramState {
    /// The answer to "send as .txt or split?" for the sending that asked.
    var longText: AlkuGramLongText?
    /// Voice messages already shown as text.
    var voicesSeen: Set<EngineMessage.Id> = []
    /// The first message under the "Unread Messages" line of this opening.
    var unread: EngineMessage.Index?
    var showsUnread = false
}

/// "Send Several Times" and texts longer than one message.
enum ChatSendingAlkuGram {
    static let textLimit = 4096

    static func repeats(_ interaction: ChatInteraction) -> Bool {
        let presentation = interaction.presentation, mode = interaction.mode
        guard mode == .history || mode.threadMode != nil, mode.customChatContents == nil, interaction.richTextDraft == nil else { return false }
        return presentation.interfaceState.editState == nil && presentation.interfaceState.forwardMessageIds.isEmpty && presentation.slowMode == nil
            && presentation.sendPaidMessageStars == nil && !presentation.effectiveInput.inputText.trimmed.isEmpty
            && !AlkuGramChatHooks.isHidden(.init(context: interaction.context, peerId: interaction.peerId, peer: nil, replyTo: nil, text: presentation.effectiveInput.inputText))
    }

    static let repeatFacts = Value.record(LoomRecord([
        "title": .string(alkuL("Отправить несколько раз", "Send Several Times")),
        "counts": .list(AlkuGramRepeatSend.counts.map { count in
            .record(LoomRecord(["id": .string(repeatAction(count)), "title": .string(alkuL("\(count) раз", "\(count) Times"))]))
        }),
    ]))

    static func repeatAction(_ count: Int) -> String { "repeat.\(count)" }

    static func addRepeats(_ interaction: ChatInteraction, to facts: inout [String: Value], _ actions: inout [String: () -> Void]) {
        guard repeats(interaction) else { return }
        facts["repeats"] = repeatFacts
        for count in AlkuGramRepeatSend.counts {
            actions[repeatAction(count)] = { [weak interaction] in if let interaction { send(interaction, times: count) } }
        }
    }

    static func send(_ interaction: ChatInteraction, times: Int, intervalMs: Int = AlkuGramSettingsStore.shared.current.repeatSendIntervalMs,
                     enqueue: ((ChatTextInputState, EngineMessageReplySubject?, Int64?) -> Void)? = nil) {
        guard repeats(interaction) else { return }
        let input = interaction.presentation.effectiveInput, reply = interaction.replySubject, thread = interaction.sendingThread()
        let context = interaction.context, peerId = interaction.peerId
        let enqueue = enqueue ?? { _ = Sender.enqueue(input: $0, context: context, peerId: peerId, replyId: $1, threadId: $2).start() }
        interaction.updateInput(with: "")
        interaction.update { $0.updatedInterfaceState { $0.withUpdatedReplyMessageId(nil).withUpdatedReplyMessage(nil) } }
        for index in 0 ..< times {
            Queue.mainQueue().after(AlkuGramRepeatSend.delay(index, intervalMs: intervalMs)) { enqueue(input, reply, thread) }
        }
    }

    static func textFile(_ text: String) -> String? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("alkugram-text-\(UUID().uuidString)", isDirectory: true)
        let file = folder.appendingPathComponent("message.txt")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
            return file.path
        } catch {
            return nil
        }
    }
}

extension ChatController {
    /// Whether a text over the limit was sent as a file or waits for an answer; a split one goes the usual way.
    func sendsLongText(settings: AlkuGramSettings = AlkuGramSettingsStore.shared.current, submission: AnalyticsMediaSubmission?, resend: @escaping () -> Void) -> Bool {
        guard mode.customChatContents == nil, chatInteraction.richTextDraft == nil, chatInteraction.presentation.interfaceState.editState == nil else { return false }
        let text = chatInteraction.presentation.effectiveInput.inputText, length = text.utf16.count, limit = ChatSendingAlkuGram.textLimit
        let choice = alkuGram.longText ?? AlkuGramLongText(rawValue: settings.longTextMode) ?? .ask
        alkuGram.longText = nil
        guard length > limit else { return false }
        switch choice {
        case .split: return false
        case .ask:
            let parts = AlkuGramLongText.parts(length: length, limit: limit)
            LoomAppUI.ask(alkuL("Сообщение длиннее 4096 символов (\(length)).", "The message is longer than 4096 characters (\(length))."),
                          ok: alkuL("Отправить файлом .txt", "Send as .txt File"), third: alkuL("Разбить на \(parts)", "Split into \(parts)"), for: context.window) { [weak self] answer in
                guard let self, answer.ok, !answer.dismissed else { submission?.discard(); return }
                alkuGram.longText = answer.button == "third" ? .split : .file
                resend()
            }
            return true
        case .file:
            guard let path = ChatSendingAlkuGram.textFile(text) else { return false }
            submission?.discard()
            chatInteraction.sendMedia([MediaSenderContainer(path: path, isFile: true)])
            chatInteraction.updateInput(with: "")
            return true
        }
    }
}

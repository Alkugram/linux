import Foundation
import TDClient

extension HistoryMessage {
    /// Why a message could not be sent, and whether TDLib lets it be sent again.
    public struct SendFailure: Equatable, Codable {
        public var code: String
        public var canRetry: Bool
        /// Seconds to wait before resending (when the failure arrived).
        public var retryAfter: Double
        public var needsAnotherSender: Bool
        public var needsAnotherQuote: Bool
        public var dropsReply: Bool
        public var stars: Int64

        public init?(_ state: TDObject?) {
            guard let state, state.type == "messageSendingStateFailed" else { return nil }
            code = state.object("error")?.string("message") ?? ""
            canRetry = state.bool("can_retry")
            retryAfter = state["retry_after"].flatMap { ($0 as? NSNumber)?.doubleValue } ?? 0
            needsAnotherSender = state.bool("need_another_sender")
            needsAnotherQuote = state.bool("need_another_reply_quote")
            dropsReply = state.bool("need_drop_reply")
            stars = state.int("required_paid_message_star_count") ?? 0
        }
    }

    /// A voice or round message: seeing it does not consume it, playing it does.
    public var isPlayable: Bool { contentType == "messageVoiceNote" || contentType == "messageVideoNote" }

    /// A voice or round message nobody played here yet.
    public var isContentUnread: Bool {
        guard let content else { return false }
        switch contentType {
        case "messageVoiceNote": return !content.bool("is_listened")
        case "messageVideoNote": return !content.bool("is_viewed")
        default: return false
        }
    }

    /// `updateMessageContentOpened`: played here or on another device.
    mutating func openContent() {
        unreadMention = nil
        guard isPlayable, var content else { return }
        content.fields[contentType == "messageVoiceNote" ? "is_listened" : "is_viewed"] = true
        contentJSON = content.json()
    }
}

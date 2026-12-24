import AlkuCore
import Foundation

/// Why a message was not sent, in the Mac's words (ChatSendFailure.swift), and whether sending it again can help.
public struct ChatSendFailure: Equatable {
    public var text: String
    public var allowsRetry: Bool

    /// The failure of a message in `chat`. TDLib's own `can_retry` has the last word.
    public init(_ failure: HistoryMessage.SendFailure?, chat: ChatSummary?, strings: Strings) {
        guard let failure, !failure.code.isEmpty else {
            text = strings("Alert.SendError.Text")
            allowsRetry = failure?.canRetry ?? true
            return
        }
        let isChannel = chat?.raw.object("type")?.bool("is_channel") == true
        let (words, retry) = Self.classify(failure.code, isChannel: isChannel, peer: chat?.title ?? "", strings: strings)
        text = words
        allowsRetry = retry && failure.canRetry
    }

    static func classify(_ code: String, isChannel: Bool, peer: String, strings: Strings) -> (String, Bool) {
        func fill(_ key: String, _ arg: String) -> String {
            strings(key).replacingOccurrences(of: "%1$@", with: arg).replacingOccurrences(of: "%@", with: arg)
        }
        let starts = code.hasPrefix
        if starts("BALANCE_TOO_LOW") { return (strings("Star.List.SpendTopupUnavailable"), true) }
        if starts("PEER_FLOOD") { return (strings("Chat.SendMessageErrorFlood"), true) }
        if starts("SENDING_TOO_FAST") { return (strings("Chat.SendMessage.Error.TooFast"), true) }
        if starts("USER_BANNED_IN_CHANNEL") {
            return (strings(isChannel ? "ChatSend.Failure.ChannelRestricted" : "Chat.SendMessageErrorGroupRestricted"), false)
        }
        if starts("CHAT_SEND_"), code.hasSuffix("_FORBIDDEN"), code != "CHAT_GUEST_SEND_FORBIDDEN" {
            return (strings(code == "CHAT_SEND_PLAIN_FORBIDDEN" ? "ChatSend.Failure.PlainForbidden" : "ChatSend.Failure.MediaForbidden"), false)
        }
        if starts("SLOWMODE_WAIT") {
            if let seconds = Int(code.dropFirst("SLOWMODE_WAIT_".count)), seconds > 0 { return (fill("ChatSend.Failure.SlowModeWait", clock(seconds)), true) }
            return (strings("Chat.SendMessageSlowmodeError"), true)
        }
        if starts("SCHEDULE_TOO_MUCH") { return (strings("Chat.SendMessageError.TooMuchScheduled"), true) }
        if starts("VOICE_MESSAGES_FORBIDDEN") { return (fill("Chat.SendVoice.PrivacyError", peer), true) }
        if starts("PRIVACY_PREMIUM_REQUIRED") { return (fill("Chat.SendMessageErrorNonPremiumForbidden", peer), true) }
        switch code {
        case "CHAT_RESTRICTED", "CHAT_WRITE_FORBIDDEN":
            return (strings(isChannel ? "ChatSend.Failure.ChannelWriteForbidden" : "ChatSend.Failure.ChatWriteForbidden"), false)
        case "CHANNEL_INVALID", "CHANNEL_PRIVATE": return (strings("ChatSend.Failure.ChatInaccessible"), false)
        case "CHAT_ADMIN_REQUIRED": return (strings("ChatSend.Failure.AdminRequired"), false)
        case "CHAT_GUEST_SEND_FORBIDDEN": return (strings("ChatSend.Failure.GuestSendForbidden"), false)
        case "CHAT_FORWARDS_RESTRICTED": return (strings("ChatSend.Failure.ForwardsRestricted"), false)
        case "TOPIC_CLOSED": return (strings("Chat.Input.TopicClosed"), false)
        case "TOPIC_DELETED": return (strings("ChatSend.Failure.TopicDeleted"), false)
        case "MESSAGE_TOO_LONG": return (strings("ChatSend.Failure.MessageTooLong"), false)
        case "ENTITIES_TOO_LONG": return (strings("ChatSend.Failure.EntitiesTooLong"), false)
        case "PREMIUM_ACCOUNT_REQUIRED": return (strings("ChatSend.Failure.PremiumRequired"), false)
        case "USER_IS_BLOCKED": return (strings("ChatSend.Failure.UserBlocked"), false)
        case "internal": return (strings("ChatSend.Failure.Generic"), true)
        default:
            if starts("FILE_REFERENCE_") || starts("FILEREF_INVALID") { return (strings("ChatSend.Failure.FileReferenceExpired"), true) }
            return (fill("ChatSend.Failure.ServerError", code), true)
        }
    }

    /// 65 → "1:05".
    static func clock(_ seconds: Int) -> String {
        let h = seconds / 3600, m = seconds / 60 % 60, s = seconds % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

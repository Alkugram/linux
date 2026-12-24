import Foundation
import TDClient

extension HistoryMessage {
    /// Where a forwarded message comes from: TDLib's `messageForwardInfo`, read as the Mac reads `fwd_from` into
    /// `MessageForwardInfo` (who wrote it first) and `SourceAuthorInfoMessageAttribute` (who it was forwarded from last,
    /// which only Saved Messages and a few service chats carry).
    public struct Forward: Equatable, Codable {
        /// The first author: a user, or a chat (a channel, or a group for its anonymous admins).
        public var userId: Int64?
        public var chatId: Int64?
        /// The post in that channel.
        public var messageId: Int64?
        /// A user who hides their account: only the name is known.
        public var hiddenName: String?
        public var signature: String?
        public var isChannelPost: Bool
        public var date: Int
        /// `forwardSource`: who sent the message in the chat it was forwarded from.
        public var sourceUserId: Int64?
        public var sourceChatId: Int64?
        public var sourceName: String?
        public var sourceIsOutgoing: Bool
        /// The message it was forwarded from last.
        public var sourceOriginChatId: Int64?
        public var sourceOriginMessageId: Int64?
        /// The source says who wrote it (`SourceAuthorInfoMessageAttribute` is there on the Mac).
        public var hasSourceAuthor: Bool

        public init?(_ info: TDObject?) {
            guard let info, let origin = info.object("origin") else { return nil }
            func text(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }
            isChannelPost = false
            switch origin.type {
            case "messageOriginUser": userId = origin.int("sender_user_id")
            case "messageOriginHiddenUser": hiddenName = text(origin.string("sender_name"))
            case "messageOriginChat":
                chatId = origin.int("sender_chat_id")
                signature = text(origin.string("author_signature"))
            case "messageOriginChannel":
                chatId = origin.int("chat_id")
                messageId = origin.int("message_id")
                signature = text(origin.string("author_signature"))
                isChannelPost = true
            default: return nil
            }
            date = Int(info.int("date") ?? 0)
            let source = info.object("source")
            let sender = source?.object("sender_id")
            sourceUserId = sender?.type == "messageSenderUser" ? sender?.int("user_id") : nil
            sourceChatId = sender?.type == "messageSenderChat" ? sender?.int("chat_id") : nil
            sourceName = text(source?.string("sender_name"))
            sourceIsOutgoing = source?.bool("is_outgoing") ?? false
            func known(_ id: Int64?) -> Int64? { id.flatMap { $0 == 0 ? nil : $0 } }
            sourceOriginChatId = known(source?.int("chat_id"))
            sourceOriginMessageId = known(source?.int("message_id"))
            hasSourceAuthor = sender != nil || sourceName != nil || (source?.int("date") ?? 0) != 0 || sourceIsOutgoing
        }

        /// Which side the message is on in Saved Messages (`Message.effectivelyIncoming` for the account's own chat):
        /// outgoing when the user sent the forwarded message themself, or wrote it first; incoming otherwise.
        public func isIncomingInSaved(accountId: Int64) -> Bool {
            if hasSourceAuthor { return !(sourceIsOutgoing || sourceUserId == accountId) }
            return userId != accountId
        }
    }

    /// The message as Saved Messages shows it: what was forwarded from others is on the left under its author's name
    /// and photo (`ChatCompactChrome.savedPeer`), everything else on the right.
    public func inSaved(accountId: Int64) -> HistoryMessage {
        var result = self
        guard let forward else {
            result.isOutgoing = true
            return result
        }
        result.isOutgoing = !forward.isIncomingInSaved(accountId: accountId)
        result.senderName = forward.hiddenName
        if forward.hiddenName != nil {
            result.senderUserId = nil
            result.senderChatId = nil
        } else if let user = forward.userId ?? (forward.chatId == nil ? forward.sourceUserId : nil) {
            result.senderUserId = user
            result.senderChatId = nil
        } else if let chat = forward.chatId ?? forward.sourceChatId {
            result.senderUserId = nil
            result.senderChatId = chat
        }
        return result
    }
}

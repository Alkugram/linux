import Foundation
import TDClient

/// One message as the history shows it.
public struct HistoryMessage: Equatable, Codable {
    public enum Delivery: String, Equatable, Codable { case sent, pending, failed }

    /// A photo message's picture: the size the client shows (TDLib's largest up to 1280 points) and its caption.
    public struct Photo: Equatable, Codable {
        public var fileId: Int64
        public var width: Int
        public var height: Int
        public var path: String?
        public var caption: String
        /// Bytes.
        public var size: Int64 = 0

        public init?(_ content: TDObject?) {
            guard let content, content.type == "messagePhoto" else { return nil }
            let sizes = content.object("photo")?.objects("sizes") ?? []
            guard let size = sizes.filter({ ($0.int("width") ?? 0) <= 1280 }).max(by: { ($0.int("width") ?? 0) < ($1.int("width") ?? 0) }) ?? sizes.last,
                  let file = size.object("photo"), let id = file.int("id") else { return nil }
            fileId = id
            self.size = file.int("size").flatMap { $0 > 0 ? $0 : nil } ?? file.int("expected_size") ?? 0
            width = Int(size.int("width") ?? 0)
            height = Int(size.int("height") ?? 0)
            let local = file.object("local")
            path = local?.bool("is_downloading_completed") == true ? local?.string("path") : nil
            caption = content.object("caption")?.string("text") ?? ""
        }
    }

    public var id: Int64
    public var chatId: Int64
    public var date: Int
    public var editDate: Int
    public var isOutgoing: Bool
    public var senderUserId: Int64?
    public var senderChatId: Int64?
    public var delivery: Delivery
    public var contentType: String
    /// The message's text, or its caption, or a short description of its content.
    public var text: String
    /// Service messages ("X joined the group") are drawn centred, without a bubble.
    public var isService: Bool
    /// AlkuGram keeps messages deleted while the client was watching, marked with the time it saw the deletion.
    public var deletedAt: Int?
    /// AlkuGram keeps every earlier text of an edited message, oldest first.
    public var edits: [String]
    /// Set for photo messages.
    public var photo: Photo?
    /// `interaction_info.reactions`: emoji reactions with their counts, whether you chose them, and recent senders.
    /// Set when the text has formatting other than custom emoji (bold, links, mentions…); such a text never shows as
    /// big emoji. Optional in storage, like the reactions.
    var formatted: Bool?
    public var hasFormatting: Bool { formatted ?? false }

    /// The message's TDLib content as JSON, for the media rows that read their own fields (stickers, files, polls…).
    public var contentJSON: String?
    public var content: TDObject? { contentJSON.flatMap(ContentCache.object) }

    /// The message this one replies to, when it is in the same chat.
    public var replyTo: Int64?
    /// TDLib's `reply_to` when there is more to it: a quote, or a message of another chat (MessageReply.swift).
    var replyJSON: String?
    /// `media_album_id`: messages sent together share it (nil outside albums).
    public var albumId: Int64?
    /// Optional in storage so messages kept before reactions existed still decode.
    private var reactionList: [Reaction]?
    public var reactions: [Reaction] {
        get { reactionList ?? [] }
        set { reactionList = newValue.isEmpty ? nil : newValue }
    }

    public struct Reaction: Equatable, Codable {
        public var emoji: String
        public var count: Int
        public var chosen: Bool
        public var senders: [Int64]
        /// A custom emoji reaction's id. Optional in storage.
        public var customEmojiId: Int64?
        /// The paid star reaction. Optional in storage.
        public var paid: Bool?

        /// The reaction as the picker names it: the emoji, or "custom:<custom emoji id>"; nil for the paid one.
        public var key: String? { paid == true ? nil : customEmojiId.map { "custom:\($0)" } ?? emoji }

        public init(emoji: String, count: Int, chosen: Bool, senders: [Int64]) {
            self.emoji = emoji
            self.count = count
            self.chosen = chosen
            self.senders = senders
        }

        static func list(_ info: TDObject?) -> [Reaction] {
            guard let items = info?.object("reactions")?.objects("reactions") else { return [] }
            return items.compactMap { item in
                let type = item.object("type")
                // A custom emoji reaction is "custom:<custom emoji id>", as in MessageReactions.
                let emoji = type?.type == "reactionTypeEmoji" ? type?.string("emoji") ?? "" : type?.type == "reactionTypePaid" ? "⭐" : "custom:\(type?.int("custom_emoji_id") ?? 0)"
                let senders = item.objects("recent_sender_ids").compactMap { $0.int("user_id") ?? $0.int("chat_id") }
                var reaction = Reaction(emoji: emoji, count: Int(item.int("total_count") ?? 0), chosen: item.bool("is_chosen"), senders: senders)
                reaction.customEmojiId = type?.type == "reactionTypeCustomEmoji" ? type?.int("custom_emoji_id") : nil
                reaction.paid = type?.type == "reactionTypePaid" ? true : nil
                return reaction
            }
        }
    }

    public var senderId: Int64 { senderUserId ?? senderChatId ?? 0 }

    /// TDLib's `is_channel_post`: every message in a broadcast channel. Optional in storage.
    public var channelPost: Bool?
    /// Which side the message is drawn on, as the Mac's `Message.isIncoming` (TelegramCore `effectivelyIncoming`):
    /// posts in a broadcast channel are always incoming, even in a channel you own (where TDLib says `is_outgoing`);
    /// in groups and private chats your own messages are outgoing.
    public var isIncoming: Bool { !isOutgoing || channelPost == true || listed == true }
    /// Set while the chat is drawn without bubbles: every message stands on the left.
    public var listed: Bool?
    /// Your own message that shows its delivery checks, on whichever side it stands.
    public var showsDelivery: Bool { isOutgoing && channelPost != true }

    /// A channel post's `interaction_info`: views, forwards and its discussion thread.
    public struct Channel: Equatable, Codable {
        public var views: Int
        public var forwards: Int
        /// `reply_info`: set when the channel has a discussion group.
        public var replies: Int?
        public var repliers: [Int64]
        public var hasUnreadReplies: Bool

        public init(views: Int, forwards: Int = 0, replies: Int? = nil, repliers: [Int64] = [], hasUnreadReplies: Bool = false) {
            self.views = views
            self.forwards = forwards
            self.replies = replies
            self.repliers = repliers
            self.hasUnreadReplies = hasUnreadReplies
        }

        static func make(_ info: TDObject?) -> Channel? {
            guard let info, info.fields["view_count"] != nil else { return nil }
            let reply = info.object("reply_info")
            let last = reply?.int("last_message_id") ?? 0, read = reply?.int("last_read_inbox_message_id") ?? 0
            return Channel(views: Int(info.int("view_count") ?? 0), forwards: Int(info.int("forward_count") ?? 0),
                           replies: reply.map { Int($0.int("reply_count") ?? 0) },
                           repliers: reply?.objects("recent_replier_ids").compactMap { $0.int("user_id") ?? $0.int("chat_id") } ?? [],
                           hasUnreadReplies: last > 0 && read > 0 && read < last)
        }
    }
    /// Views, forwards and comments of a channel post (nil elsewhere).
    public var channel: Channel?
    /// `author_signature`: the admin who posted, when the channel signs its posts.
    public var signature: String?
    /// Set for forwarded messages (MessageForward.swift).
    public var forward: Forward?
    /// The name of a sender without an account to look up (a hidden author in Saved Messages).
    public var senderName: String?

    /// What the user has not seen yet: a mention of them (or a reply to them), and new reactions to their message.
    /// Optional in storage. (branch mac6-reading)
    var unreadMention: Bool?
    var unreadReaction: Bool?
    public var hasUnreadMention: Bool { unreadMention ?? false }
    public var hasUnreadReaction: Bool { unreadReaction ?? false }
    /// The topic of the chat it is in (`topic_id`): a forum's, or a person's messages to a channel.
    public var topic: SendOptions.Topic?
    /// The post it suggests to a channel, and on what terms.
    public var suggestedPost: SuggestedPost?
    /// Set for photos and videos that destroy themselves (`selfDestruct`). Optional in storage, like the two below.
    var selfDestructTime: Int?
    /// `via_bot_user_id`: the inline bot the message was sent through.
    public var viaBotId: Int64?
    /// `effect_id`: the effect that plays over the chat when the message comes.
    public var effectId: Int64?
    /// The language a long message can be summed up in (summary_language_code); nil: it cannot.
    public var summaryLanguage: String?
    /// `fact_check`: what the country's fact checkers add under the text.
    public struct FactCheck: Equatable, Codable {
        public var text: String
        /// The formattedText as JSON, for its entities.
        public var entities: String?
        public var country: String
        public init?(_ value: TDObject?) {
            guard let value, let words = value.object("text"), let text = words.string("text"), !text.isEmpty else { return nil }
            self.text = text
            entities = words.objects("entities").isEmpty ? nil : words.json()
            country = value.string("country_code") ?? ""
        }
    }
    public var factCheck: FactCheck?
    /// Why sending failed (`messageSendingStateFailed`).
    public var failure: SendFailure?
    /// Gone after it is opened (`self_destruct_type`): a voice or round message played one time.
    public var isOnce: Bool { selfDestructTime != nil }

    /// The sender's tag in the group when they wrote it, and how many times they boosted it. Optional in storage.
    public var senderTag: String?
    public var senderBoosts: Int?
    /// Pinned in its chat (`is_pinned`): a pin stands before its time. Optional in storage.
    public var pinned: Bool?
    /// The Stars paid for it. Optional in storage.
    public var paidStars: Int64?

    /// `reply_markup` with buttons under the message (ReplyMarkup.swift). Optional in storage.
    public var markupJSON: String?

    public init(_ message: TDObject) {
        markupJSON = HistoryMessage.inlineMarkup(message.object("reply_markup"))
        unreadMention = message.bool("contains_unread_mention") ? true : nil
        unreadReaction = message.objects("unread_reactions").isEmpty ? nil : true
        failure = SendFailure(message.object("sending_state"))
        topic = SendOptions.Topic(message.object("topic_id"))
        suggestedPost = SuggestedPost(message.object("suggested_post_info"))
        selfDestructTime = HistoryMessage.selfDestructTime(message)
        pinned = message.bool("is_pinned") ? true : nil
        senderTag = message.string("sender_tag").flatMap { $0.isEmpty ? nil : $0 }
        senderBoosts = message.int("sender_boost_count").flatMap { $0 > 0 ? Int($0) : nil }
        paidStars = message.int("paid_message_star_count").flatMap { $0 > 0 ? $0 : nil }
        viaBotId = message.int("via_bot_user_id").flatMap { $0 == 0 ? nil : $0 }
        summaryLanguage = message.string("summary_language_code").flatMap { $0.isEmpty ? nil : $0 }
        effectId = message.int("effect_id").flatMap { $0 == 0 ? nil : $0 }
        factCheck = FactCheck(message.object("fact_check"))
        id = message.int("id") ?? 0
        chatId = message.int("chat_id") ?? 0
        date = Int(message.int("date") ?? 0)
        editDate = Int(message.int("edit_date") ?? 0)
        isOutgoing = message.bool("is_outgoing")
        let sender = message.object("sender_id")
        senderUserId = sender?.type == "messageSenderUser" ? sender?.int("user_id") : nil
        senderChatId = sender?.type == "messageSenderChat" ? sender?.int("chat_id") : nil
        switch message.object("sending_state")?.type {
        case "messageSendingStatePending": delivery = .pending
        case "messageSendingStateFailed": delivery = .failed
        default: delivery = .sent
        }
        let content = message.object("content")
        contentType = content?.type ?? ""
        text = MessagePreview.text(message)
        isService = HistoryMessage.serviceTypes.contains(contentType)
        deletedAt = nil
        edits = []
        photo = Photo(content)
        reactions = Reaction.list(message.object("interaction_info"))
        channelPost = message.bool("is_channel_post") ? true : nil
        channel = Channel.make(message.object("interaction_info"))
        signature = message.string("author_signature").flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        forward = Forward(message.object("forward_info"))
        contentJSON = content?.json()
        albumId = message.int("media_album_id").flatMap { $0 == 0 ? nil : $0 }
        formatted = HistoryMessage.textIsFormatted(content) ? true : nil
        if let reply = message.object("reply_to"), reply.type == "messageReplyToMessage" {
            let chat = reply.int("chat_id") ?? 0, here = chat == chatId || chat == 0 && reply.object("origin") == nil
            if here { replyTo = reply.int("message_id") }
            if !here || reply.object("quote") != nil { replyJSON = reply.json() }
        }
        if let content, contentType == "messageRichMessage" { setRich(content) }
    }

    static func textIsFormatted(_ content: TDObject?) -> Bool {
        guard let entities = content?.object("text")?.objects("entities") else { return false }
        return entities.contains { $0.object("type")?.type != "textEntityTypeCustomEmoji" }
    }

    static let serviceTypes = ServiceText.types
}

/// The messages of the chats the user looks at, kept from `getChatHistory` and TDLib's message updates.
/// With `keepsDeleted` (AlkuGram's "keep deleted messages") a message deleted for everyone stays, marked deleted;
/// with `keepsEdits` every edit appends the previous text to `edits`.
public final class HistoryStore {
    public private(set) var chats: [Int64: [HistoryMessage]] = [:]
    /// The id a message had before the server took it, by the one it has now: it is the same row in the chat.
    public private(set) var sentAs: [Int64: Int64] = [:]
    public var keepsDeleted = true
    public var keepsEdits = true
    /// Whether this message's edits and deletion are kept at all (AlkuGram leaves out bots' unless asked to keep them).
    public var tracks: (HistoryMessage) -> Bool = { _ in true }
    /// Called with the chat id after its messages changed.
    public var onChange: ((Int64) -> Void)?
    /// Where AlkuGram keeps deleted and edited messages between runs (TDLib forgets deleted ones).
    public var keptURL: URL?
    /// Messages kept by AlkuGram: deleted for everyone, or edited, by chat.
    private var kept: [Int64: [Int64: HistoryMessage]] = [:]
    /// Messages the user deleted here ("chat:id"): TDLib's deletion of them removes them instead of keeping them, as
    /// the Mac's own deleteMessagesInteractively removes a message rather than retaining it.
    private var forgotten: Set<String> = []

    public init(keptURL: URL? = nil) {
        self.keptURL = keptURL
        if let keptURL, let data = try? Data(contentsOf: keptURL),
           let list = try? JSONDecoder().decode([HistoryMessage].self, from: data) {
            for message in list { kept[message.chatId, default: [:]][message.id] = message }
        }
    }

    /// Secret chats (TDLib's ids are -2·10¹² and a 32-bit number): what is deleted or edited there is gone, as both sides
    /// expect, and nothing of them is written outside TDLib's encrypted database.
    public static func isSecret(_ chat: Int64) -> Bool { abs(chat + 2_000_000_000_000) <= 1 << 31 }

    /// Seals the kept messages once the database is encrypted: they are parts of its chats.
    private var keptKey: Data?
    private static let keptName = "AlkuGram kept messages"

    /// The account's database is open with this key: the kept messages move from their plain file into a sealed one.
    public func openKept(with databaseKey: Data) {
        guard let keptURL, !databaseKey.isEmpty else { return }
        let key = KeySeal.derive(databaseKey, for: Self.keptName), sealedURL = keptURL.appendingPathExtension("sealed")
        let sealed = (try? Data(contentsOf: sealedURL)).flatMap { KeySeal.open($0, with: key, name: Self.keptName) }
        for message in sealed.flatMap({ try? JSONDecoder().decode([HistoryMessage].self, from: $0) }) ?? [] where kept[message.chatId]?[message.id] == nil {
            kept[message.chatId, default: [:]][message.id] = message
        }
        keptKey = key
        if FileManager.default.fileExists(atPath: keptURL.path), writeKept() { try? FileManager.default.removeItem(at: keptURL) }
    }

    @discardableResult
    private func writeKept() -> Bool {
        guard let keptURL else { return false }
        let all = kept.values.flatMap(\.values).sorted { ($0.chatId, $0.id) < ($1.chatId, $1.id) }
        guard let data = try? JSONEncoder().encode(all) else { return false }
        if let keptKey {
            guard let sealed = KeySeal.seal(data, with: keptKey, name: Self.keptName) else { return false }
            return (try? SafeFile.write(sealed, to: keptURL.appendingPathExtension("sealed"))) != nil
        }
        return (try? SafeFile.write(data, to: keptURL)) != nil
    }

    /// Remembers what AlkuGram keeps in this chat and writes the file.
    private func keep(_ chat: Int64) {
        guard let list = chats[chat], !Self.isSecret(chat) else { return }
        for message in list where message.deletedAt != nil || !message.edits.isEmpty {
            kept[chat, default: [:]][message.id] = message
        }
        writeKept()
    }

    /// The user deleted these messages (Delete in the message menu or the selection bar): they leave the history and
    /// what AlkuGram kept of them, and TDLib's coming updateDeleteMessages for them is not kept as "deleted".
    public func forget(_ chat: Int64, _ ids: [Int64]) {
        let set = Set(ids)
        for id in ids { forgotten.insert("\(chat):\(id)") }
        if var list = chats[chat] {
            list.removeAll { set.contains($0.id) }
            chats[chat] = list
        }
        if kept[chat] != nil { for id in ids { kept[chat]?[id] = nil } }
        keep(chat)
        onChange?(chat)
    }

    /// Whether the user deleted the message in this client.
    public func wasDeletedHere(_ chat: Int64, _ id: Int64) -> Bool { forgotten.contains("\(chat):\(id)") }

    /// Drops all that is loaded of chats that were hidden, and what AlkuGram kept of them in its own file.
    func drop(_ hidden: Set<Int64>, kept forGood: Bool) {
        for chat in hidden where chats[chat] != nil { chats[chat] = nil }
        guard forGood, kept.keys.contains(where: hidden.contains) else { return }
        for chat in hidden { kept[chat] = nil }
        writeKept()
    }

    /// Brings back kept messages of a chat that TDLib no longer returns, within the loaded range.
    private func restoreKept(_ chat: Int64) {
        guard let saved = kept[chat], var list = chats[chat], let oldest = list.first?.id else { return }
        var changed = false
        for message in saved.values where message.id >= oldest {
            if let index = list.firstIndex(where: { $0.id == message.id }) {
                if list[index].edits.isEmpty, !message.edits.isEmpty { list[index].edits = message.edits; changed = true }
                if list[index].deletedAt == nil, message.deletedAt != nil { list[index].deletedAt = message.deletedAt; changed = true }
            } else {
                let index = list.firstIndex { $0.id > message.id } ?? list.endIndex
                list.insert(message, at: index)
                changed = true
            }
        }
        if changed { chats[chat] = list }
    }

    public func messages(_ chatId: Int64) -> [HistoryMessage] { chats[chatId] ?? [] }

    /// Records that a chat was loaded even if it has no messages, so new ones are kept.
    public func markLoaded(_ chatId: Int64) {
        if chats[chatId] == nil { chats[chatId] = [] }
        onChange?(chatId)
    }

    /// Adds messages from `getChatHistory` (any order); known ones are refreshed, keeping AlkuGram's extra state.
    public func insert(_ messages: [TDObject]) {
        var touched = Set<Int64>()
        for object in messages {
            let message = HistoryMessage(object)
            guard message.chatId != 0 else { continue }
            put(message)
            touched.insert(message.chatId)
        }
        for chat in touched { restoreKept(chat); onChange?(chat) }
    }

    /// The whole of a room's messages (QuickReplies): what is not among them is gone; nothing of a room is kept.
    public func setRoom(_ chat: Int64, _ messages: [TDObject]?) {
        guard TDRooms.contains(chat) else { return }
        chats[chat] = messages?.map(HistoryMessage.init).sorted { $0.id < $1.id }
        onChange?(chat)
    }

    public func apply(_ update: TDObject) {
        switch update.type {
        case "updateNewMessage":
            guard let message = update.object("message") else { return }
            let item = HistoryMessage(message)
            // Only chats that were opened keep a history here; the chat list has the rest.
            guard chats[item.chatId] != nil else { return }
            put(item)
            onChange?(item.chatId)
        case "updateMessageSendSucceeded":
            guard let message = update.object("message"), let old = update.int("old_message_id") else { return }
            let item = HistoryMessage(message)
            if item.id != old { sentAs[item.id] = sentAs[old] ?? old }
            guard var list = chats[item.chatId] else { return }
            list.removeAll { $0.id == old }
            chats[item.chatId] = list
            put(item)
            onChange?(item.chatId)
        case "updateMessageSendFailed":
            guard let message = update.object("message"), let old = update.int("old_message_id") else { return }
            let item = HistoryMessage(message)
            if item.id != old { sentAs[item.id] = sentAs[old] ?? old }
            guard var list = chats[item.chatId] else { return }
            list.removeAll { $0.id == old }
            chats[item.chatId] = list
            put(item)
            onChange?(item.chatId)
        case "updateMessageContent":
            guard let chat = update.int("chat_id"), let id = update.int("message_id"),
                  let content = update.object("new_content") else { return }
            change(chat, id) { message in
                let text = MessagePreview.text(TDObject("message", ["content": content.fields, "chat_id": chat, "is_outgoing": message.isOutgoing, "sender_id": ["@type": "messageSenderUser", "user_id": message.senderId] as [String: Any]]))
                if keepsEdits, !Self.isSecret(chat), tracks(message), content.type == message.contentType, text != message.text, !message.text.isEmpty { message.edits.append(message.text) }
                message.text = text
                message.setContent(content)
                message.formatted = HistoryMessage.textIsFormatted(content) ? true : nil
                if content.type == "messageRichMessage" { message.setRich(content) }
            }
        case "updateMessageInteractionInfo":
            guard let chat = update.int("chat_id"), let id = update.int("message_id") else { return }
            change(chat, id) {
                $0.reactions = HistoryMessage.Reaction.list(update.object("interaction_info"))
                $0.channel = HistoryMessage.Channel.make(update.object("interaction_info"))
            }
        case "updateMessageIsPinned":
            guard let chat = update.int("chat_id"), let id = update.int("message_id") else { return }
            change(chat, id) { $0.pinned = update.bool("is_pinned") ? true : nil }
        case "updateMessageFactCheck":
            guard let chat = update.int("chat_id"), let id = update.int("message_id") else { return }
            change(chat, id) { $0.factCheck = HistoryMessage.FactCheck(update.object("fact_check")) }
        case "updateMessageSuggestedPostInfo":
            guard let chat = update.int("chat_id"), let id = update.int("message_id") else { return }
            change(chat, id) { $0.suggestedPost = SuggestedPost(update.object("suggested_post_info")) }
        case "updateMessageMentionRead":
            guard let chat = update.int("chat_id"), let id = update.int("message_id") else { return }
            change(chat, id) { $0.unreadMention = nil }
        case "updateMessageUnreadReactions":
            guard let chat = update.int("chat_id"), let id = update.int("message_id") else { return }
            change(chat, id) { $0.unreadReaction = update.objects("unread_reactions").isEmpty ? nil : true }
        case "updateMessageContentOpened":
            guard let chat = update.int("chat_id"), let id = update.int("message_id") else { return }
            change(chat, id) { $0.openContent() }
        case "updateMessageEdited":
            guard let chat = update.int("chat_id"), let id = update.int("message_id") else { return }
            change(chat, id) {
                $0.editDate = Int(update.int("edit_date") ?? 0)
                $0.markupJSON = HistoryMessage.inlineMarkup(update.object("reply_markup"))
            }
        case "updateDeleteMessages":
            guard let chat = update.int("chat_id"), var list = chats[chat] else { return }
            let ids = Set((update.fields["message_ids"] as? [Any] ?? []).compactMap(HistoryStore.int64))
            // `from_cache` means TDLib only dropped its copy; `is_permanent` false means a temporary local id.
            let permanent = update.bool("is_permanent")
            let fromCache = update.bool("from_cache")
            guard !fromCache else { return }
            let own = ids.filter { forgotten.contains("\(chat):\($0)") }
            if !own.isEmpty { list.removeAll { own.contains($0.id) } }
            if keepsDeleted, permanent, !Self.isSecret(chat) {
                let now = Int(Date().timeIntervalSince1970)
                list.removeAll { ids.contains($0.id) && $0.deletedAt == nil && !tracks($0) }
                for index in list.indices where ids.contains(list[index].id) && list[index].deletedAt == nil {
                    list[index].deletedAt = now
                }
            } else {
                list.removeAll { ids.contains($0.id) }
            }
            chats[chat] = list
            keep(chat)
            onChange?(chat)
        default:
            break
        }
    }

    private func put(_ message: HistoryMessage) {
        var list = chats[message.chatId] ?? []
        if let index = list.firstIndex(where: { $0.id == message.id }) {
            var updated = message
            updated.deletedAt = list[index].deletedAt
            updated.edits = list[index].edits
            if keepsEdits, !Self.isSecret(message.chatId), tracks(list[index]), list[index].text != message.text, !list[index].text.isEmpty, message.editDate > list[index].editDate {
                updated.edits.append(list[index].text)
            }
            list[index] = updated
        } else {
            let index = list.firstIndex { $0.id > message.id } ?? list.endIndex
            list.insert(message, at: index)
        }
        chats[message.chatId] = list
    }

    /// The whole of a rich message of which only the beginning came (getFullRichMessage's answer).
    public func complete(_ chat: Int64, _ id: Int64, _ rich: TDObject) { change(chat, id) { $0.complete(rich) } }

    private func change(_ chat: Int64, _ id: Int64, _ body: (inout HistoryMessage) -> Void) {
        guard var list = chats[chat], let index = list.firstIndex(where: { $0.id == id }) else { return }
        body(&list[index])
        chats[chat] = list
        if !list[index].edits.isEmpty { keep(chat) }
        onChange?(chat)
    }

    static func int64(_ value: Any) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let text = value as? String { return Int64(text) }
        return nil
    }
}

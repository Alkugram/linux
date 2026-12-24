import Foundation
import TDClient

/// How a message is sent, beside what it says: every send path (text, media, stickers, GIFs, albums, inline results,
/// forwarding) takes one and turns it into TDLib's `topic_id`, `reply_to`, `options` (messageSendOptions) and, for
/// text, `link_preview_options`. The names are those of the pinned TDLib's td_api.tl.
public struct SendOptions: Equatable {
    /// A part of the replied message quoted in the reply. `position` counts UTF-16 units from the message's start;
    /// `entities` are TDLib `textEntity` objects (only the formatting a quote may keep).
    public struct Quote: Equatable {
        public var text: String
        public var position: Int
        public var entities: [TDObject]
        public init(_ text: String, position: Int, entities: [TDObject] = []) {
            self.text = text
            self.position = position
            self.entities = entities
        }

        /// A part of a message's text without the white space around it, with the formatting a quote keeps.
        public init(_ content: FormattedText, _ part: Range<Int>) {
            let whole = content.slice(part.lowerBound, part.upperBound), kept = whole.trimmed
            let lead = whole.text.utf16.prefix { Unicode.Scalar($0).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false }.count
            let runs = kept.runs.filter { [.bold, .italic, .underline, .strikethrough, .spoiler, .customEmoji, .date].contains($0.style.family) }
            self.init(kept.text, position: part.lowerBound + lead, entities: FormattedText(kept.text, runs: runs).entities)
        }

        public static func == (a: Quote, b: Quote) -> Bool {
            a.text == b.text && a.position == b.position && a.entities.map { $0.json() } == b.entities.map { $0.json() }
        }

        var td: [String: Any] {
            ["@type": "inputTextQuote", "position": position,
             "text": ["@type": "formattedText", "text": text, "entities": entities.map(\.fields)] as [String: Any]]
        }
    }

    public enum Reply: Equatable {
        /// A message. `chat` is set only when it is in another chat, or in another topic of this one
        /// (messageProperties.can_be_replied_in_another_chat); nil means the chat and topic the message goes to.
        case message(Int64, chat: Int64? = nil, quote: Quote? = nil)
        /// A story, answered in its poster's private chat.
        case story(Int, poster: Int64)

        /// From a draft's `reply_to`.
        init?(_ object: TDObject?) {
            guard let object, let id = object.int("message_id"), ["inputMessageReplyToMessage", "inputMessageReplyToExternalMessage"].contains(object.type) else { return nil }
            let quote = object.object("quote").map { quote in
                Quote(quote.object("text")?.string("text") ?? "", position: Int(quote.int("position") ?? 0), entities: quote.object("text")?.objects("entities") ?? [])
            }
            self = .message(id, chat: object.int("chat_id"), quote: quote?.text.isEmpty == true ? nil : quote)
        }

        var td: [String: Any] {
            switch self {
            case let .message(id, chat, quote):
                var fields: [String: Any] = ["@type": chat == nil ? "inputMessageReplyToMessage" : "inputMessageReplyToExternalMessage", "message_id": id]
                if let chat { fields["chat_id"] = chat }
                if let quote { fields["quote"] = quote.td }
                return fields
            case let .story(id, poster):
                return ["@type": "inputMessageReplyToStory", "story_poster_chat_id": poster, "story_id": id]
            }
        }
    }

    /// TDLib's MessageTopic: where in the chat the message goes.
    public enum Topic: Hashable, Codable {
        case thread(Int64)
        case forum(Int)
        case directMessages(Int64)
        case savedMessages(Int64)

        /// A message's or draft's `topic_id`.
        public init?(_ object: TDObject?) {
            switch object?.type {
            case "messageTopicThread": self = .thread(object?.int("message_thread_id") ?? 0)
            case "messageTopicForum": self = .forum(Int(object?.int("forum_topic_id") ?? 0))
            case "messageTopicDirectMessages": self = .directMessages(object?.int("direct_messages_chat_topic_id") ?? 0)
            case "messageTopicSavedMessages": self = .savedMessages(object?.int("saved_messages_topic_id") ?? 0)
            default: return nil
            }
        }

        public var td: [String: Any] {
            switch self {
            case .thread(let id): return ["@type": "messageTopicThread", "message_thread_id": id]
            case .forum(let id): return ["@type": "messageTopicForum", "forum_topic_id": id]
            case .directMessages(let id): return ["@type": "messageTopicDirectMessages", "direct_messages_chat_topic_id": id]
            case .savedMessages(let id): return ["@type": "messageTopicSavedMessages", "saved_messages_topic_id": id]
            }
        }
    }

    public enum Schedule: Equatable {
        /// At a date (at most 367 days ahead); `repeatEvery` seconds is Premium's repeated message, 0 for once.
        case at(Date, repeatEvery: Int = 0)
        /// When the other person is online (private chats only).
        case whenOnline

        public var td: [String: Any] {
            switch self {
            case let .at(date, period):
                return ["@type": "messageSchedulingStateSendAtDate", "send_date": Int(date.timeIntervalSince1970), "repeat_period": period]
            case .whenOnline: return ["@type": "messageSchedulingStateSendWhenOnline"]
            }
        }
    }

    /// TDLib's MessageSender.
    public enum Sender: Equatable {
        case user(Int64)
        case chat(Int64)

        public init?(_ object: TDObject?) {
            if let id = object?.int("user_id") { self = .user(id) } else if let id = object?.int("chat_id") { self = .chat(id) } else { return nil }
        }

        public var td: [String: Any] {
            switch self {
            case .user(let id): return ["@type": "messageSenderUser", "user_id": id]
            case .chat(let id): return ["@type": "messageSenderChat", "chat_id": id]
            }
        }
    }

    public struct LinkPreview: Equatable {
        public enum Size { case automatic, small, large }
        public var disabled: Bool
        /// The link shown; empty takes the text's first one. TDLib ignores `size` without it.
        public var url: String
        public var size: Size
        public var aboveText: Bool
        public init(disabled: Bool = false, url: String = "", size: Size = .automatic, aboveText: Bool = false) {
            self.disabled = disabled
            self.url = url
            self.size = size
            self.aboveText = aboveText
        }

        public var td: [String: Any] {
            ["@type": "linkPreviewOptions", "is_disabled": disabled, "url": url, "force_small_media": size == .small,
             "force_large_media": size == .large, "show_above_text": aboveText]
        }
    }

    /// The chat the reply and the topic belong to, set by the composer (`pane.sendOptions`). A message with these options
    /// goes there whatever chat the sender names: under a channel's post that is the discussion, never the channel.
    public var chat: Int64?
    public var reply: Reply?
    public var topic: Topic?
    public var schedule: Schedule?
    /// Send Without Sound.
    public var silent: Bool
    /// Who the message is from, in chats that let you choose. TDLib keeps this per chat, not per message: a change is
    /// sent first (setChatMessageSender) and stays for later messages, as in Telegram's own clients.
    public var sendAs: Sender?
    /// A message effect (private chats).
    public var effect: Int64
    /// Text messages only.
    public var linkPreview: LinkPreview?
    /// The Stars the user agreed to pay for each message (chats that charge for messages).
    public var paidStars: Int64
    /// The message suggests a post to the channel, on these terms (channel direct messages only; one message).
    public var suggestedPost: SuggestedPostTerms?
    /// The sticker's set moves to the front of the user's sets (Dynamic Pack Order).
    public var reordersSets = false

    public init(reply: Reply? = nil, topic: Topic? = nil, schedule: Schedule? = nil, silent: Bool = false, sendAs: Sender? = nil,
                effect: Int64 = 0, linkPreview: LinkPreview? = nil, paidStars: Int64 = 0) {
        self.reply = reply
        self.topic = topic
        self.schedule = schedule
        self.silent = silent
        self.sendAs = sendAs
        self.effect = effect
        self.linkPreview = linkPreview
        self.paidStars = paidStars
    }

    /// The same options for a message that follows the first one: no reply and no effect.
    public var following: SendOptions {
        var next = self
        next.reply = nil
        next.effect = 0
        // Chosen for the first one's link.
        if next.linkPreview?.disabled != true { next.linkPreview = nil }
        next.suggestedPost = nil
        return next
    }

    /// TDLib's messageSendOptions, nil when every option is the default.
    var td: [String: Any]? {
        var fields: [String: Any] = [:]
        if silent { fields["disable_notification"] = true }
        if let schedule { fields["scheduling_state"] = schedule.td }
        if effect != 0 { fields["effect_id"] = String(effect) }
        if paidStars != 0 { fields["paid_message_star_count"] = paidStars }
        if let suggestedPost { fields["suggested_post_info"] = suggestedPost.td }
        if reordersSets { fields["update_order_of_installed_sticker_sets"] = true }
        guard !fields.isEmpty else { return nil }
        fields["@type"] = "messageSendOptions"
        return fields
    }

    /// Adds `topic_id`, `reply_to` and `options` to a request that has them (sendMessage, sendMessageAlbum,
    /// sendInlineQueryResultMessage; forwardMessages has no `reply_to`).
    public func apply(to request: inout TDObject) {
        if let topic { request["topic_id"] = topic.td }
        if let reply, request.type != "forwardMessages" { request["reply_to"] = reply.td }
        if let options = td { request["options"] = options }
    }

    // MARK: Requests

    /// `sendMessage` for an InputMessageContent.
    public func message(_ content: [String: Any], to chatId: Int64) -> TDObject {
        var content = content
        if let linkPreview, content["@type"] as? String == "inputMessageText" { content["link_preview_options"] = linkPreview.td }
        var request = TDObject("sendMessage", ["chat_id": chat ?? chatId, "input_message_content": content])
        apply(to: &request)
        return request
    }

    /// `sendMessageAlbum` for 2 to 10 InputMessageContents.
    public func album(_ contents: [[String: Any]], to chatId: Int64) -> TDObject {
        var request = TDObject("sendMessageAlbum", ["chat_id": chat ?? chatId, "input_message_contents": contents])
        apply(to: &request)
        return request
    }

    /// `forwardMessages`, at most 100 to a request, ids increasing as TDLib wants them. An effect goes only with a
    /// single message.
    public func forward(_ ids: [Int64], from source: Int64, to chatId: Int64, asCopy: Bool = false, removeCaption: Bool = false) -> [TDObject] {
        // What is said in a secret chat stays in it.
        guard !HistoryStore.isSecret(source) else { return [] }
        let sorted = Array(Set(ids)).sorted()
        var options = self
        if sorted.count != 1 { options.effect = 0 }
        return stride(from: 0, to: sorted.count, by: 100).map { start in
            var request = TDObject("forwardMessages", [
                "chat_id": chatId, "from_chat_id": source, "message_ids": Array(sorted[start..<min(start + 100, sorted.count)]),
                "send_copy": asCopy, "remove_caption": removeCaption,
            ])
            options.apply(to: &request)
            return request
        }
    }
}

/// The send paths. Nothing here runs unless the user acts; TDLib answers with the pending message, then
/// updateMessageSendSucceeded or updateMessageSendFailed. An error goes to `onError` and to `completion`.
extension Account {
    public typealias SendCompletion = (Result<TDObject, TDError>) -> Void

    /// A plain text message (`entities`: TDLib textEntity objects).
    public func sendText(_ text: String, entities: [TDObject] = [], to chatId: Int64, options: SendOptions = SendOptions(), completion: SendCompletion? = nil) {
        var formatted: [String: Any] = ["@type": "formattedText", "text": text]
        if !entities.isEmpty { formatted["entities"] = entities.map(\.fields) }
        send(content: ["@type": "inputMessageText", "text": formatted], to: chatId, options: options, completion: completion)
    }

    /// A text of nothing but one of the dice emoji goes as dice (SenderController.enqueue), but not into a secret chat.
    public func rolled(_ content: [String: Any], to chatId: Int64) -> [String: Any] {
        guard content["@type"] as? String == "inputMessageText", !HistoryStore.isSecret(chatId), store.chats[chatId]?.type != "chatTypeSecret",
              let text = content["text"] as? [String: Any], (text["entities"] as? [Any] ?? []).isEmpty, let said = text["text"] as? String else { return content }
        func bare(_ emoji: String) -> String { String(String.UnicodeScalarView(emoji.unicodeScalars.filter { $0.value != 0xFE0F })) }
        guard let emoji = store.diceEmojis.first(where: { bare($0) == bare(said) }) else { return content }
        return ["@type": "inputMessageDice", "emoji": emoji]
    }

    /// Any InputMessageContent: media, a sticker, a GIF, a poll, …
    public func send(content: [String: Any], to chatId: Int64, options: SendOptions = SendOptions(), completion: SendCompletion? = nil) {
        perform([options.message(content, to: chatId)], chatId: options.chat ?? chatId, sendAs: options.sendAs, completion: completion)
    }

    /// 2 to 10 photos and videos, or files, or songs, as one album.
    public func sendAlbum(_ contents: [[String: Any]], to chatId: Int64, options: SendOptions = SendOptions(), completion: SendCompletion? = nil) {
        perform([options.album(contents, to: chatId)], chatId: options.chat ?? chatId, sendAs: options.sendAs, completion: completion)
    }

    /// Forwards to each chat, the comment sent first as its own message (the Mac's ShareModal does the same).
    /// `options.topic` and `sendAs` belong to one chat: use them with a single target. `asCopy` hides who wrote the
    /// messages; `removeCaption` works only with it (TDLib), as on the Mac.
    public func forwardMessages(_ ids: [Int64], from chatId: Int64, to targets: [Int64], comment: String = "",
                                asCopy: Bool = false, removeCaption: Bool = false,
                                options: SendOptions = SendOptions(), completion: SendCompletion? = nil) {
        guard !HistoryStore.isSecret(chatId) else {
            completion?(.failure(TDError(code: 400, message: "Messages of a secret chat can't be forwarded")))
            return
        }
        // A quick reply's messages stay there, and so does the comment to them.
        guard !TDRooms.contains(chatId) else { completion?(.failure(TDError(code: 400, message: "Quick replies can't be forwarded"))); return }
        let text = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        for target in targets {
            // Forwards go where they are sent; another chat's topic and reply stay behind.
            var options = options
            if let chat = options.chat, chat != target { options.topic = nil; options.reply = nil }
            options.chat = nil
            var requests = options.forward(ids, from: chatId, to: target, asCopy: asCopy, removeCaption: removeCaption)
            if !text.isEmpty {
                requests.insert(options.following.message(["@type": "inputMessageText", "text": ["@type": "formattedText", "text": text]], to: target), at: 0)
            }
            perform(requests, chatId: target, sendAs: options.sendAs, completion: completion)
        }
    }

    /// Sends requests in order, after choosing the chat's sender when it is another one than now.
    private func perform(_ requests: [TDObject], chatId: Int64, sendAs: SendOptions.Sender?, completion: SendCompletion?) {
        let requests = requests.map { guarded($0, to: chatId) }
        let answer: (TDObject, TDObject) -> Void = { [weak self] request, result in
            self?.reportError(result)
            self?.forwardSources.sent(request, result)
            if result.type == "error" {
                completion?(.failure(TDError(code: result.int("code") ?? 0, message: result.string("message") ?? "")))
            } else {
                completion?(.success(result))
            }
        }
        guard let sendAs, SendOptions.Sender(store.chats[chatId]?.raw.object("message_sender_id")) != sendAs else {
            for request in requests { client.send(request) { answer(request, $0) } }
            return
        }
        client.send(TDObject("setChatMessageSender", ["chat_id": chatId, "message_sender_id": sendAs.td])) { [client] result in
            // Sending as someone else than chosen would be worse than not sending.
            if result.type == "error" { answer(TDObject("setChatMessageSender"), result); return }
            for request in requests { client.send(request) { answer(request, $0) } }
        }
    }
}

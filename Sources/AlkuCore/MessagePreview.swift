import Foundation
import TDClient

public enum MessagePreview {
    /// Looks up one of Telegram for macOS's strings by key (the app sets it to its `Strings`); the English text otherwise.
    public static var localize: (_ key: String, _ english: String) -> String {
        get { ServiceText.context.localize }
        set { ServiceText.context.localize = newValue }
    }

    /// A one-line description of a message's content for the chat list and logs, in the Mac's chat list words.
    public static func text(_ message: TDObject?) -> String {
        guard let content = message?.object("content") else { return "" }
        let l = localize
        switch content.type {
        case "messageText": return content.object("text")?.string("text") ?? ""
        case "messagePhoto": return caption(content, l("VoiceOver.Chat.Photo", "Photo"))
        case "messageVideo": return caption(content, l("Chat.List.Video", "Video"))
        case "messageDocument": return caption(content, content.object("document")?.string("file_name") ?? l("VoiceOver.Chat.File", "File"))
        case "messageAudio": return caption(content, l("PeerMedia.Music", "Music"))
        case "messageVoiceNote": return caption(content, l("Chat.List.Voice", "Voice Message"))
        case "messageVideoNote": return l("Chat.List.InstantVideo", "Video message")
        case "messageSticker": return l("Chat.List.Sticker", "%@ Sticker").replacingOccurrences(of: "%@", with: content.object("sticker")?.string("emoji") ?? "")
        case "messageAnimation": return caption(content, l("Chat.List.GIF", "GIF"))
        case "messageLocation", "messageLiveLocation", "messageVenue": return l("Chat.List.Map", "Location")
        case "messageContact": return l("Chat.List.Contact", "Contact")
        case "messagePoll": return "📊 " + (content.object("poll")?.object("question")?.string("text") ?? l("Chat.Poll.Type.Public", "Poll"))
        case "messageChecklist": return "☑️ " + (content.object("list")?.object("title")?.string("text") ?? "")
        case "messageAnimatedEmoji", "messageDice": return content.string("emoji") ?? ""
        case "messageStakeDice": return "🎲"
        case "messageGame": return "🎮 " + (content.object("game")?.string("title") ?? "")
        case "messageInvoice": return content.object("product_info")?.string("title") ?? ""
        case "messagePaidMedia":
            let media = content.objects("media"), videos = media.contains { $0.type == "paidMediaVideo" || ($0.int("duration") ?? 0) > 0 }
            let words = ServiceText.context.plural(videos ? "Chat.List.Video1" : "Chat.List.Photo1", videos ? "Video" : "Photo", media.count).replacingOccurrences(of: "%d", with: "\(media.count)")
            return caption(content, words)
        case "messageGiveaway": return l("Message.GiveawayStarted", "Channel started a giveaway")
        case "messageGiveawayWinners": return l("Message.GiveawayResult", "Giveaway Result")
        case "messageStory":
            guard content.bool("via_mention") else { return l("ChatList.Story", "Story") }
            let author = message?.bool("is_outgoing") == true ? nil : message?.object("sender_id")?.int("user_id")
            let peer = (author ?? message?.int("chat_id").map { ServiceText.context.store?.chats[$0]?.userId ?? $0 }).map { ServiceText.context.name($0, short: true) } ?? ""
            return (message?.bool("is_outgoing") == true ? l("Chat.Service.StoryMentioned.You", "You mentioned %@ in a story") : l("Chat.Service.StoryMentioned", "%@ mentioned you in a story"))
                .replacingOccurrences(of: "%@", with: peer)
        case "messageCall", "messageGroupCall": return call(content, outgoing: message?.bool("is_outgoing") ?? false)
        case "messageWidget": return caption(content, l("TextUtils.Widget", "Widget"))
        case "messageRichMessage": return richText(content.object("message")).flatMap { $0.isEmpty ? nil : $0 } ?? l("ChatList.UnsupportedMessage", "Message is not supported")
        default:
            // Never TDLib's own name of the type: a new kind of message is "not supported".
            return message.flatMap(ServiceText.string) ?? l("ChatList.UnsupportedMessage", "Message is not supported")
        }
    }

    /// "Outgoing Call (0:32)", "Missed Call", "Canceled Video Call"…
    static func call(_ content: TDObject, outgoing: Bool) -> String {
        let l = localize, duration = Int(content.int("duration") ?? 0)
        if content.type == "messageGroupCall" {
            if content.bool("was_missed") { return outgoing ? l("Chat.Service.CancelledGroupCall", "Cancelled Group Call") : l("Chat.Service.MissedGroupCall", "Missed Group Call") }
            return outgoing ? l("Chat.Service.OutgoingGroupCall", "Outgoing Group Call") : l("Chat.Service.IncomingGroupCall", "Incoming Group Call")
        }
        let kind = content.bool("is_video") ? "VideoCall" : "Call", words = content.bool("is_video") ? "Video Call" : "Call"
        if duration > 0 {
            return l("ChatList.Service.\(kind).\(outgoing ? "outgoing" : "incoming")", "\(outgoing ? "Outgoing" : "Incoming") \(words) (%@)")
                .replacingOccurrences(of: "%@", with: ServiceText.duration(duration))
        }
        let declined = content.object("discard_reason")?.type == "callDiscardReasonDeclined"
        return outgoing || declined ? l("ChatList.Service.\(kind).Cancelled", "Canceled \(words)") : l("ChatList.Service.\(kind).Missed", "Missed \(words)")
    }

    /// The plain words of a rich message's blocks, in order.
    static func richText(_ value: TDObject?) -> String? { value.flatMap { RichMessage.formatted($0).string("text") } }

    private static func caption(_ content: TDObject, _ kind: String) -> String {
        let caption = content.object("caption")?.string("text") ?? ""
        return caption.isEmpty ? kind : caption
    }
}

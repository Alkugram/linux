import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The text and picture of a bot's empty chat (ChatEmptyPeerItem.applyBotInfo).
public enum BotDescriptionText {
    public static func text(_ info: TDObject, user: TDObject?, strings: Strings) -> String {
        let status = user?.object("verification_status")
        if status?.bool("is_scam") == true { return strings("PeerInfo.ScamWarning", fallback: "Warning: Many users reported this account as a scam or a fake account.") }
        if status?.bool("is_fake") == true { return strings("PeerInfo.FakeWarning", fallback: "Warning: Many users reported that this account impersonates a famous person or organization.") }
        for key in ["description", "short_description"] {
            if let text = info.string(key), !text.isEmpty { return text }
        }
        return strings("Chat.EmptyChat", fallback: "No messages here yet")
    }

    /// The addresses and user names in the text as links; the rest of what TDLib finds stays plain.
    public static func spans(_ text: String, _ entities: [TDObject]) -> [Value] {
        let units = Array(text.utf16)
        var spans: [Value] = [], at = 0
        func part(_ from: Int, _ to: Int) -> String { String(decoding: units[from..<to], as: UTF16.self) }
        for entity in entities.sorted(by: { ($0.int("offset") ?? 0) < ($1.int("offset") ?? 0) }) {
            let from = Int(entity.int("offset") ?? 0), to = from + Int(entity.int("length") ?? 0)
            guard from >= at, from < to, to <= units.count else { continue }
            let word = part(from, to), link: String
            switch entity.object("type")?.type {
            case "textEntityTypeUrl": link = word.contains("://") ? word : "https://" + word
            case "textEntityTypeMention": link = "https://t.me/" + word.dropFirst()
            default: continue
            }
            if at < from { spans.append(.record(["text": .string(part(at, from))])) }
            spans.append(.record(["text": .string(word), "link": .string(link)]))
            at = to
        }
        if at < units.count { spans.append(.record(["text": .string(part(at, units.count))])) }
        return spans
    }

    /// The picture's file and size.
    public static func picture(_ info: TDObject) -> (file: TDObject, width: Double, height: Double)? {
        if let thumbnail = info.object("animation")?.object("thumbnail"), let file = thumbnail.object("file") {
            return (file, Double(thumbnail.int("width") ?? 0), Double(thumbnail.int("height") ?? 0))
        }
        let sizes = info.object("photo")?.objects("sizes") ?? []
        guard let best = sizes.first(where: { ($0.int("width") ?? 0) >= 600 }) ?? sizes.last, let file = best.object("photo") else { return nil }
        return (file, Double(best.int("width") ?? 0), Double(best.int("height") ?? 0))
    }
}

extension ChatPaneLibrary {
    /// The open chat is with a bot and has no messages.
    public var isEmptyBotChat: Bool {
        guard let id = writeChatId, place == nil, let chat = account.store.chats[id] else { return false }
        return isUnstartedBot(chat)
    }

    /// Start with a parameter, from a link or an inline bot's button: the Start bar shows, and nothing is sent before
    /// its click.
    public func prepareStart(_ chat: Int64, parameter: String) {
        pendingStart = (chat, parameter)
        update()
        onLayout?()
    }
}

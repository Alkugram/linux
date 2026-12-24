import AlkuCore
import Foundation
import TDClient

/// Which messages a read or a search wants.
struct McpFilter {
    static let types = ["text", "photo", "video", "voice", "audio", "file", "link", "sticker", "poll"]
    static let searchTypes = ["photo", "video", "file", "link", "voice", "music", "gif", "poll", "pinned"]
    static let tdFilters = ["photo": "searchMessagesFilterPhoto", "video": "searchMessagesFilterVideo", "file": "searchMessagesFilterDocument", "link": "searchMessagesFilterUrl", "voice": "searchMessagesFilterVoiceNote",
                            "music": "searchMessagesFilterAudio", "gif": "searchMessagesFilterAnimation", "poll": "searchMessagesFilterPoll", "pinned": "searchMessagesFilterPinned"]

    var types: Set<String> = []
    /// Seconds since 1970: from `since` on, before `until`.
    var since: Int64?, until: Int64?
    var isOutgoing: Bool?
    /// The sender: a user or a channel.
    var from: Int64?
    /// Only forwards, or none; of `source` alone when it is set.
    var forwarded: Bool?
    var source: Int64?

    var isEmpty: Bool { types.isEmpty && since == nil && until == nil && isOutgoing == nil && from == nil && forwarded == nil }

    func matches(_ message: TDObject, me: Int64?) -> Bool {
        let date = message.int("date") ?? 0
        if let since, date < since { return false }
        if let until, date >= until { return false }
        if let isOutgoing, message.bool("is_outgoing") != isOutgoing { return false }
        let sender = message.object("sender_id")
        if let from, (sender?.int("user_id") ?? sender?.int("chat_id")) != from { return false }
        if let forwarded {
            let origin = message.object("forward_info")?.object("origin")
            let isForward = origin != nil && (source == nil || [origin?.int("sender_user_id"), origin?.int("sender_chat_id"), origin?.int("chat_id")].contains(source))
            if isForward != forwarded { return false }
        }
        return types.isEmpty || !types.isDisjoint(with: Self.types(of: message))
    }

    static func types(of message: TDObject) -> Set<String> {
        guard let content = message.object("content") else { return [] }
        var result: Set<String> = []
        switch content.type {
        case "messageText", "messageAnimatedEmoji", "messageRichMessage": result = ["text"]
        case "messagePhoto": result = ["photo"]
        case "messageVideo", "messageVideoNote", "messageAnimation": result = ["video"]
        case "messageVoiceNote": result = ["voice"]
        case "messageAudio": result = ["audio"]
        case "messageDocument": result = ["file"]
        case "messageSticker": result = ["sticker"]
        case "messagePoll": result = ["poll"]
        default: break
        }
        let entities = (content.object("text") ?? content.object("caption"))?.objects("entities") ?? []
        if entities.contains(where: { ["textEntityTypeUrl", "textEntityTypeTextUrl"].contains($0.object("type")?.type ?? "") }) { result.insert("link") }
        return result
    }

    /// A message in words: its text, or what it is with its caption. Addresses hidden behind words are written out.
    static func text(_ message: TDObject) -> String {
        guard let content = message.object("content") else { return "" }
        let formatted = content.object("text") ?? content.object("caption")
        var words = formatted?.string("text") ?? ""
        let kind = types(of: message)
        if content.type != "messageText" {
            let name = kind.subtracting(["link", "text"]).first
            let preview = MessagePreview.text(message)
            words = name == nil || name == "poll" || name == "sticker" ? preview : words.isEmpty || words == preview ? "[\(name!)] \(words.isEmpty ? preview : words)" : "[\(name!)] \(words)"
        }
        let hidden = (formatted?.objects("entities") ?? []).compactMap { $0.object("type")?.type == "textEntityTypeTextUrl" ? $0.object("type")?.string("url") : nil }
        return hidden.isEmpty ? words : words + "\n[links: \(hidden.joined(separator: " "))]"
    }
}

enum McpDates {
    static func text(_ date: Int64) -> String { ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(date))) }

    /// "2026-03-03", "2026-03-03T10:00", "…:00Z", "…+03:00"; without a zone in the given one.
    static func date(_ text: String, zone: TimeZone) -> (date: Date, isDay: Bool)? {
        let formatter = ISO8601DateFormatter()
        for options in [ISO8601DateFormatter.Options.withInternetDateTime, [.withInternetDateTime, .withFractionalSeconds]] {
            formatter.formatOptions = options
            if let date = formatter.date(from: text) { return (date, false) }
        }
        let plain = DateFormatter()
        plain.locale = Locale(identifier: "en_US_POSIX")
        plain.timeZone = zone
        plain.isLenient = false
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            plain.dateFormat = format
            if let date = plain.date(from: text) { return (date, format == "yyyy-MM-dd") }
        }
        return nil
    }

    private static func seconds(_ date: Date) -> Int64? {
        let value = date.timeIntervalSince1970
        return value > 0 && value < Double(Int32.max) ? Int64(value) : nil
    }

    /// `since` and `until`: a date (midnight UTC), a time, or "24h" ago.
    static func moment(_ text: String, now: Date = Date()) -> Int64? {
        let units: [Character: Double] = ["m": 60, "h": 3600, "d": 86400, "w": 604_800]
        if let unit = text.last.flatMap({ units[$0] }), let count = Double(text.dropLast()), count >= 0, count < 1e6 { return max(1, Int64(now.timeIntervalSince1970 - count * unit)) }
        return date(text, zone: TimeZone(identifier: "UTC") ?? .current).flatMap { seconds($0.date) }
    }

    /// The last second of a day in the user's zone, or a time as it is.
    static func endOfDay(_ text: String) -> Int64? {
        guard let found = date(text, zone: .current) else { return nil }
        guard found.isDay else { return seconds(found.date) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar.date(byAdding: .day, value: 1, to: found.date).flatMap(seconds).map { $0 - 1 }
    }
}

/// A t.me link of a chat.
enum McpLink {
    case chat(Int64), name(String), other

    init?(_ text: String) {
        let lower = text.lowercased()
        guard let prefix = ["https://t.me/", "http://t.me/", "t.me/", "https://telegram.me/", "http://telegram.me/", "telegram.me/", "tg://resolve?domain="].first(where: lower.hasPrefix) else {
            guard lower.hasPrefix("tg:") || lower.contains("://") else { return nil }
            self = .other
            return
        }
        let parts = text.dropFirst(prefix.count).split(whereSeparator: { "/?&#".contains($0) }).map(String.init)
        if parts.first?.lowercased() == "c", parts.count > 1, let id = Int64("-100" + parts[1]) { self = .chat(id); return }
        guard let name = parts.first, name.range(of: "^[A-Za-z0-9_]{2,32}$", options: .regularExpression) != nil, !["joinchat", "addstickers", "share", "s", "addlist"].contains(name.lowercased()) else { self = .other; return }
        self = .name(name)
    }
}

/// Finding a chat by its title, as the Mac's AgentChatTitleMatch does: the exact title, then without signs, then its beginning,
/// then a part of it.
enum McpTitles {
    static func plain(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func candidates(_ reference: String, among chats: [(id: Int64, title: String)]) -> [Int64] {
        let title = plain(reference), compact = title.filter { $0.isLetter || $0.isNumber }
        var seen = Set<Int64>()
        let entries = chats.filter { seen.insert($0.id).inserted }.map { (id: $0.id, title: plain($0.title)) }
        var tests: [(String) -> Bool] = [{ $0 == title }]
        if !compact.isEmpty { tests.append { $0.filter { $0.isLetter || $0.isNumber } == compact } }
        if compact.count >= 3 { tests += [{ $0.hasPrefix(title) }, { $0.contains(title) }] }
        for test in tests {
            let found = entries.filter { test($0.title) }
            if !found.isEmpty { return found.map(\.id) }
        }
        return []
    }
}

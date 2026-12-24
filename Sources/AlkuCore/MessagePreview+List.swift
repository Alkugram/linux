import Foundation
import TDClient

/// A message's words in the chat list, as the Mac's `chatListText` and `pullText` make them: spoilers hidden, a sign
/// before the caption of a file or voice message, and the entities the list still draws.
extension MessagePreview {
    public struct Words: Equatable {
        public var text: String
        /// Entities of `text` before `shift` was put in front of it, in UTF-16 units.
        public var entities: [TDObject]
        public var shift: Int

        public init(text: String, entities: [TDObject] = [], shift: Int = 0) { (self.text, self.entities, self.shift) = (text, entities, shift) }

        public static func == (a: Words, b: Words) -> Bool { a.text == b.text && a.shift == b.shift && a.entities.count == b.entities.count }
    }

    /// `messages`: one message, or an album's in their order. `reveal` may put other words in place of the text's own
    /// (AlkuGram's hidden messages).
    public static func words(_ messages: [TDObject], isPrivate: Bool = false, reveal: (String) -> String = { $0 }) -> Words {
        guard let message = messages.first(where: { !($0.object("content")?.object("caption")?.string("text") ?? "").isEmpty }) ?? messages.first,
              let content = message.object("content") else { return Words(text: "") }
        let l = localize
        func plain(_ text: String) -> Words { trimmed(Words(text: text)) }
        func own(_ formatted: TDObject?, _ sign: String = "") -> Words {
            let source = formatted?.string("text") ?? "", entities = formatted?.objects("entities") ?? []
            let shown = reveal(source)
            guard shown == source else { return plain(sign + shown) }
            return trimmed(Words(text: sign + masked(source, entities), entities: entities, shift: sign.utf16.count))
        }
        /// A caption with its sign, or what the message is.
        func caption(_ kind: @autoclosure () -> String, _ sign: String = "") -> Words {
            let caption = content.object("caption")
            return (caption?.string("text") ?? "").isEmpty ? plain(kind()) : own(caption, sign)
        }
        let count = messages.count
        func counted(_ key: String, _ english: String, _ single: String) -> String {
            count == 1 ? l(key + "_one", l(single, english)).replacingOccurrences(of: "%d", with: "1") : ServiceText.context.plural(key, "%d \(english)s", count).replacingOccurrences(of: "%d", with: "\(count)")
        }
        // Pictures that delete themselves within a minute of being opened, in chats with one person.
        let destructs = isPrivate && (message.object("self_destruct_type")?.int("self_destruct_time").map { $0 < 60 } ?? (message.object("self_destruct_type") != nil))
        switch content.type {
        case "messageText": return own(content.object("text"))
        case "messagePhoto":
            if destructs { return plain(l("ChatList.Service.DestructingPhoto", "self-destructing photo")) }
            return caption(count == 1 && content.object("video") != nil ? l("ChatList.LivePhoto", "Live Photo") : counted("Chat.List.Photo1", "Photo", "Chat.List.Photo"))
        case "messageVideo":
            if destructs { return plain(l("ChatList.Service.DestructingVideo", "self-destructing video")) }
            return caption(counted("Chat.List.Video1", "Video", "Chat.List.Video"))
        case "messageAnimation":
            let gif = l("Chat.List.GIF", "GIF")
            return caption(gif, gif + ", ")
        case "messageVoiceNote": return caption(text(message), "🎤 ")
        case "messageAudio":
            let audio = content.object("audio"), title = audio?.string("title") ?? "", performer = audio?.string("performer") ?? ""
            return plain("🎵 " + (title.isEmpty && performer.isEmpty ? audio?.string("file_name") ?? "" : title + " - " + performer))
        case "messageDocument":
            // A picture sent as a file has no sign: its thumbnail tells.
            let isPicture = content.object("document")?.string("mime_type")?.hasPrefix("image/") == true
            return caption(text(message), isPicture ? "" : "📎 ")
        case "messagePoll": return own(content.object("poll")?.object("question"), "📊 ")
        case "messageChecklist": return own(content.object("list")?.object("title"), "☑️ ")
        case "messagePaidMedia", "messageWidget": return caption(text(message))
        default: return plain(text(message))
        }
    }

    /// The text without the spaces and line breaks at its ends, in one line, at most two of the Mac's preview lines.
    private static func trimmed(_ words: Words) -> Words {
        var words = words
        var text = Substring(words.text)
        while let first = text.first, first.isWhitespace { words.shift -= String(first).utf16.count; text.removeFirst() }
        if text.count > 800 { text = text.prefix(800) }
        while let last = text.last, last.isWhitespace { text.removeLast() }
        words.text = text.replacingOccurrences(of: "\n", with: " ")
        return words
    }

    /// `String.spoiler`: every unit under a spoiler becomes a Braille pattern.
    public static func masked(_ text: String, _ entities: [TDObject]) -> String {
        let spoilers = entities.filter { $0.object("type")?.type == "textEntityTypeSpoiler" }
        guard !spoilers.isEmpty else { return text }
        var units = Array(text.utf16)
        for entity in spoilers {
            let from = max(0, Int(entity.int("offset") ?? 0)), to = min(units.count, from + max(0, Int(entity.int("length") ?? 0)))
            guard from < to else { continue }
            for i in from..<to { units[i] = spoilerCharacters[Int(units[i]) % spoilerCharacters.count] }
        }
        return String(decoding: units, as: UTF16.self)
    }

    private static let spoilerCharacters = Array("⠁⠂⠄⠈⠐⠠⡀⢀⠃⠅⠆⠉⠊⠌⠑⠒⠔⠘⠡⠢⠤⠨⠰⡁⡂⡄⡈⡐⡠⢁⢂⢄⢈⢐⢠⣀⠇⠋⠍⠎⠓⠕⠖⠙⠚⠜⠣⠥⠦⠩⠪⠬⠱⠲⠴⠸⡃⡅⡆⡉⡊⡌⡑⡒⡔⡘⡡⡢⡤⡨⡰⢃⢅⢆⢉⢊⢌⢑⢒⢔⢘⢡⢢⢤⢨⢰⣁⣂⣄⣈⣐⣠⠏⠗⠛⠝⠞⠧⠫⠭⠮⠳⠵⠶⠹⠺⠼⡇⡋⡍⡎⡓⡕⡖⡙⡚⡜⡣⡥⡦⡩⡪⡬⡱⡲⡴⡸⢇⢋⢍⢎⢓⢕⢖⢙⢚⢜⢣⢥⢦⢩⢪⢬⢱⢲⢴⢸⣃⣅⣆⣉⣊⣌⣑⣒⣔⣘⣡⣢⣤⣨⣰⠟⠯⠷⠻⠽⠾⡏⡗⡛⡝⡞⡧⡫⡭⡮⡳⡵⡶⡹⡺⡼⢏⢗⢛⢝⢞⢧⢫⢭⢮⢳⢵⢶⢹⢺⢼⣇⣋⣍⣎⣓⣕⣖⣙⣚⣜⣣⣥⣦⣩⣪⣬⣱⣲⣴⣸⠿⡟⡯⡷⡻⡽⡾⢟⢯⢷⢻⢽⢾⣏⣗⣛⣝⣞⣧⣫⣭⣮⣳⣵⣶⣹⣺⣼⡿⢿⣟⣯⣷⣻⣽⣾⣿".utf16)
}

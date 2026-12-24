import Foundation
import TDClient

extension HistoryMessage {
    /// Gives the message other content, with what is kept of it.
    mutating func setContent(_ content: TDObject) {
        contentType = content.type
        contentJSON = content.json()
        photo = Photo(content)
        isService = HistoryMessage.serviceTypes.contains(content.type)
    }

    /// The message with another text or caption (its translation), for drawing.
    public func withText(_ formatted: TDObject) -> HistoryMessage {
        guard var fields = content?.fields else { return self }
        let key = fields["text"] is [String: Any] ? "text" : "caption"
        guard fields[key] is [String: Any] else { return self }
        fields[key] = formatted.fields
        var copy = self
        copy.setContent(TDObject(fields))
        copy.text = formatted.string("text") ?? text
        copy.formatted = HistoryMessage.textIsFormatted(TDObject(fields)) ? true : nil
        return copy
    }

    /// The text or caption with its entities, when the message has one.
    public var formattedText: TDObject? {
        guard let content, let text = content.object("text") ?? content.object("caption"), text.string("text")?.isEmpty == false else { return nil }
        return text
    }

    /// Photos and videos that destroy themselves: 0 for "view once", else the seconds they stay after being opened.
    public var selfDestruct: Int? { selfDestructTime }

    static func selfDestructTime(_ message: TDObject) -> Int? {
        switch message.object("self_destruct_type")?.type {
        case "messageSelfDestructTypeTimer": return Int(message.object("self_destruct_type")?.int("self_destruct_time") ?? 0)
        case "messageSelfDestructTypeImmediately": return 0
        default: return nil
        }
    }

    /// The pictures of a paid media message as messages of their own, for the grid and the viewer: a bought one is a
    /// photo or a video, a locked one (`paidMediaPreview`) only a blurred preview.
    public var paidMedia: [HistoryMessage] {
        guard contentType == "messagePaidMedia", let content else { return [] }
        return content.objects("media").map { media in
            var fields: [String: Any]
            switch media.type {
            case "paidMediaPhoto": fields = ["@type": "messagePhoto", "photo": media.object("photo")?.fields ?? [:]]
            case "paidMediaVideo": fields = ["@type": "messageVideo", "video": media.object("video")?.fields ?? [:]]
            default:
                // Known by its size and minithumbnail only.
                var preview: [String: Any] = ["@type": "video", "width": media.int("width") ?? 0, "height": media.int("height") ?? 0, "duration": media.int("duration") ?? 0]
                if let mini = media.object("minithumbnail") { preview["minithumbnail"] = mini.fields }
                fields = ["@type": "messageVideo", "video": preview, "locked": true]
            }
            fields["paid"] = true
            fields["caption"] = ["@type": "formattedText", "text": "", "entities": [Any]()] as [String: Any]
            var copy = self
            copy.setContent(TDObject(fields))
            return copy
        }
    }

    /// One of a paid message's pictures.
    public var isPaid: Bool { content?.bool("paid") ?? false }
    /// A paid picture that has not been bought.
    public var isLocked: Bool { content?.bool("locked") ?? false }
}

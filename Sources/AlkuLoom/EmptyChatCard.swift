import AlkuCore
import Foundation
import LoomCore
import TDClient

/// What stands in the middle of a chat without messages (alkugram.chat.emptypeer.loom), for the chats that have something
/// to say: a business's start page, a quick reply's own chat, a business link's.
public struct EmptyChatCard {
    public var icon = "", title = "", link = ""
    /// The text's lines; `**bold**` stands out.
    public var lines: [String] = []
    /// A sticker to send with a click.
    public var sticker: TDObject?
    /// Under the card; `[words]()` is a link.
    public var note = ""

    public init(icon: String = "", title: String = "", lines: [String] = [], link: String = "") {
        self.icon = icon; self.title = title; self.lines = lines; self.link = link
    }

    /// A business's start page for the people who open its chat.
    public init(startPage page: TDObject, name: String, greeting: TDObject?, strings: Strings) {
        func filled(_ key: String, _ usual: String, _ fallback: String) -> String {
            if let text = page.string(key), !text.isEmpty { return text }
            return strings(usual, fallback: fallback)
        }
        title = filled("title", "Chat.EmptyChat", "No messages here yet")
        lines = [filled("message", "Chat.EmptyChat.Info", "Send a message or click on the greeting below")]
        sticker = page.object("sticker") ?? greeting
        note = strings("ChatEmpty.BusinessIntro.How", fallback: "**%@** added the message above for all empty chats. [How?]()").replacingOccurrences(of: "%@", with: name)
    }

    /// `**bold**` and `[a link]()` as spans.
    static func spans(_ text: String) -> [Value] {
        var spans: [Value] = [], bold = false
        for part in text.components(separatedBy: "**") {
            var rest = part[...]
            while let open = rest.firstIndex(of: "["), let close = rest.range(of: "]()"), open < close.lowerBound {
                if open > rest.startIndex { spans.append(run(String(rest[..<open]), bold)) }
                spans.append(.record(["text": .string(String(rest[rest.index(after: open)..<close.lowerBound])), "link": .string("how"), "color": .string("accent")]))
                rest = rest[close.upperBound...]
            }
            if !rest.isEmpty { spans.append(run(String(rest), bold)) }
            bold.toggle()
        }
        return spans
    }

    private static func run(_ text: String, _ bold: Bool) -> Value {
        .record(bold ? ["text": .string(text), "weight": .string("medium")] : ["text": .string(text)])
    }

    /// The document's `p` in a pane; `media` names the sticker.
    public func record(pane: CGRect, top: Double, media: (TDObject) -> String) -> Value {
        var fields: [String: Value] = [
            "open": .bool(true), "x": .double(Double(pane.minX)), "y": .double(top), "w": .double(Double(pane.width)), "h": .double(max(40, Double(pane.height) - top - 60)),
            "icon": .string(icon), "title": .string(title), "lines": .list(lines.map { .list(Self.spans($0)) }), "link": .string(link),
            "sticker": .string(""), "sw": .double(0), "sh": .double(0), "note": .list(Self.spans(note)), "tw": .double(icon.isEmpty ? min(250, Double(pane.width) - 80) : 280),
        ]
        if let sticker {
            let w = Double(max(1, sticker.int("width") ?? 512)), h = Double(max(1, sticker.int("height") ?? 512)), k = 150 / max(w, h)
            fields["sticker"] = .string(media(sticker))
            fields["sw"] = .double((w * k).rounded())
            fields["sh"] = .double((h * k).rounded())
        }
        return .record(LoomRecord(fields))
    }

    public static let closed = Value.record(["open": .bool(false), "x": .int(0), "y": .int(0), "w": .int(320), "h": .int(200), "icon": .string(""), "title": .string(""), "lines": .list([]),
                                             "link": .string(""), "sticker": .string(""), "sw": .int(0), "sh": .int(0), "note": .list([]), "tw": .int(250)])
}

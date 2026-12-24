import AlkuTheme
import Foundation
import LoomCore
import LoomUI

/// A line over the chat list with a title, a text and a cross (the row of the kind "birthday" in chatlist.list.loom).
public struct ListBanner {
    /// "**…**" is drawn in the accent colour.
    public var title: String, info: String
    public var avatars: [String]
    /// The most lines of `info`.
    public var lines: Int

    public init(title: String, info: String, avatars: [String] = [], lines: Int = 2) {
        self.title = title
        self.info = info
        self.avatars = avatars
        self.lines = lines
    }

    /// The row for `chatList.rows`.
    public func row(id: String, width: CGFloat, palette: Palette) -> Value {
        var height = Value.double(56)
        if case let .record(layout) = layout(width: width), let measured = layout["height"] { height = measured }
        let plain = title.replacingOccurrences(of: "**", with: "")
        return .record(["id": .string(id), "kind": .string("birthday"), "next": .string(""), "avatars": .list(avatars.map(Value.string)), "height": height,
                        "fill": .string(palette["background"].withAlpha(0.4).hex), "stroke": .string(palette["border"].hex), "label": .string(plain), "value": .string(info)])
    }

    /// `birthdayBanner`: the texts and their sizes at the list's width (ChatListBirthdayCaptions.measure).
    public func layout(width: CGFloat) -> Value {
        let count = avatars.count
        let room = max(40, count == 0 ? max(300, width) - 35 : width - CGFloat(70 + (count - 1) * 24))
        let bold = LoomShapedFont.systemFont(ofSize: 13, weight: .medium), plain = LoomShapedFont.systemFont(ofSize: 13)
        // "**…**" in the accent colour.
        var pieces = title.components(separatedBy: "**").enumerated().filter { !$0.element.isEmpty }.map { (offset: $0.offset, element: $0.element) }
        // One line: what does not fit is cut with "…".
        let ends = pieces.dropLast().map(\.element).joined()
        if let last = pieces.last { pieces[pieces.count - 1].element = ChatHistoryLibrary.oneLine(last.element, bold, max(10, room - 2 - ChatPaneLibrary.width(ends, bold))) }
        let spans = Value.list(pieces.map { .record(["text": .string($0.element), "color": .string($0.offset % 2 == 1 ? "accent" : "text"), "weight": .string("medium"), "size": .double(13)]) })
        func caption(_ spans: Value, _ text: String, _ font: LoomShapedFont, lines: Int) -> (Value, CGFloat) {
            let wide = ChatPaneLibrary.width(text, font), rows = min(lines, max(1, Int((wide / (lines > 2 ? room * 0.9 : room)).rounded(.up)))) // room for words that wrap early
            let height = CGFloat(rows * 16)
            return (.record(["spans": spans, "width": .double(Double(min(room, wide + 1))), "height": .double(Double(height))]), height)
        }
        let (first, a) = caption(spans, pieces.map(\.element).joined(), bold, lines: 1)
        let (second, b) = caption(.list([.record(["text": .string(info), "color": .string("secondary"), "size": .double(13)])]), info, plain, lines: lines)
        return .record(["title": first, "info": second, "height": .double(Double(24 + a + b))])
    }
}

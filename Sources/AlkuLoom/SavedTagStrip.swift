import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The tags under the search field of Saved Messages, as ChatSearchTagsLoom lays them out (chat.header.searchtags.loom):
/// labels 26 high in columns 10 wider and 40 high; the emoji 16, 5 in; the name at 26 and the count 5 after it.
public enum SavedTagStrip {
    static let font = LoomShapedFont.systemFont(ofSize: 13)

    static func width(_ text: String) -> Double { Double(ceil(ChatPaneLibrary.width(text, font))) }

    /// What the strip shows. Without Premium an "Unlock" comes first and the tags are dimmed; with it and without tags the
    /// strip offers to add some.
    public static func state(_ tags: [TDObject], selected: String?, premium: Bool, palette: Palette, strings: (String) -> String) -> [String: Value] {
        let accent = palette["accent"]
        let textY = Double((13 - (font.ascent + font.descent).rounded(.down) / 2).rounded())
        var chips: [Value] = []
        if !premium {
            let title = strings("SavedMessages.Tags.Unlock"), w = width(title) + 45
            chips.append(.record([
                "id": .string("unlock"), "w": .num(w), "bg": .string("tagShape:savedTag:\(Int(w))x26:accent@0.2"), "lock": .bool(true), "media": .string(""),
                "title": .string(title), "titleX": .num(32), "textY": .num(textY), "count": .string(""), "countX": .num(0), "ink": .string(accent.hex), "on": .bool(false), "enabled": .bool(true),
            ]))
        }
        for tag in tags {
            guard let key = MessageReactions.key(tag.object("tag")) else { continue }
            let title = tag.string("label") ?? "", number = tag.int("count") ?? 0, count = number > 0 ? String(number) : "", on = key == selected
            let titleWidth = title.isEmpty ? nil : width(title)
            let w = 30 + (titleWidth.map { $0 + 5 } ?? 0) + (count.isEmpty ? 0 : width(count) + 10)
            let fill = on ? "accent@0.6" : "listBackground@0.25"
            chips.append(.record([
                "id": .string(key), "w": .num(w), "bg": .string("tagShape:savedTag:\(Int(w))x26:\(fill)"), "lock": .bool(false), "media": .string("chat-reaction-emoji:" + key),
                "title": .string(title), "titleX": .num(26), "textY": .num(textY), "count": .string(count), "countX": .num((titleWidth.map { 26 + $0 } ?? 21) + 5),
                "ink": .string((on ? palette.underSelectedColor : palette["grayText"]).hex), "on": .bool(on), "enabled": .bool(premium),
            ]))
        }
        var add: Value = .null
        if premium, tags.isEmpty {
            let title = strings("ChatHeader.Search.AddTags"), w = width(title), second = strings("ChatHeader.Search.AddTags.Second")
            add = .record(["title": .string(title), "second": .string(second), "w": .num(w), "secondW": .num(width(second)), "bg": .string("tagShape:savedTag:\(Int(w) + 6)x22:accent@0.2"),
                           "chevron": .string("icon.chatListNoticeNext@\(palette["text"].hex)@0.5")])
        }
        return ["tags": .list(chips), "add": add]
    }
}

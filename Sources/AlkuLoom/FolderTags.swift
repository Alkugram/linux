import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUICore

/// The colour tags of folders (Premium): their colours, their marks in Settings ▸ Chat Folders and the small coloured folder
/// names under a chat's title (ChatListRowsLoomLibrary.tagRecords).
public enum FolderTags {
    /// The seven colours by a tag's number (peerColors(_:).bottom).
    public static func colors(_ palette: Palette) -> [RGBA] {
        ["Red", "Orange", "Violet", "Green", "Cyan", "Blue", "Pink"].map { palette["peerAvatar\($0)Bottom"] }
    }

    /// What else stands in the tags' line: the marks beside the count, the last message's checks, small pictures, a topic's name.
    public struct Room {
        public var marks = 0, state = "", previews = 0, topic = 0.0
        public init() {}
    }

    /// A chat's tags: the coloured folders it is in, but for the open one. nil without any.
    public static func tags(_ chat: ChatSummary, in list: ChatListKind, listWidth: Double, store: Store, service: ChatFolderService, palette: Palette, single: Bool = false, room: Room = Room()) -> (tags: Value, layout: Value)? {
        guard service.showsTags else { return nil }
        let colors = Self.colors(palette), gray = palette.isMonochrome
        // Not over a selection the theme draws like any other row (monochrome), nor in one column, where none shows.
        func record(_ title: String, _ color: RGBA, _ width: Double, _ spans: [Value] = [], _ selected: Value = .null) -> Value {
            let fill = gray ? palette["grayForeground"].hex : color.rgbHex + "1a"
            return .record(["text": .string(title), "color": .string((gray ? palette["text"] : color).rgbHex), "fill": .string(fill), "invertOnSelection": .bool(!gray && !single),
                            "selectedSpans": selected, "spans": .list(spans), "width": .double(width)])
        }
        var tags: [Value] = []
        for folder in store.folders where list != .folder(folder.id) && store.order(chat.id, in: .folder(folder.id)) != 0 {
            guard let number = service.color(folder.id) else { continue }
            let title = folder.title.uppercased()
            let color = colors[number % colors.count], width = Double(ChatPaneLibrary.width(title, .systemFont(ofSize: 10, weight: .bold)))
            tags.append(record(title, color, width, folder.entities.isEmpty ? [] : CustomEmoji.spans(title, folder.entities)))
        }
        guard !tags.isEmpty else { return nil }
        // What the row has left beside its avatar, badge and marks.
        var available = max(200, listWidth) - 27 - 50
        let badge = ChatListLibrary.badgeText(unread: chat.unreadCount, mentions: chat.unreadMentionCount, marked: chat.raw.bool("is_marked_as_unread"))
        if !badge.isEmpty { available -= ChatListLibrary.badgeWidth(badge) + 5 }
        available -= Double(room.marks) * 24
        available -= room.state == "icon.chatListRead" ? 20 : room.state.isEmpty ? 0 : 12
        if room.previews > 0 { available -= Double(room.previews) * 16 + 40 }
        if room.topic > 0 { available -= room.topic + 45 }
        return (.list(tags), .record(["availableWidth": .double(available), "overflow": record("", gray ? palette["text"] : palette["grayIcon"], 0)]))
    }
}

/// `folders:tag:<colour or none>:<shared 0/1>`: a folder's row shows its colour as a disc, with a chain before it when shared.
public final class FolderImages {
    /// "On the top" and "On the left" of the page.
    static let thumb = (150, 120)
    static func tagSize(color: Bool, shared: Bool) -> (Int, Int) { color ? (shared ? 47 : 20, 20) : (24, 24) }

    private let theme: AppTheme
    public init(theme: AppTheme) { self.theme = theme }

    public func image(_ name: String) -> LoomCGImage? {
        let parts = name.split(separator: ":").map(String.init)
        guard parts.count == 4, parts[1] == "tag" else { return nil }
        let color = Int(parts[2]), shared = parts[3] == "1"
        if color == nil { return theme.icons.image("icon.folders.shared") }
        let scale = theme.scale, (w, h) = Self.tagSize(color: true, shared: shared), width = Int(Double(w) * scale), height = Int(Double(h) * scale)
        guard let color, let canvas = Canvas(width: width, height: height) else { return nil }
        let colors = FolderTags.colors(theme.palette)
        canvas.fillPath(SettingsImages.rounded(Double(w - 20) * scale, 0, 20 * scale, 20 * scale, 10 * scale), false, colors[color % colors.count].canvas)
        var pixels = canvas.pixels()
        if shared, let chain = theme.icons.pixels("icon.folders.shared") {
            // 24 points in the middle of 20: its margins are cut.
            let cut = (chain.height - height) / 2
            for y in 0..<height where chain.pixels.indices.contains((y + cut) * chain.width * 4) {
                for x in 0..<min(chain.width, width) {
                    let from = ((y + cut) * chain.width + x) * 4, to = (y * width + x) * 4
                    for c in 0..<4 where from + c < chain.pixels.count { pixels[to + c] = max(pixels[to + c], chain.pixels[from + c]) }
                }
            }
        }
        return LoomCGImage.bgra(pixels, width: width, height: height)
    }
}

import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomUICore
import TDClient

/// Feeds Telegram for macOS's `sidebar.folders.loom`, the folders column left of the chat list, row by row as
/// `LeftSidebarLoom.row` builds them: the folder's `Icon_Sidebar_*` (FolderIcon) tinted text@0.75, or accent when
/// selected, with the unread badge cut out of its corner; the title in 10-point medium, centred, at most the column
/// width less 10; height 32 + 8 + 8 + title + 4.
public final class FolderSidebarLibrary {
    public static let width: CGFloat = 90
    private let account: Account
    private var palette: Palette

    /// Another palette: the column is drawn again on the next update().
    public func setPalette(_ palette: Palette) {
        self.palette = palette
        lastInputs = ""
    }
    private let strings: Strings
    private let icons: IconStore
    private let scale: Double
    public let texts = HostTexts()
    private var images: [String: LoomCGImage] = [:]
    private var generation = 0
    private let titleFont = LoomShapedFont.systemFont(ofSize: 10, weight: .medium)
    private let badgeFont = LoomShapedFont.systemFont(ofSize: 12, weight: .medium)
    /// The selected list; the chat list follows it.
    public var selected: ChatListKind = .main
    public var onSelect: ((ChatListKind) -> Void)?
    /// A folder's right-click (branch mac4-list): the host opens the folder menu.
    public var onMenu: ((ChatListKind) -> Void)?
    /// A folder dragged from one place among `kinds` to another.
    public var onMove: ((Int, Int) -> Void)?
    /// Receives the `update` event's record.
    public var onUpdate: ((Value) -> Void)?
    private var last: Value?

    public init(account: Account, palette: Palette, strings: Strings, icons: IconStore, scale: Double) {
        self.account = account
        self.palette = palette
        self.strings = strings
        self.icons = icons
        self.scale = scale
    }

    public var kinds: [ChatListKind] { account.shownFolders }

    public func install(into libraries: LoomLibraries) {
        libraries.implementAction("foldersSidebar.select") { [weak self] args, call in
            if let self, let id = args.first?.asString, let kind = self.kinds.first(where: { Self.id($0) == id }) {
                self.select(kind)
            }
            call.reply()
        }
        // A folder's right-click menu and a folder dragged to a new place (the host shows the menu and reorders).
        libraries.implementAction("foldersSidebar.menu") { [weak self] args, call in
            if let self, let id = args.first?.asString, let kind = self.kinds.first(where: { Self.id($0) == id }) { self.onMenu?(kind) }
            call.reply()
        }
        libraries.implementAction("foldersSidebar.move") { [weak self] args, call in
            if args.count == 2, let from = args[0].asDouble.map(Int.init), let to = args[1].asDouble.map(Int.init) { self?.onMove?(from, to) }
            call.reply()
        }
    }

    public func select(_ kind: ChatListKind) {
        guard kind != selected else { return }
        selected = kind
        onSelect?(kind)
        update()
    }

    static func id(_ kind: ChatListKind) -> String {
        switch kind {
        case .main: return "all"
        case .archive: return "archive"
        case let .folder(id): return "\(id)"
        }
    }

    /// TDLib's chatFolderIcon names (from the folder's emoticon, or chosen by TDLib for a folder without one) to the
    /// Mac's sidebar assets, through the emoji FolderEmoticon.iconName maps.
    public static func asset(_ icon: String) -> String {
        switch icon {
        case "All": return "AllChats"
        case "Unread": return "Read"          // ✅
        case "Unmuted": return "Unmuted"
        case "Bots": return "Bot"
        case "Channels": return "Channel"
        case "Groups": return "Group"
        case "Private": return "Personal"
        case "Cat": return "Animal"
        case "Favorite": return "Star"
        case "Game": return "Game"
        case "Love": return "Love"
        case "Mask": return "Mask"
        case "Party": return "Wine"
        case "Sport": return "Sport"
        case "Study": return "Student"
        case "Travel": return "Plane"
        case "Work": return "Work"
        case "Airplane": return "Telegram"    // 🛫
        case "Book": return "Book"
        case "Light": return "Lamp"
        case "Like": return "Like"
        case "Money": return "Coin"
        case "Note": return "Music"
        case "Palette": return "Paint"
        case "Home": return "Home"
        default: return "Folder"
        }
    }

    /// What the column is drawn from; while it is unchanged, update() does nothing (TDLib sends thousands of
    /// updates while lists load, and redrawing every icon and badge for each kept the main thread busy).
    private var lastInputs = ""

    public func update() {
        let inputs = [palette.name, "\(scale)", Self.id(selected), "\(isPremium)"]
            + account.store.folders.map { "\($0.id)|\($0.title)|\($0.icon)|\($0.emojiKey)" }
            + kinds.map { kind in
                let unread = Self.unread(kind, account.store)
                return "\(Self.id(kind)):\(unread.count):\(unread.unmuted)"
            }
        let key = inputs.joined(separator: "\n")
        guard key != lastInputs else { return }
        lastInputs = key
        let record = self.record()
        guard record != last else { return }
        last = record
        onUpdate?(record)
    }

    public func image(_ name: String) -> LoomCGImage? { images[name] }

    func record() -> Value {
        generation += 1
        images.removeAll()
        let width = Self.width
        let folders = Dictionary(uniqueKeysWithValues: account.store.folders.map { ($0.id, $0) })
        var rows: [Value] = []
        contentHeight = 0
        for kind in kinds {
            let id = Self.id(kind)
            let isSelected = kind == selected
            let title: String, asset: String
            switch kind {
            case .main: title = strings("ChatList.Filter.AllChats", fallback: "All Chats"); asset = "AllChats"
            case let .folder(folderId): title = folders[folderId]?.title ?? ""; asset = Self.asset(folders[folderId]?.icon ?? "")
            case .archive: continue
            }
            let unread = Self.unread(kind, account.store)
            guard var icon = icons.pixels("icon.sidebar." + asset + (isSelected ? "Active" : "")) else { continue }
            var badge: (pixels: [UInt8], width: Int, height: Int)?
            if unread.count > 0 {
                badge = self.badge(unread.count, accent: isSelected || unread.unmuted > 0)
                if let badge { icon = cutout(icon, badge: badge) }
            }
            let iw = Double(icon.width) / scale, ih = Double(icon.height) / scale
            let ix = ((Double(width) - iw) / 2).rounded()
            let color = palette[isSelected ? "accent" : "text"]
            var entities: [TDObject] = []
            if case let .folder(folderId) = kind { entities = folders[folderId]?.entities ?? [] }
            let shaped = texts.shape("sidebar.title." + id, CustomEmoji.runs(title, entities).map { TextPiece(ColorEmoji.drawn($0.text), titleFont, color, emoji: $0.emoji) }, maxWidth: max(1, width - 10), centered: true)
            let titleHeight = shaped.size.height - 1 // without the gap after the last line
            let bw = Double(badge?.width ?? 0) / scale, bh = Double(badge?.height ?? 0) / scale
            var badgeName = ""
            if let badge, let image = LoomCGImage.bgra(badge.pixels, width: badge.width, height: badge.height) {
                badgeName = "sidebar:\(generation):badge:" + id
                images[badgeName] = image
            }
            let iconName = "sidebar:\(generation):icon:" + id
            images[iconName] = LoomCGImage.bgra(icon.pixels, width: icon.width, height: icon.height)
            var label = title
            if unread.count > 0 { label += "\n" + strings("VoiceOver.Chat.UnreadMessages", fallback: "\(unread.count) unread") }
            contentHeight += CGFloat(32 + 8 + 8 + titleHeight + 4)
            rows.append(.record([
                "id": .string(id), "spans": shaped.spans, "selected": .bool(isSelected),
                "icon": .string(iconName), "iw": .num(iw), "ih": .num(ih), "ix": .num(ix),
                "tw": .num(shaped.size.width), "th": .num(titleHeight),
                "tx": .num(((width - shaped.size.width) / 2).rounded()),
                "badge": .string(badgeName), "bw": .num(bw), "bh": .num(bh),
                "bx": .num(ix + iw - floor(bw / 2) - 4),
                "h": .num(32 + 8 + 8 + titleHeight + 4),
                "label": .string(label), "value": .string(isSelected ? strings("VoiceOver.Common.Selected", fallback: "Selected") : ""),
            ]))
        }
        return .record(["w": .num(width), "rows": .list(rows), "lo": .int(isPremium ? 0 : min(1, rows.count))])
    }

    /// LeftSidebarLoom.badge: the count in 12-point medium, underSelectedColor, on a pill of accent (selected or
    /// unmuted unread) or grayIcon; text size + (8, 5), at least as wide as tall.
    private func badge(_ count: Int, accent: Bool) -> (pixels: [UInt8], width: Int, height: Int)? {
        let text = Self.pretty(count)
        guard let layout = try? FontSystem.createTextLayout(text) else { return nil }
        try? layout.addSpan(0, layout.length, ProcessInfo.processInfo.environment["LOOM_TEXT_FONT"] ?? "Inter", Float(12 * scale), 500, false, 0, 0, 0)
        guard let line = try? layout.createLine(0, layout.length) else { return nil }
        let textHeight = (Double(line.ascent) + Double(line.descent)) / scale
        let h = ceil(textHeight + 5), w = max(h, ceil(Double(line.width) / scale + 8))
        let pw = Int((w * scale).rounded()), ph = Int((h * scale).rounded())
        guard let canvas = Canvas(width: pw, height: ph) else { return nil }
        let pill = PathBuilder()
        let r = Double(ph) / 2, k = 0.5522847498 * r, W = Double(pw), H = Double(ph)
        pill.moveTo(r, 0); pill.lineTo(W - r, 0)
        pill.cubicTo(W - r + k, 0, W, r - k, W, r)
        pill.cubicTo(W, r + k, W - r + k, H, W - r, H)
        pill.lineTo(r, H)
        pill.cubicTo(r - k, H, 0, r + k, 0, r)
        pill.cubicTo(0, r - k, r - k, 0, r, 0)
        pill.close()
        canvas.fillPath(pill, false, palette[accent ? "accent" : "grayIcon"].canvas)
        let x = (Double(pw) - Double(line.width)) / 2
        let y = (Double(ph) + Double(line.ascent) - Double(line.descent)) / 2 - scale
        for run in 0..<4 { canvas.drawRun(line, run, Matrix(1, 0, 0, 1, x, y), palette.underSelectedColor.canvas) }
        return (canvas.pixels(), pw, ph)
    }

    /// LeftSidebarLoom.cutout: clears the icon under the badge (badge rect grown by 2 on each side) where it overlaps.
    private func cutout(_ icon: (pixels: [UInt8], width: Int, height: Int), badge: (pixels: [UInt8], width: Int, height: Int)) -> (pixels: [UInt8], width: Int, height: Int) {
        var out = icon
        let s = scale
        // The Mac's context has a bottom-left origin: the clip rect starts at x = w - bw/2 - 6 and y = h - bh + 3,
        // and is bw + 4 by bh + 4, so its top edge is 3 + 4 - 4 = 3 points above the icon's top... it reaches
        // y = h + 7 - bh + bh = h + 7 at most; in top-down terms its top is -7 and its bottom bh - 3.
        let bx = Double(icon.width) - (Double(badge.width) / 2).rounded(.down) - 6 * s
        let by = -7 * s
        let gw = badge.width + Int(4 * s), gh = badge.height + Int(4 * s)
        for y in 0..<gh {
            for x in 0..<gw {
                let ix = Int(bx) + x, iy = Int(by) + y
                guard ix >= 0, iy >= 0, ix < icon.width, iy < icon.height else { continue }
                // The mask is the badge scaled into the grown rect: any badge coverage clears the icon.
                let mx = x * badge.width / gw, my = y * badge.height / gh
                let a = Double(badge.pixels[(my * badge.width + mx) * 4 + 3]) / 255
                guard a > 0 else { continue }
                let i = (iy * icon.width + ix) * 4
                for c in 0..<4 { out.pixels[i + c] = UInt8((Double(out.pixels[i + c]) * (1 - a)).rounded()) }
            }
        }
        return out
    }

    /// A folder's badge: its chats with unread messages. All Chats has none (chatListFilterItems counts the user's folders).
    static func unread(_ kind: ChatListKind, _ store: Store) -> UnreadChats {
        kind == .main ? UnreadChats(count: 0, unmuted: 0) : store.unreadChats[kind] ?? UnreadChats(count: 0, unmuted: 0)
    }
    /// How tall the folders are together: the footer has a line over it when they do not fit.
    public private(set) var contentHeight: CGFloat = 0
    private var isPremium: Bool { account.store.myId.flatMap { account.store.users[$0]?.isPremium } ?? false }

    static func pretty(_ n: Int) -> String { Numbers.short(n) }
}

import AlkuCore
import AlkuTheme
import Foundation
import TDClient
import LoomCore
import LoomUICore

/// Feeds Telegram for macOS's `chatlist.folders.loom`: the folder tabs ("All Chats" and the user's folders from
/// `updateChatFolders`) and `chatListChrome.selectFolder`. Tabs carry the fields `ChatListChromeLoomLibrary.folders`
/// fills; titles are laid out by `HostTexts` in TGFont .text (13), text colour when selected, grey otherwise.
public final class ChatFoldersLibrary {
    private let account: Account
    private var palette: Palette

    /// Another palette: the tabs are drawn again on the next update().
    public func setPalette(_ palette: Palette) { self.palette = palette }
    private let strings: Strings
    private let texts: HostTexts
    public private(set) var selected: ChatListKind = .main
    /// Receives the `folders` event's arguments: tabs, premium, hasLayout, shouldReveal.
    public var onTabs: (([Value]) -> Void)?
    /// Told the list to show after a tab is picked.
    public var onSelect: ((ChatListKind) -> Void)?
    /// A tab's right-click (branch mac4-list): the host opens the folder menu.
    public var onMenu: ((ChatListKind) -> Void)?
    /// A tab dragged from one place among `kinds` to another.
    public var onMove: ((Int, Int) -> Void)?
    private var lastTabs: Value?
    private let font = LoomShapedFont.systemFont(ofSize: 13)
    private let badgeFont = LoomShapedFont.systemFont(ofSize: 12, weight: .medium)

    public init(account: Account, palette: Palette, strings: Strings, texts: HostTexts) {
        self.account = account
        self.palette = palette
        self.strings = strings
        self.texts = texts
    }

    /// The lists in tab order.
    public var kinds: [ChatListKind] { account.shownFolders }

    public var hasFolders: Bool { !account.store.folders.isEmpty }

    public func install(into libraries: LoomLibraries) {
        libraries.implementAction("chatListChrome.selectFolder") { [weak self] args, call in
            if let self, let index = args.first?.asDouble.map(Int.init), self.kinds.indices.contains(index) {
                self.select(self.kinds[index])
            }
            call.reply()
        }
        // A tab's right-click menu and a tab dragged to a new place (the host shows the menu and reorders).
        libraries.implementAction("chatListChrome.folderMenu") { [weak self] args, call in
            if let self, let index = args.first?.asDouble.map(Int.init), self.kinds.indices.contains(index) { self.onMenu?(self.kinds[index]) }
            call.reply()
        }
        libraries.implementAction("chatListChrome.moveFolder") { [weak self] args, call in
            if args.count == 2, let from = args[0].asDouble.map(Int.init), let to = args[1].asDouble.map(Int.init) { self?.onMove?(from, to) }
            call.reply()
        }
        libraries.implementAction("chatListChrome.menuPick") { _, call in call.reply() }
    }

    public func select(_ kind: ChatListKind) {
        guard kind != selected else { return }
        selected = kind
        onSelect?(kind)
        update()
    }

    public func update() {
        let tabs = self.tabs()
        guard tabs != lastTabs else { return }
        lastTabs = tabs
        onTabs?([tabs, .bool(account.store.myId.flatMap { account.store.users[$0]?.isPremium } ?? false), .bool(true), .bool(false)])
    }

    func tabs() -> Value {
        let folders = Dictionary(uniqueKeysWithValues: account.store.folders.map { ($0.id, $0) })
        var records: [Value] = []
        for kind in kinds {
            let id: String, title: String
            var entities: [TDObject] = []
            switch kind {
            case .main: id = "all"; title = strings("ChatList.Filter.AllChats", fallback: "All Chats")
            case let .folder(folderId): id = "f\(folderId)"; title = folders[folderId]?.title ?? ""; entities = folders[folderId]?.entities ?? []
            case .archive: continue
            }
            let isSelected = kind == selected
            let color = palette[isSelected ? "text" : "grayText"]
            let shaped = texts.shape("folder.title." + id, CustomEmoji.runs(title, entities).map { TextPiece(ColorEmoji.drawn($0.text), font, color, emoji: $0.emoji) }, maxWidth: 10_000)
            let unread = FolderSidebarLibrary.unread(kind, account.store)
            var badge: (spans: Value, width: Double, height: Double)?
            if unread.count > 0 {
                let fill = palette[isSelected || unread.unmuted > 0 ? "accent" : "badgeMuted"]
                let ink = texts.badge("folder.badge." + id, Numbers.short(unread.count), font: badgeFont, ink: palette["background"], fill: fill)
                badge = (ink.spans, Double(ink.size.width), Double(ink.size.height))
            }
            records.append(.record([
                "id": .string(id),
                "spans": shaped.spans,
                "titleWidth": .double(Double(shaped.size.width)),
                "titleHeight": .double(Double(shaped.size.height)),
                "title": .string(title),
                "unreadCount": .int(unread.count), "badgeSpans": badge?.spans ?? .null,
                "badgeWidth": .double(badge?.width ?? 0), "badgeHeight": .double(badge?.height ?? 0),
                "matchesSelection": .bool(isSelected),
                "isAgents": .bool(false),
            ]))
        }
        return .list(records)
    }
}

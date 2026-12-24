import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The stories above the chat list, as Telegram for macOS shows them (ChatListStoriesStrip over the Mac's
/// chatlist.stories-strip.loom): up to three small avatars beside the title while collapsed, a 66-point row of
/// 50-point rings with names once pulled open. The list's scrolling opens and closes it (StoryRevealModel); so does a
/// click on the collapsed avatars. The archive shows the hidden stories (`storyListArchive`).
public final class StoryStrip {
    struct Item: Equatable {
        var chatId: Int64
        var title: String
        var titleWidth: CGFloat
        var avatar: String
        var smallAvatar: String
        var ring: StoryRingState
        var mine: Bool
        /// Yours without stories: a plus, and a click makes one.
        var composes = false
        /// Yours on its way (0 to 1), or not sent.
        var upload: Double?
        var failed = false
    }

    /// Where the host puts things for the strip's current progress (0 collapsed … 1 open).
    public struct Layout: Equatable {
        public var visible: Bool
        public var progress: CGFloat
        /// The strip's frame in the list column.
        public var frame: CGRect
        /// The title's left edge; nil while centred (no stories).
        public var titleX: CGFloat?
    }

    private let account: Account
    private let avatars: Avatars
    private let strings: Strings
    public let view: LoomView
    public let container: StoryStripView
    public let model = StoryRevealModel()

    private(set) var items: [Item] = []
    /// The list column: its width, the title drawn and the room the left side needs (the archive's back button).
    public var width: CGFloat = 320 { didSet { if width != oldValue { update() } } }
    public var title = "" { didSet { if title != oldValue { update() } } }
    public var leftInset: CGFloat = 0 { didSet { if leftInset != oldValue { update() } } }
    public var kind: StoryListKind = .main { didSet { if kind != oldValue { offset = 0; model.setRevealed(false, animated: false, time: now); update() } } }
    /// Off on the tabs without stories (contacts, calls, settings).
    public var enabled = true { didSet { if enabled != oldValue { update() } } }

    public var onLayout: ((Layout) -> Void)?
    public var onOpen: ((Int64) -> Void)?
    public var onMenu: ((Int64) -> Void)?
    /// The list under the strip moves on by this much (a flick that closed the strip and still had speed).
    public var onScrollList: ((CGFloat) -> Void)?

    /// A click on your own item without stories.
    public var onCompose: (() -> Void)?
    /// Your stories on their way.
    public var uploads: () -> [StoryPoster.Upload] = { [] }

    private var offset: CGFloat = 0
    private var listOffset: CGFloat = 0
    private var last: Layout?
    private var now: Double { MediaClock.now() }

    public init(account: Account, avatars: Avatars, strings: Strings, view: LoomView) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
        self.view = view
        container = StoryStripView(content: view)
        view.hostedLayers = StoryRings.hostedLayer
        view.onEmit = { [weak self] name, args in
            guard let self else { return }
            switch name {
            case "reveal": self.setRevealed(true)
            case "open": 
                guard let id = args.first.flatMap({ Int64($0.text) }), let item = self.items.first(where: { $0.chatId == id }) else { return }
                if item.failed { self.onMenu?(id) } else if item.composes { self.onCompose?() } else { self.onOpen?(id) }
            case "menu": if let id = args.first.flatMap({ Int64($0.text) }) { self.onMenu?(id) }
            default: break
            }
        }
    }

    // MARK: - Items

    /// The stories changed (or a name or photo): reads them again.
    public func update() {
        var list: [Item] = []
        let me = account.store.myId ?? 0
        if kind == .main, me != 0, account.store.users[me] != nil {
            // Always there: without stories it makes one.
            let user = account.store.users[me], uploads = uploads()
            let mine = account.stories.active[me] ?? ActiveStories(chatId: me, list: .main, order: 0, maxRead: 0, stories: [])
            let sending = uploads.filter { !$0.isFailed }
            let title = sending.isEmpty ? strings("StoryList.MyStory", fallback: "My Story") : strings("StoryChatListView.Uploading", fallback: "Uploading…")
            var own = item(mine, title: title, mine: true, avatar: avatars.name(forUser: user, id: me, size: 44), small: avatars.name(forUser: user, id: me, size: 24))
            if !sending.isEmpty { own.upload = sending.map(\.progress).reduce(0, +) / Double(sending.count) }
            own.failed = sending.isEmpty && !uploads.isEmpty
            own.composes = mine.stories.isEmpty && uploads.isEmpty
            list.append(own)
        }
        for entry in account.stories.list(kind) where entry.chatId != me {
            guard let chat = account.store.chats[entry.chatId] else { continue }
            list.append(item(entry, title: Self.shortTitle(chat, account.store), mine: false,
                             avatar: avatars.name(for: chat, size: 44), small: avatars.name(for: chat, size: 24)))
        }
        items = list
        if list.isEmpty { model.setRevealed(false, animated: false, time: now) }
        render()
    }

    private func item(_ entry: ActiveStories, title: String, mine: Bool, avatar: String, small: String) -> Item {
        Item(chatId: entry.chatId, title: title, titleWidth: min(55, ChatPaneLibrary.width(title, Self.titleFont)), avatar: avatar, smallAvatar: small,
             ring: entry.ring, mine: mine)
    }

    static let titleFont = LoomShapedFont.systemFont(ofSize: 10)
    static let headerFont = LoomShapedFont.systemFont(ofSize: 14, weight: .medium)

    /// A plain line's width (the archive's back button, which the title keeps clear of).
    public static func width(_ text: String, size: CGFloat) -> CGFloat { ChatPaneLibrary.width(text, .systemFont(ofSize: size)) }

    static func measure(_ text: String, _ font: LoomShapedFont) -> CGFloat { ChatPaneLibrary.width(text, font) }

    /// compactDisplayTitle: a person's first name, a channel's title.
    static func shortTitle(_ chat: ChatSummary, _ store: Store) -> String {
        guard let user = chat.userId.flatMap({ store.users[$0] }) else { return chat.title }
        return user.firstName.isEmpty ? (user.lastName.isEmpty ? chat.title : user.lastName) : user.firstName
    }

    /// The chats shown, in order.
    public var chatIds: [Int64] { items.map(\.chatId) }

    public var isVisible: Bool { enabled && !items.isEmpty }

    // MARK: - Opening

    public func setRevealed(_ revealed: Bool, animated: Bool = true) {
        guard isVisible else { return }
        model.setRevealed(revealed, animated: animated, time: now)
        run()
    }

    /// The chat list scrolled (its offset from the top).
    public func listScrolled(to offset: CGFloat) {
        listOffset = offset
        model.tableDidScroll(offset: offset, time: now)
        run()
    }

    /// A wheel or touchpad event over the list column; true when the strip took it. `overStrip`: over the strip itself.
    public func scroll(_ event: LoomInputEvent, overStrip: Bool) -> Bool {
        guard isVisible else { return false }
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if overStrip, model.fraction >= 1, contentWidth > width {
            let delta = abs(dx) > abs(dy) ? dx : event.hasPreciseScrollingDeltas ? 0 : dy
            let next = max(0, min(contentWidth - width, offset - delta * (event.hasPreciseScrollingDeltas ? 1 : 40)))
            if delta != 0, next != offset {
                offset = next
                render()
                return true
            }
        }
        let phase: StoryRevealInput.Phase = event.phase.contains(.began) ? .began : event.phase.contains(.changed) ? .changed
            : event.phase.contains(.ended) ? .ended : event.phase.contains(.cancelled) ? .cancelled : .none
        let input = StoryRevealInput(phase: phase, momentum: .none, deltaX: dx, deltaY: dy, precise: event.hasPreciseScrollingDeltas, time: now)
        let taken = model.handle(input, tableOffset: listOffset) == .consumed
        run()
        return taken
    }

    /// Draws the current progress and keeps doing so while the model animates.
    private func run() {
        render()
        guard model.isAnimating else { return }
        MediaClock.shared.add(self) { [weak self] now in
            guard let self else { return }
            if self.model.advance(to: now) {
                if let delta = self.model.takeTableDelta() { self.onScrollList?(delta) }
                self.render()
            }
            if !self.model.isAnimating { MediaClock.shared.remove(self) }
        }
    }

    // MARK: - Geometry (ChatListStoriesStrip and PeersListController)

    private var progress: CGFloat { max(0, min(1, model.fraction)) }
    private var stripWidth: CGFloat { max(300, width) }

    /// The three avatars shown while collapsed: the first ones, without your own when there are more than three.
    /// A plus of your own is left out as soon as someone else has stories.
    var focus: Range<Int> {
        if items.first?.composes == true, items.count > 1 { return 1 ..< 1 + min(3, items.count - 1) }
        return items.first?.mine == true && items.count > 3 ? 1 ..< 4 : 0 ..< min(3, items.count)
    }

    func frame(at index: Int, progress: CGFloat, height stripHeight: CGFloat) -> CGRect {
        let focus = self.focus
        let width = 24 + 26 * progress, height = 24 + 42 * progress
        let count = CGFloat(items.count)
        let gap = max(10, (stripWidth - 50 * count) / (count + 1))
        let factor = focus.contains(index) ? 1 : 1 - (1 - progress) / 2
        let x: CGFloat
        if index < focus.lowerBound {
            x = CGFloat(index) * width + gap * CGFloat(index + 1)
        } else {
            let relative = CGFloat(index - focus.lowerBound)
            let collapsed = (1 - progress) * (relative * width + 13 - relative * width / 2)
            let expanded = (CGFloat(index) * width + gap * CGFloat(index + 1)) * progress
            x = collapsed + expanded - gap * CGFloat(max(0, index - focus.upperBound)) * (1 - progress)
        }
        return CGRect(x: x, y: (stripHeight - height * factor) / 2, width: width * factor, height: height * factor)
    }

    private var contentWidth: CGFloat {
        guard !items.isEmpty else { return stripWidth }
        return max(stripWidth, frame(at: items.count - 1, progress: progress, height: 66).maxX + 10)
    }

    /// PeersListController's header: the avatars and the title share the title row while collapsed; open, the strip has
    /// its own row under the title and everything below moves down by 75.
    func layout() -> Layout {
        let p = progress
        guard isVisible else { return Layout(visible: false, progress: 0, frame: .zero, titleX: nil) }
        let titleWidth = ChatPaneLibrary.width(title, Self.headerFont)
        let shift = focus.count < 3 ? 12 * CGFloat(3 - focus.count) : 0
        let maxX = width - 44 - 4
        var start = max(leftInset + 8 - shift, (width - titleWidth - 59) / 2)
        start = min(maxX - titleWidth - 59, start)
        let titleX = (width - titleWidth) / 2 * p + (start + 59) * (1 - p)
        let x = (start - 10) * (1 - p) + (1 - p) * shift
        return Layout(visible: true, progress: p, frame: CGRect(x: x, y: 10 + 40 * p, width: max(0, width - x), height: 30 + 36 * p), titleX: titleX)
    }

    private func round(_ v: CGFloat) -> CGFloat { (v * 2).rounded(.down) / 2 }

    /// The avatar less a circle round the plus.
    private static func mask(_ side: CGFloat) -> String {
        // A negative radius goes round the other way: a hole.
        func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> String {
            let r = abs(radius), v = radius, k = r * 0.5523, l = radius * 0.5523
            return "M\(x + r) \(y)C\(x + r) \(y + l) \(x + k) \(y + v) \(x) \(y + v)C\(x - k) \(y + v) \(x - r) \(y + l) \(x - r) \(y)C\(x - r) \(y - l) \(x - k) \(y - v) \(x) \(y - v)C\(x + k) \(y - v) \(x + r) \(y - l) \(x + r) \(y)Z"
        }
        let k = side / 52, size = 19 * k
        return circle(side / 2, side / 2, side / 2) + circle(side - size / 2 + 0.5 * k, side - size / 2 - 0.5 * k, -size / 2)
    }

    /// `story-strip-badge:plus`: the accent circle with a plus.
    public static func badge(_ palette: Palette, scale: Double) -> LoomCGImage? {
        let px = Int((16 * scale).rounded())
        guard let canvas = Canvas(width: px, height: px) else { return nil }
        func ink(_ c: RGBA) -> Color { Color(r: c.r, g: c.g, b: c.b, a: c.a) }
        let round = PathBuilder(), s = Double(px), r = s / 2, k = r * 0.5523
        round.moveTo(s, r)
        round.cubicTo(s, r + k, r + k, s, r, s); round.cubicTo(r - k, s, 0, r + k, 0, r)
        round.cubicTo(0, r - k, r - k, 0, r, 0); round.cubicTo(r + k, 0, s, r - k, s, r)
        round.close()
        canvas.fillPath(round, false, ink(palette["accent"]))
        let plus = PathBuilder(), half = 4.75 * scale
        plus.moveTo(r - half, r); plus.lineTo(r + half, r)
        plus.moveTo(r, r - half); plus.lineTo(r, r + half)
        canvas.strokePath(plus, ink(palette.underSelectedColor), .init(width: 1.5 * scale, cap: .round, join: .round, miter: 10, dashes: [], phase: 0), .identity)
        return .bgra(canvas.pixels(), width: px, height: px)
    }

    private func render() {
        let layout = self.layout()
        defer {
            if layout != last {
                last = layout
                onLayout?(layout)
            }
        }
        guard layout.visible else { return }
        let p = layout.progress
        if p == 0 { offset = 0 }
        let focus = self.focus
        let shown = items.prefix(256)
        let records = shown.enumerated().map { index, item -> Value in
            let frame = self.frame(at: index, progress: p, height: layout.frame.height)
            let side = frame.width - 6 + (1 - p)
            let avatar = CGRect(x: round((frame.width - side) / 2), y: round(3 - (1 - p) * 0.5), width: side, height: side)
            let inFocus = focus.contains(index)
            let ring = item.ring
            let unseen = ring.unseen > 0
            let flags = (unseen ? 1 : 0) + (ring.closeFriends ? 2 : 0) + (ring.live ? 4 : 0) + (item.failed ? 8 : 0)
            let upload = item.upload.map { Int(($0 * 100).rounded()) }
            // StoryComposePullLayer.badgeFrame, its avatar being 52 points.
            let badge = item.composes && p > 0, k = side / 52
            return .record([
                "id": .string(String(item.chatId)), "title": .string(item.title),
                "label": .string(item.title + (item.composes ? strings("StoryChatListView.AddStoryAccessibilitySuffix", fallback: ", Add Story") : ", " + strings("VoiceOver.Common.Story", fallback: "Story"))),
                "accessibilityValue": .string(upload.map { "\($0) %" } ?? (unseen ? strings("VoiceOver.Common.Unread", fallback: "Unread") : "")),
                "nameColor": .string(item.failed ? "red" : item.mine || unseen ? "text" : "secondary"),
                "x": .double(frame.minX), "y": .double(frame.minY), "width": .double(frame.width), "height": .double(frame.height),
                "opacity": .double(inFocus ? 1 : p), "z": .int(shown.count - index + (inFocus ? 256 : 0)),
                "avatar": .string(p == 0 ? item.smallAvatar : item.avatar), "avatarMask": badge ? .string(Self.mask(side)) : .null,
                "avatarX": .double(avatar.minX), "avatarY": .double(avatar.minY), "avatarSize": .double(side),
                "border": .double(item.composes ? 0 : unseen ? 1 : 1.5), "ring": .bool(!item.composes), "ringZ": .int(index - 256),
                "titleX": .double(((frame.width - item.titleWidth) / 2).rounded() + round(item.titleWidth * (1 - p) / 2)),
                "titleY": .double(round(avatar.maxY + 3 + 4 * p)),
                "badge": .string(badge ? "story-strip-badge:plus" : ""), "badgeX": .double(side - 17 * k), "badgeY": .double(side - 18 * k), "badgeSize": .double(16 * k),
                "live": .string(ring.live ? "icon.chatListLive" : ""), "liveWidth": .double(ring.live ? ChatListMarks.liveWidth : 0), "liveHeight": .double(ring.live ? ChatListLibrary.liveHeight : 0),
                "liveY": .double(avatar.maxY - round(ChatListLibrary.liveHeight * 0.7)),
                "ringState": .string("story-strip-ring:\(item.chatId):0:\(ring.total):\(ring.unseen):\(flags)" + (upload.map { ":\($0)" } ?? "")),
            ])
        }
        let content = contentWidth
        view.runtime.set("stories", .list(records))
        view.runtime.set("stripWidth", .double(content))
        view.runtime.set("stripHeight", .double(layout.frame.height))
        view.runtime.set("progress", .double(p))
        // Collapsed, only the avatars and the title open the strip: the rest of the row stays the list's.
        container.hitWidth = p < 1 ? 59 + ChatPaneLibrary.width(title, Self.headerFont) + 10 : .greatestFiniteMagnitude
        container.contentFrame = CGRect(x: -offset * p, y: 0, width: content, height: layout.frame.height)
        if view.hasPendingUpdate { view.updateNow() }
    }
}

/// The strip's place in the window: it holds the Loom view, wider than itself when there are many stories, scrolled by
/// its frame.
public final class StoryStripView: LoomCoreView {
    private let content: LoomView
    var hitWidth: CGFloat = 0
    var contentFrame = CGRect.zero { didSet { if contentFrame != oldValue { content.frame = contentFrame } } }

    init(content: LoomView) {
        self.content = content
        super.init(frame: .zero)
        layer?.masksToBounds = true
        addSubview(content)
    }

    public required init?(coder: NSCoder) { nil }

    public override func hitTest(_ point: CGPoint) -> LoomCoreView? {
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        guard local.x < hitWidth, bounds.contains(local) else { return nil }
        return super.hitTest(point)
    }
}

import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The emoji, sticker and GIF panel in the column right of the chat, as Telegram for macOS shows it with its sidebar
/// on (ApplicationContext.updateEntertainmentSidebar, EntertainmentSidebarPane: 358 points wide with 8 around it).
/// It runs the Mac's own documents unchanged: `entertainment.sidebar.loom` (the glass) hosts
/// `entertainment.panel.loom` (the pager and the Emoji | Stickers | GIF segments) as its `entertainment:picker`
/// media, and that hosts `entertainment.emojies.loom`, `entertainment.stickers.loom` and `entertainment.gifs.loom`
/// as `entertainment.page:<tab>`. This class implements the libraries they import from TDLib data (reads only: the
/// installed sticker sets, recent and favourite stickers, saved GIFs, emoji keywords and categories); the user's
/// recent emoji and skin tones are kept in a file in the account's directory, as the Mac keeps them on the device.
public final class Entertainment {
    let account: Account
    let strings: Strings
    private(set) var palette: Palette
    /// The theme changed: the panel's glass and whether it is dark.
    public func setPalette(_ palette: Palette) {
        self.palette = palette
        panelEmitters.send(panelState())
    }
    /// Whether to ask TDLib (off in demo mode).
    public var loadsFromServer = true { didSet { sets.loadsFromServer = loadsFromServer; customEmoji.loadsFromServer = loadsFromServer } }
    /// The custom emoji and the sticker sets, shared by every screen.
    public let customEmoji: CustomEmoji
    public let sets: StickerSets
    /// The tab shown: "emoji", "stickers" or "gifs".
    public private(set) var tab = "emoji" { didSet { if tab != oldValue { onTab?(tab) } } }
    /// Told the tab shown, to keep it for the next start.
    public var onTab: ((String) -> Void)?
    /// Asked to close the popover (a GIF's menu, the page of Premium).
    public var onClose: (() -> Void)?
    /// Where the panel is: the column has its own glass; in the popover the panel draws it, and a gradient under the tabs
    /// (EntertainmentSidebarPicker); alone, for the text of a message being edited, the emoji page draws it (EmojiesController's glassSurface).
    public enum Place { case column, popover, emojiAlone }
    public private(set) var place = Place.column
    public func setPlace(_ place: Place) {
        guard place != self.place else { return }
        self.place = place
        panelEmitters.send(panelState())
        shellEmitters.send(shellState())
        publishEmoji()
    }
    /// The popover's place: over the emoji button's 40 points, 5 past its right end and 17 above it, and never nearer than 12 to the
    /// window's edges (ChatInputActionsShared.entertainmentPopoverRect, Popover.updatePopoverFrame).
    public static func popoverFrame(button: CGRect, window: CGSize) -> CGRect {
        let width: CGFloat = 350, height = min(max(window.height - 250, 300), 550)
        let x = min(max(12, button.maxX + 5 - width), window.width - width - 10), y = min(max(12, button.minY - 17 - height), window.height - height - 10)
        return CGRect(x: max(0, x).rounded(), y: max(0, y).rounded(), width: width, height: height)
    }

    /// The panel is about to be shown: the pack an emoji was last taken from comes to the top (scrollToOnNextAppear).
    public func willAppear() {
        isWanted = true
        loadGroup()
        guard let pack = lastPack else { return }
        lastPack = nil
        onSelectPack?(pack)
    }
    /// The pack of the emoji taken last.
    var lastPack: String?
    /// The emoji page selects a pack's tab and scrolls to it.
    public var onSelectPack: ((String) -> Void)?
    /// An emoji was clicked: the host puts it into the composer at the caret.
    public var onEmoji: ((String) -> Void)?
    /// A custom emoji was clicked: its id and the emoji it stands for, for the composer.
    public var onCustomEmoji: ((Int64, String) -> Void)?
    /// A pack's name was clicked, or "View Emoji Set" picked: the host opens the set's window.
    public var onOpenSet: ((Int64) -> Void)?
    /// Something for Telegram Premium only was clicked.
    public var onPremium: (() -> Void)?
    /// Puts text on the clipboard.
    public var copy: ((String) -> Void)?
    /// A sticker or GIF was clicked: the host sends it (TDLib's sticker and animation objects).
    public var onSendSticker: ((TDObject, SendWay) -> Void)?
    public var onSendGif: ((TDObject, SendWay) -> Void)?
    /// Asks for a caption and sends the GIF with it; the closure tells the page that it was sent.
    public var onCaptionGif: ((TDObject, @escaping () -> Void) -> Void)?
    /// Saves a GIF to a file of the user's choice.
    public var onSaveGif: ((TDObject) -> Void)?
    /// A notice: title (may be empty) and text.
    public var onNotice: ((String, String) -> Void)?
    public var onCreateSticker: (() -> Void)?
    /// An icon of the app in the theme's colour, for the sticker search's categories.
    public var icon: ((String) -> LoomCGImage?)?
    /// The name of a chat's picture, for the tab of the open group's stickers.
    public var avatar: ((ChatSummary) -> String)?
    /// A page asks its list to scroll so that the row with this key is at the top (`offset` points below it).
    public var onScroll: ((String, Value, CGFloat) -> Void)?
    /// The emoji page's row at the top of its list, when the host can tell.
    public var topEmojiRow: (() -> String?)?
    /// The chat the panel sends to, for the restriction texts.
    public var chatId: Int64? { didSet { if chatId != oldValue { publishChat() } } }

    public init(account: Account, strings: Strings, palette: Palette, directory: URL, customEmoji: CustomEmoji? = nil) {
        self.account = account
        let customEmoji = customEmoji ?? CustomEmoji(account: account, palette: palette)
        self.customEmoji = customEmoji
        sets = StickerSets(account: account, customEmoji: customEmoji)
        self.strings = strings
        self.palette = palette
        self.file = directory.appendingPathComponent("alkugram-emoji.json")
        loadRecents()
        sets.watch { [weak self] in
            guard let self else { return }
            self.publishEmoji()
            if let pack = self.awaitedPack, self.sets.installed.contains(where: { $0.int("id") == pack }) {
                self.awaitedPack = nil
                DispatchQueue.main.async { [weak self] in self?.onSelectPack?(String(pack)) }
            }
        }
    }

    /// Off until the panel is first shown: its pages are there from the start, and all the packs with their stickers
    /// (thousands, about a hundred megabytes with what TDLib keeps of them) are not read for a panel nobody opened.
    public var isWanted = true {
        didSet {
            guard isWanted, !oldValue else { return }
            let bodies = whenWanted
            whenWanted = []
            bodies.forEach { $0(self) }
        }
    }
    private var whenWanted: [(Entertainment) -> Void] = []
    /// Now, or when the panel is first shown.
    func wanted(_ body: @escaping (Entertainment) -> Void) {
        if isWanted { body(self) } else { whenWanted.append(body) }
    }

    // MARK: - Libraries

    public static let libraryNames = ["emojies", "stickerPanel", "gifPanel", "account", "entertainmentPanel", "entertainmentSidebar", "motion", "ui"]

    final class Emitters {
        var list: [UUID: (Value) -> Void] = [:]
        func add(_ emit: @escaping (Value) -> Void) -> () -> Void {
            let id = UUID()
            list[id] = emit
            return { [weak self] in self?.list.removeValue(forKey: id) }
        }
        func send(_ value: Value) { for emit in list.values { emit(value) } }
    }

    let panelEmitters = Emitters(), emojiEmitters = Emitters(), packsEmitters = Emitters(), savedGifEmitters = Emitters()
    let chatEmitters = Emitters(), premiumEmitters = Emitters(), shellEmitters = Emitters(), restrictionEmitters = Emitters()

    public func install(into libraries: LoomLibraries) {
        func source(_ name: String, _ emitters: Emitters, _ value: @escaping (Entertainment, [Value]) -> Value) {
            libraries.implementSource(name) { [weak self] args, _, emit in
                guard let self else { return {} }
                emit(value(self, args))
                return emitters.add(emit)
            }
        }
        func constant(_ name: String, _ value: Value) {
            libraries.implementSource(name) { _, _, emit in
                emit(value)
                return {}
            }
        }
        func ignore(_ names: [String]) {
            for name in names { libraries.implementAction(name) { _, call in call.reply() } }
        }

        // entertainmentSidebar / entertainmentPanel (entertainment.sidebar.loom, entertainment.panel.loom)
        source("entertainmentSidebar.canSendMessages", chatEmitters) { panel, _ in .bool(panel.canSend) }
        ignore(["entertainmentSidebar.pickerWillAppear", "entertainmentSidebar.pickerDidAppear",
                "entertainmentSidebar.pickerWillDisappear", "entertainmentSidebar.pickerDidDisappear"])
        source("entertainmentPanel.state", panelEmitters) { panel, _ in panel.panelState() }
        source("entertainmentPanel.shell", shellEmitters) { panel, _ in panel.shellState() }
        constant("entertainmentPanel.premium", .null)
        libraries.implementAction("entertainmentPanel.show") { [weak self] args, call in
            self?.select(args.first?.asString ?? "emoji")
            call.reply()
        }
        libraries.implementAction("entertainmentPanel.selected") { [weak self] args, call in
            if let self, let index = args.first?.asInt, Self.tabs.indices.contains(index) { self.tab = Self.tabs[index] }
            call.reply()
        }
        libraries.implementAction("entertainmentPanel.scrollUp") { [weak self] args, call in
            self?.scrollUp(args.first?.asString ?? "")
            call.reply()
        }
        ignore(["entertainmentPanel.paging", "entertainmentPanel.closePremium", "entertainmentPanel.premiumBoarding"])
        source("account.isPremium", premiumEmitters) { panel, _ in .bool(panel.isPremium) }

        installEmoji(into: libraries)
        installStickers(into: libraries)
        installGifs(into: libraries)
    }

    static let tabs = ["emoji", "stickers", "gifs"]

    func panelState() -> Value {
        let c = palette["background"]
        return .record([
            "tabs": .list(Self.tabs.map { .string($0) }), "edge": .bool(place == .popover),
            "backing": .record(["red": .double(c.r), "green": .double(c.g), "blue": .double(c.b)]),
            "overrideDark": .null, "dark": .bool(palette.isDark),
        ])
    }

    func shellState() -> Value {
        .record(["floating": .bool(place == .popover), "liquidGlass": .bool(true), "blurEnabled": .bool(true), "liteBlur": .bool(!MacGlass.blurs)])
    }

    /// The tab after this one, and the first after the last.
    public func selectNext() { select(Self.tabs[((Self.tabs.firstIndex(of: tab) ?? 0) + 1) % Self.tabs.count]) }

    /// Shows a tab (the segments, or the host's `--panel` option).
    public func select(_ name: String) {
        guard Self.tabs.contains(name) else { return }
        tab = name
        onSelect?(Self.tabs.firstIndex(of: name) ?? 0)
    }
    /// Tells the panel document to page to a tab (its `pick` event).
    public var onSelect: ((Int) -> Void)?

    func scrollUp(_ page: String) {
        switch page {
        case "emoji": onScroll?("emoji", .string(emojiRows.first?.id ?? ""), 46)
        case "stickers": onScroll?("stickers", .string(stickerRowOffsets.first?.key ?? ""), 46)
        case "gifs": onScroll?("gifs", .string(gifRowIds.first ?? ""), 46)
        default: break
        }
    }

    public var isPremium: Bool {
        guard let me = account.store.myId else { return false }
        return account.store.users[me]?.isPremium ?? false
    }

    var chat: ChatSummary? { chatId.flatMap { account.store.chats[$0] } }

    /// What the open chat's rights let the user send; the host gives the pane's, which know of boosts.
    public lazy var permissions: (ChatSummary) -> SendPermissions = { [account] chat in
        SendPermissions(chat: chat.raw.object("permissions"), status: Self.status(chat, account.store))
    }
    static func status(_ chat: ChatSummary, _ store: Store) -> TDObject? {
        let type = chat.raw.object("type")
        if let id = type?.int("supergroup_id") { return store.supergroups[id]?.object("status") }
        return type?.int("basic_group_id").flatMap { store.basicGroups[$0]?.object("status") }
    }

    /// Whether the open chat takes anything from the user (the sidebar shows only then: ChatController.canShowEntertainmentSidebar).
    public var canSend: Bool {
        guard let chat else { return false }
        let type = chat.raw.object("type"), status = Self.status(chat, account.store)
        if type?.bool("is_channel") == true {
            return status?.type == "chatMemberStatusCreator"
                || (status?.type == "chatMemberStatusAdministrator" && status?.object("rights")?.bool("can_post_messages") == true)
        }
        return !["chatTypeBasicGroup", "chatTypeSupergroup"].contains(type?.type ?? "") || permissions(chat).canSendSomething
    }

    /// The text the sticker and GIF pages show where the chat forbids them (permissionText(.banSendStickers)): never in a channel
    /// the user posts to, and to a group's administrators its members' limits do not apply.
    func restriction() -> String {
        guard let chat, chat.raw.object("type")?.bool("is_channel") != true, ["chatTypeBasicGroup", "chatTypeSupergroup"].contains(chat.raw.object("type")?.type ?? ""),
              permissions(chat).denial(.other) != nil else { return "" }
        return strings("Channel.Persmission.Denied.SendStickers.DefaultRestrictedText", fallback: "Sending stickers is not allowed in this group.")
    }

    /// The chat's rights may have changed: the pages are told when they did.
    public func refreshChat() {
        let now = (canSend, restriction())
        guard told == nil || told! != now else { return }
        publishChat()
    }

    /// The sticker set and emoji pack the open group set for its members (supergroupFullInfo); read when the panel is shown.
    public func loadGroup() {
        guard groupOf != chatId else { return }
        groupOf = chatId
        if groupStickers != nil { groupStickers = nil; publishPacks() }
        if groupEmoji != nil { groupEmoji = nil; publishEmoji() }
        guard loadsFromServer, let chatId, chat?.raw.object("type")?.type == "chatTypeSupergroup", chat?.raw.object("type")?.bool("is_channel") != true else { return }
        Task { @MainActor [weak self] in
            guard let self, let full = await self.account.fullInfo(chatId) else { return }
            let regular = full.int("sticker_set_id") ?? 0, emoji = full.int("custom_emoji_sticker_set_id") ?? 0
            let found = await StickerSets.sets([regular, emoji].filter { $0 != 0 }, self.account.client)
            guard self.chatId == chatId else { return }
            if let set = found.first(where: { $0.int("id") == regular }) { self.groupStickers = set; self.publishPacks() }
            if let set = found.first(where: { $0.int("id") == emoji }) { self.customEmoji.adopt(set.objects("stickers")); self.groupEmoji = set; self.publishEmoji() }
        }
    }

    func publishChat() {
        told = (canSend, restriction())
        chatEmitters.send(.bool(canSend))
        restrictionEmitters.send(.string(restriction()))
    }

    private var told: (Bool, String)?

    // The emoji page: its rows' places (for the section tabs), the search and the categories.
    var emojiRows: [EmojiRow] = []
    var emojiSearch: [String]?
    var emojiSearchLoading = false
    /// The search's custom emoji.
    var customSearch: [(id: Int64, alt: String)] = []
    /// The packs the search found by their names.
    var packSearch: [TDObject] = []
    var customSearchMore = false
    var moreCustom: (() -> Void)?
    /// A pack just added, to scroll to once it is among the user's.
    var awaitedPack: Int64?
    /// The open group's own sticker set and emoji pack.
    var groupStickers: TDObject?, groupEmoji: TDObject?
    private var groupOf: Int64?
    /// The folded packs the user opened.
    var unfoldedPacks = Set<String>()
    var emojiQueryGeneration = 0
    var emojiCategories: [EmojiCategory] = []
    var categoriesRequested = false
    // The sticker and GIF pages: what TDLib gave, the media names the documents draw, the pictures.
    var favoriteStickers: [TDObject] = []
    var recentStickers: [TDObject] = []
    var stickerSets: [TDObject] = []
    var stickersRequested = false
    var stickerCategories: [EmojiCategory] = []
    var stickerSearch = 0
    var gifSearch = 0
    /// The user id of @gif, once it was asked for.
    var gifBot: Int64?
    /// Runs once the sticker page has the sets again.
    var afterReload: (() -> Void)?
    var stickerRowOffsets: [(key: String, minY: CGFloat)] = []
    var savedGifs: [TDObject] = []
    var gifs: [String: TDObject] = [:]
    var gifsRequested = false
    var gifsLoaded = false
    var gifRowIds: [String] = []
    var media: [String: TDObject] = [:]
    var pictures: [String: LoomCGImage] = [:]
    var downloaded: [Int64: String] = [:]
    var pictureRequests = Set<Int64>()
    var gifWaits: [Int64: [(String) -> Void]] = [:]
    /// A picture arrived: the host redraws the media slots with that name.
    var onPicture: ((String) -> Void)?
    private var layers: [WeakLayer] = []
    struct WeakLayer { weak var layer: StillMediaLayer? }

    /// The hosted layer for a page's `Media` slot (sticker and GIF pictures), for `LoomView.hostedLayers`.
    public func hostedLayer(_ element: Element) -> LoomHostedLayer? {
        if let layer = customEmoji.hostedLayer(element) { return layer }
        let name = element.style.image
        if name.hasPrefix("lottie:") || name.hasPrefix("news-drop:") { return AuthAnimationLayer.make(name) }
        guard name.hasPrefix("stickerPanel:") || name.hasPrefix("gifPanel:") else { return nil }
        if name.hasPrefix("gifPanel:") {
            return GifCellLayer(picture: { [weak self] in self?.picture($0) }, file: { [weak self] in self?.gifFile($0, done: $1) }, remember: { [weak self] layer in self?.remember(layer) })
        }
        let layer = StillMediaLayer { [weak self] in self?.picture($0) }
        remember(layer)
        return layer
    }

    /// `layer` is redrawn when its picture arrives.
    private func remember(_ layer: StillMediaLayer) {
        layers.removeAll { $0.layer == nil }
        layers.append(WeakLayer(layer: layer))
        if onPicture == nil {
            onPicture = { [weak self] name in
                for entry in self?.layers ?? [] where entry.layer?.name == name { entry.layer?.refresh() }
            }
        }
    }

    /// Runs `body` again in a second, while TDLib is not signed in yet (the pages subscribe at launch).
    func afterSignIn(_ body: @escaping (Entertainment) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in if let self { body(self) } }
    }

    // MARK: - Recent emoji (InAppSettings/RecentUsedEmoji.swift)

    let file: URL
    var recent: [String] = []
    /// The custom emoji used last (RecentUsedEmoji.animated), with the emoji each stands for.
    var recentCustom: [(id: Int64, alt: String)] = []
    var skinTones: [String: String] = [:]

    static let defaultRecent = ["😂", "😘", "❤️", "😍", "😊", "🤔", "😁", "👍", "☺️", "😔", "😄", "😭", "💋", "😒", "😳", "😜", "🙈",
                                "😉", "😃", "😢", "😝", "😱", "😡", "😏", "😞", "😅", "😚", "🙊", "😌", "😀", "😋", "😆", "🌚", "😐",
                                "😕", "👎", "🎲", "🎯"]

    func loadRecents() {
        if let data = try? Data(contentsOf: file), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            recent = object["e"] as? [String] ?? Self.defaultRecent
            skinTones = object["sm"] as? [String: String] ?? [:]
            recentCustom = (object["ae"] as? [[String]] ?? []).compactMap { pair in pair.count == 2 ? Int64(pair[0]).map { ($0, pair[1]) } : nil }
        } else {
            recent = Self.defaultRecent
        }
    }

    func saveRecents() {
        guard let data = try? JSONSerialization.data(withJSONObject: ["e": recent, "sm": skinTones, "ae": recentCustom.map { [String($0.id), $0.alt] }]) else { return }
        try? data.write(to: file, options: .atomic)
    }

    /// recentEmojiUsing: the emoji moves to the front; the list keeps the Mac's 35.
    public func used(_ emoji: String) {
        let key = Self.stripped(emoji)
        recent.removeAll { Self.stripped($0) == key }
        recent.insert(emoji, at: 0)
        if recent.count > 35 { recent.removeLast(recent.count - 35) }
        saveRecents()
        publishEmoji()
    }

    /// saveAnimatedUsedEmoji: the custom emoji moves to the front; the list keeps the Mac's 32.
    public func used(custom id: Int64, alt: String) {
        recentCustom.removeAll { $0.id == id }
        recentCustom.insert((id, alt), at: 0)
        if recentCustom.count > 32 { recentCustom.removeLast(recentCustom.count - 32) }
        saveRecents()
        publishEmoji()
    }

    /// An emoji without skin tone modifiers and variation selectors, for comparing.
    static func stripped(_ emoji: String) -> String {
        String(String.UnicodeScalarView(emoji.unicodeScalars.filter { !(0x1F3FB...0x1F3FF).contains($0.value) && $0.value != 0xFE0F }))
    }

    static let skinModifiers = ["🏻", "🏼", "🏽", "🏾", "🏿"]

    /// Whether an emoji takes a skin tone: its first scalar is an emoji modifier base and it is not a sequence of
    /// several people.
    static func takesSkinTone(_ emoji: String) -> Bool {
        guard let first = emoji.unicodeScalars.first, first.properties.isEmojiModifierBase else { return false }
        return emoji.unicodeScalars.filter { $0.properties.isEmojiModifierBase }.count == 1
    }

    static func withSkinTone(_ emoji: String, _ modifier: String) -> String {
        guard !modifier.isEmpty, let first = emoji.unicodeScalars.first else { return emoji }
        var scalars = String.UnicodeScalarView([first])
        scalars.append(contentsOf: modifier.unicodeScalars)
        scalars.append(contentsOf: emoji.unicodeScalars.dropFirst().filter { $0.value != 0xFE0F })
        return String(scalars)
    }
}

/// A view a document shows in a `Media` slot: the sidebar's `entertainment:picker` (the panel) and the panel's
/// `entertainment.page:<tab>` (the pages), as the Mac's EntertainmentSidebarPicker and panel controller embed them.
public final class EmbeddedView: LoomNativeControl {
    public let view: LoomPlatformView
    public init(_ view: LoomPlatformView) { self.view = view }
    public func update(_ element: Element, theme: LoomTheme, animated: Bool) {}
}

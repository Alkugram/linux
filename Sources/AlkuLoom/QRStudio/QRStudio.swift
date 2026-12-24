import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomLinux
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// The QR studio (the Mac's QrStudioController: its qr.studio.loom, run as it is, over the `qrStudio` library): a code in the
/// colours of a chat theme or a backdrop, over emoji or a collectible gift, to save, copy and send as a picture. The look of
/// one's own profile and of one's public groups and channels is kept by Telegram (`setProfileShareTheme`: whoever opens their
/// code sees it); any other code's look is kept on this computer.
public final class QRStudio {
    public struct Subject {
        /// Whose code it is; nil for a link of its own (an invite link, a folder's).
        public var peer: Int64?
        public var link: String
        /// Without the @; "" shows none.
        public var username: String
        public var canEdit: Bool

        public init(peer: Int64?, link: String, username: String = "", canEdit: Bool) {
            (self.peer, self.link, self.username, self.canEdit) = (peer, link, username, canEdit)
        }
    }

    let account: Account, emoji: CustomEmoji, modals: ModalHost, strings: Strings, settings: LocalSettings, icons: IconStore
    public var palette: Palette
    public var scale = 2.0
    public var prepare: (Entertainment) -> Void = { _ in }
    public var onPremium: () -> Void = {}
    public var onGiftShop: () -> Void = {}
    public var onCopyLink: (String) -> Void = { _ in }
    /// These get a JPEG's path; the first two answer whether it worked.
    public var onCopyImage: (String) -> Bool = { _ in false }
    public var onSaveImage: (String) -> Bool = { _ in false }
    public var onShareImage: (_ path: String, _ link: String) -> Void = { _, _ in }
    /// The open window, for checks.
    public private(set) weak var modal: Modal?
    private(set) var session: Session?

    public init(account: Account, emoji: CustomEmoji, icons: IconStore, modals: ModalHost, strings: Strings, settings: LocalSettings = .shared, palette: Palette) {
        self.account = account
        self.emoji = emoji
        self.icons = icons
        self.modals = modals
        self.strings = strings
        self.settings = settings
        self.palette = palette
    }

    public func open(_ subject: Subject) {
        session?.flush()
        let session = Session(self, subject)
        self.session = session
        let opened = modals.open("qr.studio", libraries: ["qrStudio"], implement: { session.install($0) }) { [weak self] _ in
            session.flush()
            if self?.session === session { self?.session = nil }
        }
        modal = opened
        guard let view = opened?.view else { return }
        let own = view.hostedLayers
        view.hostedLayers = { [emoji] in session.hostedLayer($0) ?? emoji.hostedLayer($0) ?? own?($0) }
        view.media = { session.control($0, $1) }
        view.updateNow()
        LoomTransaction.flush()
        session.load()
    }

    /// "qrStudio:close:dark", "qrStudio:theme:<id>", "qrStudio:palette:<id>", "qrStudio:toast:<name>".
    public func image(_ name: String) -> LoomCGImage? { session?.image(name) }

    // MARK: Looks

    /// What was chosen, as it is kept.
    struct Look: Equatable {
        enum Kind: Int { case color, emoji, gift }
        /// "u:😀" or "c:<custom emoji id>".
        var kind = Kind.color, theme: String?, backdrop: Int?, emoji: [String] = [], gift: String?
        static let mostEmoji = 6

        init() {}
        init(_ saved: [String: Any]?) {
            kind = Kind(rawValue: (saved?["kind"] as? NSNumber)?.intValue ?? 0) ?? .color
            theme = saved?["theme"] as? String
            backdrop = (saved?["backdrop"] as? NSNumber)?.intValue
            emoji = saved?["emoji"] as? [String] ?? []
            gift = saved?["gift"] as? String
        }
        var saved: [String: Any] {
            var out: [String: Any] = ["kind": kind.rawValue, "emoji": emoji]
            out["theme"] = theme
            out["backdrop"] = backdrop
            out["gift"] = gift
            return out
        }

        /// A `ProfileShareTheme`; the gift's id is found among the owner's gifts by its own.
        init?(server: TDObject?) {
            guard let server else { return nil }
            if server.type == "profileShareThemeUpgradedGift" { kind = .gift; gift = server.object("gift")?.string("id") ?? server.object("gift")?.int("id").map(String.init); return }
            guard server.type == "profileShareThemeEmoji" else { return nil }
            emoji = server.objects("emojis").compactMap { $0.type == "emojiTypeRegular" ? $0.string("emoji").map { "u:" + $0 } : $0.int("custom_emoji_id").map { "c:\($0)" } }
            kind = emoji.isEmpty ? .color : .emoji
            backdrop = server.bool("use_default_background") ? nil : Int(server.int("background_backdrop_id") ?? 0)
        }

        /// An `InputProfileShareTheme`, or null for the usual look (QrStudioLookSettings.serverLook): a chat theme is not among
        /// the looks Telegram keeps, and custom emoji are Premium's.
        func input(premium: Bool, receivedGift: String?) -> Any {
            func emoji(_ list: [String]) -> Any {
                let shown = theme == nil ? backdrop : nil
                guard !list.isEmpty || shown != nil else { return NSNull() }
                return ["@type": "inputProfileShareThemeEmoji", "use_default_background": shown == nil, "background_backdrop_id": shown ?? 0,
                        "emojis": list.map { $0.hasPrefix("u:") ? ["@type": "emojiTypeRegular", "emoji": String($0.dropFirst(2))] : ["@type": "emojiTypeCustomEmoji", "custom_emoji_id": String($0.dropFirst(2))] }] as [String: Any]
            }
            switch kind {
            case .color: return emoji([])
            case .emoji: return emoji(Array(self.emoji.filter { premium || $0.hasPrefix("u:") }.prefix(Self.mostEmoji)))
            case .gift: return receivedGift.map { ["@type": "inputProfileShareThemeUpgradedGift", "received_gift_id": $0] as [String: Any] } ?? NSNull()
            }
        }

        /// QrStudioLook.toggleEmoji: one always stays, a seventh takes the first one's place.
        mutating func toggle(_ item: String) {
            if let i = emoji.firstIndex(of: item) {
                if emoji.count > 1 { emoji.remove(at: i) } else if kind == .emoji { return }
            } else {
                emoji = emoji.suffix(Self.mostEmoji - 1) + [item]
            }
            kind = .emoji
        }
    }
}

extension QRStudio {
    /// One open window.
    final class Session {
        private let owner: QRStudio
        private(set) var subject: Subject
        private(set) var look = Look()
        private var saved = Look()
        private var isLoaded = false, isTemporary = false
        private var emit: ((Value) -> Void)?
        private(set) var size = CGSize(width: 400, height: 740)
        private var themes: [(id: String, background: ChatBackground)] = []
        private var backdrops: [QRPalette] = []
        private struct Gift { var received: String?; var raw: TDObject; var look: GiftArt.Look; var id: String }
        private var gifts: [Gift] = []
        private var nextGifts: String? = "", giftsLoading = false, giftsLoaded = false
        private var tab: String?
        private var toast: (id: Int, icon: String, kind: String)?
        private var bounce = 0
        /// Emoji and stickers drawn once, by file and colour.
        private var pictures: [String: Bitmap] = [:], asked = Set<String>()
        private var images: [String: LoomCGImage] = [:]
        private var stage: Still?, code: Still?
        private var drawn = "", drawing = false, again = false
        private var panel: (page: Entertainment, control: EmbeddedView)?

        init(_ owner: QRStudio, _ subject: Subject) {
            self.owner = owner
            self.subject = subject
            themes = (owner.account.store.latest["updateEmojiChatThemes"]?.objects("chat_themes") ?? []).compactMap { theme in
                guard let id = theme.string("name"), let background = ChatBackground(theme.object("light_settings")?.object("background")), !background.colors.isEmpty else { return nil }
                return (id, background)
            }
        }

        var isReady: Bool { isLoaded }
        private var isMe: Bool { subject.peer != nil && subject.peer == owner.account.store.myId }
        private var key: String { "qrStudio." + (subject.peer.map { String($0) } ?? "links") }
        /// Whether Telegram keeps this one's look: only of who has a username.
        private var isPublic: Bool { subject.canEdit && subject.peer != nil && !subject.username.isEmpty }
        private var isPremium: Bool { owner.account.store.myId.flatMap { owner.account.store.users[$0] }?.raw.bool("is_premium") == true }

        // MARK: Loading

        func load() {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let client = self.owner.account.client
                async let backdrops = try? client.request(TDObject("getProfileShareThemeBackdrops"))
                var server: Look?
                if let peer = self.subject.peer {
                    var full: TDObject?
                    if peer > 0 { full = try? await client.request(TDObject("getUserFullInfo", ["user_id": peer])) }
                    else if let group = self.owner.account.store.chats[peer]?.raw.object("type")?.int("supergroup_id") { full = try? await client.request(TDObject("getSupergroupFullInfo", ["supergroup_id": group])) }
                    if let theme = full?.object("share_theme") {
                        server = Look(server: theme)
                        // The gift of someone else's look is not among one's own.
                        if let gift = theme.object("gift") { self.add(received: nil, gift) }
                    }
                }
                self.backdrops = (await backdrops)?.objects("backdrops").compactMap { item in
                    guard let colors = item.object("colors") else { return nil }
                    func color(_ key: String) -> UInt32 { UInt32(truncatingIfNeeded: colors.int(key) ?? 0) & 0xffffff }
                    return QRPalette(backdrop: Int(item.int("id") ?? 0), center: color("center_color"), edge: color("edge_color"), pattern: color("symbol_color"), text: color("text_color"))
                } ?? []
                self.look = server ?? Look(self.owner.settings.value(self.key) as? [String: Any])
                self.saved = self.look
                // Without a username the account's code is a link that ends (the Mac's temporary contact token).
                if self.isMe, self.subject.link.isEmpty, let link = try? await client.request(TDObject("getUserLink", ["remove_messages_fee": false, "return_permanent_link": false, "revoke_previous_links": false])) {
                    self.subject.link = link.string("url") ?? ""
                    self.isTemporary = true
                }
                self.isLoaded = true
                self.changed()
                if self.look.kind == .gift { self.loadGifts() }
            }
        }

        private func add(received: String?, _ raw: TDObject) {
            guard let look = GiftArt.Look(raw), let id = raw.string("id") ?? raw.int("id").map(String.init) else { return }
            if let i = gifts.firstIndex(where: { $0.id == id }) { if gifts[i].received == nil { gifts[i].received = received }; return }
            gifts.append(Gift(received: received, raw: raw, look: look, id: id))
            owner.emoji.register("qrStudio.giftSticker:" + id, raw.object("model")?.object("sticker"))
        }

        func loadGifts() {
            guard let me = owner.account.store.myId, let offset = nextGifts, !giftsLoading else { return }
            giftsLoading = true
            owner.account.client.send(TDObject("getReceivedGifts", [
                "business_connection_id": "", "owner_id": Account.sender(me), "collection_id": 0, "exclude_unsaved": false, "exclude_saved": false, "exclude_unlimited": true, "exclude_upgradable": true,
                "exclude_non_upgradable": true, "exclude_upgraded": false, "exclude_without_colors": false, "exclude_hosted": true, "sort_by_price": false, "offset": offset, "limit": 50,
            ])) { [weak self] result in
                guard let self else { return }
                self.giftsLoading = false
                self.giftsLoaded = true
                self.nextGifts = result.type == "receivedGifts" ? result.string("next_offset").flatMap { $0.isEmpty ? nil : $0 } : nil
                for item in result.objects("gifts") {
                    if item.object("gift")?.type == "sentGiftUpgraded", let raw = item.object("gift")?.object("gift") { self.add(received: item.string("received_gift_id"), raw) }
                }
                self.changed()
                LoomTransaction.flush()
            }
        }

        // MARK: The library

        func install(_ libraries: LoomLibraries) {
            libraries.implementSource("qrStudio.state") { [weak self] _, _, emit in
                self?.emit = emit
                self?.publish()
                return { [weak self] in self?.emit = nil }
            }
            // The price of a message and codes that waive it: not here, and `hasPaidPrice` never shows the pill.
            libraries.implementSource("qrStudio.pill") { _, _, _ in {} }
            func action(_ name: String, _ body: @escaping (Session, [Value]) -> Void) {
                libraries.implementAction("qrStudio." + name) { [weak self] args, call in
                    call.reply()
                    if let self { body(self, args); LoomTransaction.flush() }
                }
            }
            for name in ["codeAction", "pan"] { action(name) { _, _ in } }
            action("flush") { me, _ in me.flush() }
            action("setSheet") { me, args in
                me.tab = args.first?.isTruthy == true ? args.last?.asString : nil
                if me.tab == "gift", !me.giftsLoaded { me.loadGifts() }
                me.publish()
            }
            action("selectTheme") { me, args in me.choose { $0.theme = args.first?.asString; $0.kind = .color } }
            action("selectPalette") { me, args in me.choose { $0.backdrop = args.first?.asString.flatMap { Int($0.dropFirst(2)) }; $0.theme = nil; $0.kind = .color } }
            action("selectGift") { me, args in me.choose { $0.gift = args.first?.asString; $0.kind = .gift } }
            action("loadMoreGifts") { me, _ in me.loadGifts() }
            action("openGiftShop") { me, _ in me.owner.onGiftShop() }
            action("openPremium") { me, _ in me.owner.onPremium() }
            action("dismissToast") { me, _ in me.toast = nil; me.publish() }
            action("copyLink") { me, _ in me.owner.onCopyLink(me.subject.link); me.say("link", "linkCopied") }
            action("copyImage") { me, _ in me.poster { path in let ok = path.map { me.owner.onCopyImage($0) } ?? false; me.say(ok ? "image" : "info", ok ? "imageCopied" : "somethingWentWrong") } }
            action("saveImage") { me, _ in me.save() }
            action("shareImage") { me, _ in me.poster { path in if let path { me.owner.onShareImage(path, me.subject.link) } else { me.say("info", "somethingWentWrong") } } }
        }

        func save() { poster { [weak self] path in if let self, !(path.map { self.owner.onSaveImage($0) } ?? false) { self.say("info", "somethingWentWrong") } } }

        private func say(_ icon: String, _ kind: String) {
            let id = (toast?.id ?? 0) + 1
            toast = (id, icon, kind)
            publish()
            LoomTransaction.flush()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, self.toast?.id == id else { return }
                self.toast = nil
                self.publish()
                LoomTransaction.flush()
            }
        }

        func choose(_ body: (inout Look) -> Void) {
            guard subject.canEdit else { return }
            let old = look
            body(&look)
            guard look != old else { return }
            bounce += 1
            changed()
        }

        /// Keeps the chosen look: here, and for a public one at Telegram.
        func flush() {
            guard isLoaded, subject.canEdit, look != saved else { return }
            saved = look
            owner.settings.set(key, look.saved)
            guard isPublic, let peer = subject.peer else { return }
            let theme = look.input(premium: isPremium, receivedGift: gifts.first { $0.id == look.gift }?.received)
            owner.account.client.send(TDObject("setProfileShareTheme", ["chat_id": peer, "theme": theme])) { [owner] result in
                if result.type == "error" { owner.modals.toast(owner.strings("UnknownError", fallback: "An error occurred. Please try again later.")) }
            }
        }

        // MARK: The look as pictures

        private var palette: QRPalette { backdrops.first { $0.id == look.backdrop } ?? backdrops.first { $0.id == 0 } ?? .fallback }

        /// What is drawn now; pictures that are not here yet are left out and draw again when they come.
        func art() -> QRStudioArt {
            let palette = palette
            var backdrop = QRStudioArt.Backdrop.color(palette)
            if let theme = themes.first(where: { $0.id == look.theme }) { backdrop = .theme(id: theme.id, theme.background, path: owner.emoji.path(theme.background.file) { [weak self] in self?.changed() }) }
            switch look.kind {
            case .color: break
            case .emoji where !look.emoji.isEmpty: backdrop = .emoji(look.emoji.map { picture($0, ink: palette.ink) }, palette)
            case .gift:
                if let gift = gifts.first(where: { $0.id == look.gift }) {
                    backdrop = .gift(inner: gift.look.center, outer: gift.look.edge, pattern: gift.look.pattern, symbol: sticker(gift.look.symbol, 32, gift.look.pattern), model: sticker(gift.raw.object("model")?.object("sticker"), 94, nil))
                }
            default: break
            }
            return QRStudioArt(backdrop: backdrop, link: subject.link, username: subject.username)
        }

        private func picture(_ item: String, ink: RGBA) -> Bitmap? {
            let what = String(item.dropFirst(2))
            if item.hasPrefix("c:") {
                guard let id = Int64(what) else { return nil }
                guard let known = owner.emoji.sticker(id) else {
                    if asked.insert(item).inserted { wait(id) }
                    return nil
                }
                return sticker(known, 54, known.object("full_type")?.bool("needs_repainting") == true ? ink : nil)
            }
            if let ready = pictures[item] { return ready }
            let side = Int(54 * 3)
            let made = CustomEmoji.glyphPixels(what, width: side, height: side).flatMap { Bitmap(bgra: $0, width: side, height: side, stride: side * 4) }
            pictures[item] = made
            return made
        }

        /// A custom emoji TDLib is asked about.
        private func wait(_ id: Int64, _ tries: Int = 0) {
            owner.emoji.load([id])
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                guard let self else { return }
                if self.owner.emoji.sticker(id) != nil { self.changed(); LoomTransaction.flush() } else if tries < 50 { self.wait(id, tries + 1) }
            }
        }

        private func sticker(_ sticker: TDObject?, _ points: Double, _ tint: RGBA?) -> Bitmap? {
            guard let file = sticker?.object("sticker"), let id = file.int("id") else { return nil }
            let key = "\(id):\(tint?.rgbHex ?? "")"
            if let ready = pictures[key] { return ready }
            guard let path = owner.emoji.path(file, then: { [weak self] in self?.changed() }), asked.insert(key).inserted else { return nil }
            let side = Int(points * 3)
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let pixels = GiftArt.frame(path, side).map { p in tint.map { StickerPixels.repaint(p, $0) } ?? p }
                DispatchQueue.main.async {
                    guard let self, let pixels else { return }
                    self.pictures[key] = Bitmap(bgra: pixels, width: side, height: side, stride: side * 4)
                    self.changed()
                    LoomTransaction.flush()
                }
            }
            return nil
        }

        private func poster(_ done: @escaping (String?) -> Void) {
            let art = art(), size = size
            guard !art.link.isEmpty else { done(nil); return }
            DispatchQueue.global(qos: .userInitiated).async {
                let path = art.writePoster(screen: size)
                DispatchQueue.main.async { done(path); LoomTransaction.flush() }
            }
        }

        // MARK: Showing it

        func changed() {
            publish()
            draw()
        }

        /// Draws the stage and the code beside the main thread, one round at a time.
        private func draw() {
            guard stage != nil, isLoaded else { return }
            guard !drawing else { again = true; return }
            drawing = true
            let art = art(), size = size, scale = owner.scale
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let behind = art.stage(size, scale: scale), side = Int(QRStudioArt.codeSide * scale), code = art.code(pixels: side)
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.drawing = false
                    self.stage?.image = behind.flatMap { LoomCGImage.bgra($0.pixels, width: $0.width, height: $0.height) }
                    self.code?.image = code.flatMap { LoomCGImage.bgra($0, width: side, height: side) }
                    if self.again { self.again = false; self.draw() }
                    LoomTransaction.flush()
                }
            }
        }

        func resize(_ size: CGSize) {
            guard size != self.size, size.width > 0, size.height > 0 else { return }
            self.size = size
            changed()
        }

        private func publish() {
            guard let emit else { return }
            let art = art(), ink = art.ink, height = QRStudioArt.cardHeight(subject.username), middle = QRStudioArt.cardMiddle(size, username: subject.username)
            // QrStudioSheetGeometry: how far the card moves up and shrinks for the sheet.
            let sheet = (Double(size.height) * 342 / 874).rounded(), panelTop = Double(size.height) - sheet, fit = min(1, max(0.4, (panelTop - 35 - 40 - 108) / height))
            let lift = min(0, (panelTop - 35 - 40 - height * fit) - (middle - height / 2) - height * (1 - fit)), openMiddle = middle + lift + height * (1 - fit) / 2
            let dark = owner.palette.isDark, panel = Palette.builtIn(dark ? "dark" : "dayClassic") ?? owner.palette
            let font = QRStudioArt.nameFont(subject.username.isEmpty ? "a" : subject.username), lineHeight = (font.ascent + font.descent).rounded(.up)
            let fill = art.fill.map(\.rgbHex)
            func rows(_ items: [Value], _ n: Int) -> Value { .list(stride(from: 0, to: items.count, by: n).map { .list(Array(items[$0..<min($0 + n, items.count)])) }) }
            let shownTheme = look.kind == .color || tab == "color" ? themes.first { $0.id == look.theme }?.id : nil
            let themeItems: [Value] = themes.map { .record(["id": .string($0.id), "image": .string("qrStudio:theme:" + $0.id), "ringColor": .string(RGBA(hex: $0.background.colors.last ?? 0).rgbHex), "selected": .bool($0.id == shownTheme)]) }
            let shownBackdrop = (look.kind == .color || tab == "color") && shownTheme == nil ? palette.id : nil
            let paletteItems: [Value] = backdrops.map { .record(["id": .string("b:\($0.id)"), "image": .string("qrStudio:palette:\($0.id)"), "ringColor": .string($0.colors[4].rgbHex), "selected": .bool($0.id == shownBackdrop)]) }
            let giftItems: [Value] = gifts.map { gift in
                .record(["id": .string(gift.id), "bgKey": .string("qrStudio.giftBg:" + gift.id), "stickerKey": .string("qrStudio.giftSticker:" + gift.id), "ringColor": .string(gift.look.edge.rgbHex),
                         "selected": .bool(gift.id == look.gift && (look.kind == .gift || tab == "gift")), "label": .string(gift.raw.string("title") ?? "")])
            }
            emit(.record([
                "ready": .bool(isLoaded), "canEdit": .bool(subject.canEdit), "temporary": .bool(isTemporary), "username": .string(subject.username), "baseColor": .string(art.base.rgbHex), "isLight": .bool(art.isLight),
                "glassTint": .string(art.glass.rgbHex), "glassIsDark": .bool(art.glassIsDark), "panelIsDark": .bool(dark), "panelTint": .string(panel["background"].rgbHex), "panelText": .string(panel["text"].rgbHex),
                "panelSecondary": .string(panel["grayText"].rgbHex), "panelAccent": .string(panel["accent"].rgbHex), "panelPillColor": .string(panel["text"].rgbHex + (dark ? "1f" : "14")),
                "toastTint": .string(art.isLight ? "#000000" : ink.rgbHex), "cardHeight": .double(height), "cardRestY": .double(middle - height / 2), "cardOpenY": .double(openMiddle - height / 2), "cardOpenScale": .double(fit),
                "pillRestY": .double(middle + height / 2 + 16), "pillOpenY": .double(openMiddle + height * fit / 2 + 16), "sheetHeight": .double(sheet), "cardBounce": .int(bounce), "cardAnimates": .bool(bounce > 0), "usernameSmooth": .bool(owner.scale == 1),
                "usernameSpans": subject.username.isEmpty ? .list([]) : .list([.record(["text": .string(QRStudioArt.nameText(subject.username)), "size": .double(font.points), "weight": .string("bold"), "color": .string(ink.rgbHex)])]),
                "usernameX": .double(((QRStudioArt.cardWidth - font.width) / 2).rounded()), "usernameY": .double((QRStudioArt.nameMiddle(height) - lineHeight / 2).rounded()), "usernameW": .double(font.width.rounded(.up) + 2), "usernameH": .double(lineHeight), "usernameSlot": .int(0),
                "fillColors": .list(fill.map(Value.string)), "fillKey": .string(fill.joined(separator: ",")), "emojiPickerKey": .string("0"), "hasPaidPrice": .bool(false), "codeRemoveFee": .bool(false), "codeExpires": .bool(false),
                "themeRows": rows(themeItems, 6), "paletteRows": rows(paletteItems, 6), "giftsLoaded": .bool(giftsLoaded), "giftCount": .int(gifts.count), "giftRows": rows(giftItems, 3),
                "toast": toast.map { .record(["id": .int($0.id), "icon": .string($0.icon), "kind": .string($0.kind)]) } ?? .null,
            ]))
        }

        func image(_ name: String) -> LoomCGImage? {
            if let image = images[name] { return image }
            let parts = name.split(separator: ":", maxSplits: 2).map(String.init), side = Int(48 * owner.scale)
            guard parts.count == 3 else { return nil }
            func icon(_ name: String, _ color: RGBA) -> LoomCGImage? { owner.icons.pixels(name).flatMap { LoomCGImage.bgra(StickerPixels.repaint($0.pixels, color), width: $0.width, height: $0.height) } }
            let image: LoomCGImage?
            switch parts[1] {
            case "close", "share": image = icon("icon.qrStudio." + parts[1], parts[2] == "dark" ? .white : .black)
            case "tab-color", "tab-emoji", "tab-gift": image = icon("icon.qrStudio." + parts[1], parts[2] == "dark" ? RGBA(0.96, 0.96, 0.96) : RGBA(0.1, 0.1, 0.1))
            case "toast": image = icon("icon.menu." + (["link": "menu_copy_link", "image": "menu_copy_media"][parts[2]] ?? "menu_show_info"), .white)
            case "palette": image = backdrops.first { String($0.id) == parts[2] }.flatMap { LoomCGImage.bgra($0.mesh(width: side, height: side, round: true), width: side, height: side) }
            case "theme": image = themes.first { $0.id == parts[2] }.flatMap { swatch($0.background, side) }
            default: image = nil
            }
            images[name] = image
            return image
        }

        /// A theme's colours without its pattern, in a circle.
        private func swatch(_ background: ChatBackground, _ side: Int) -> LoomCGImage? {
            var plain = background
            plain.kind = .fill
            let painter = Wallpaper(palette: owner.palette, scale: 1), circle = PathBuilder()
            painter.set(plain, path: nil)
            guard let pixels = painter.pixels(side, side), let bitmap = Bitmap(bgra: pixels, width: side, height: side, stride: side * 4), let canvas = Canvas(width: side, height: side) else { return nil }
            Avatars.ellipse(circle, Double(side))
            canvas.pushClip(circle, false)
            canvas.drawBitmap(bitmap, Matrix(1, 0, 0, 1, 0, 0), alpha: 1, smooth: false)
            canvas.popClip()
            return LoomCGImage.bgra(canvas.pixels(), width: side, height: side)
        }

        // MARK: Its native parts

        func hostedLayer(_ element: Element) -> LoomHostedLayer? {
            let name = element.style.image
            switch name {
            case "qrStudio.stage":
                let still = Still { [weak self] in self?.resize($0) }
                stage = still
                draw()
                return still
            case "qrStudio.code":
                let still = Still { _ in }
                code = still
                draw()
                return still
            case "qrStudio.pillEffects": return Still { _ in }
            case "qrStudio.noGifts": return AuthAnimationLayer.make("lottie:QrStudioNoGifts")
            default:
                guard name.hasPrefix("qrStudio.giftBg:"), let gift = gifts.first(where: { name.hasSuffix(":" + $0.id) }) else { return nil }
                let still = Still { _ in }, side = Int(112 * owner.scale)
                if let canvas = Canvas(width: side, height: side) {
                    canvas.addStop(0, gift.look.center.canvas)
                    canvas.addStop(1, gift.look.edge.canvas)
                    let middle = Double(side) / 2
                    canvas.fillRadialGradient(center: middle, middle, radius: Double(side) * 0.6, origin: middle, middle, Matrix(1, 0, 0, 1, 0, 0))
                    still.image = LoomCGImage.bgra(canvas.pixels(), width: side, height: side)
                }
                return still
            }
        }

        /// The panel's emoji page: a click puts an emoji behind the card or takes it away.
        func control(_ element: Element, _ changed: @escaping (Value) -> Void) -> LoomNativeControl? {
            guard element.style.image.hasPrefix("qrStudio.emojiPicker") else { return nil }
            if let panel { return panel.control }
            guard let (page, control) = owner.modals.emojiPage("entertainment.emojies", account: owner.account, strings: owner.strings, palette: owner.palette, emoji: owner.emoji, width: 400, prepare: owner.prepare) else { return nil }
            page.onEmoji = { [weak self] emoji in self?.choose { $0.toggle("u:" + emoji) } }
            page.onCustomEmoji = { [weak self] id, _ in
                guard let self else { return }
                guard self.isPremium else { self.say("info", "premiumEmoji"); return }
                self.choose { $0.toggle("c:\(id)") }
            }
            panel = (page, control)
            return control
        }
    }

    /// A picture that fills its place, told how large that is.
    final class Still: LoomHostedLayer {
        let layer = LoomCALayer()
        private let sized: (CGSize) -> Void
        var image: LoomCGImage? {
            didSet {
                LoomCATransaction.begin()
                LoomCATransaction.setDisableActions(true)
                layer.contents = image
                LoomCATransaction.commit()
            }
        }
        init(_ sized: @escaping (CGSize) -> Void) { self.sized = sized; layer.contentsGravity = .resize }
        func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
            layer.contentsScale = scale
            // Not while the document is being laid out.
            DispatchQueue.main.async { [sized] in sized(size) }
        }
    }
}

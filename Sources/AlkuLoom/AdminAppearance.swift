import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// Appearance of a channel or group (settings.selectcolor.loom with its source "channel" or "group"): the colours and icons
/// of its name and page, its emoji status, wallpaper and, for a group, the emoji pack of its members. What is chosen stays on the
/// page until Apply; what the chat's boosts do not allow yet opens the boost window instead, as on the Mac (SelectColorSession).
public final class AdminAppearancePage: AdminPage {
    enum Backdrop: Equatable { case none, theme(String), custom, file(String, blurred: Bool) }
    struct Draft: Equatable {
        var name = 0
        var nameIcon: String?
        /// -1: none.
        var profile = -1
        var profileIcon: String?
        var status: String?
        var wallpaper = Backdrop.none
        /// "0": none.
        var pack = "0"
    }
    /// What the chat's boosts open, by TDLib's own words for the levels.
    struct Levels: Equatable {
        var nameIcon = 0, profileIcon = 0, status = 0, theme = 0, custom = 0, pack = 0
        init() {}
        init(_ features: TDObject) {
            func level(_ key: String) -> Int { Int(features.int("min_\(key)_boost_level") ?? 0) }
            nameIcon = level("background_custom_emoji")
            profileIcon = level("profile_background_custom_emoji")
            status = level("emoji_status")
            theme = level("chat_theme_background")
            custom = level("custom_background")
            pack = level("custom_emoji_sticker_set")
        }
    }

    private(set) var draft: Draft?
    private(set) var levels = Levels()
    private var boosts: TDObject?
    private var saving = false
    private var packIcon: String?
    private weak var settings: SettingsLibrary?

    init(_ admin: Admin, _ chat: Int64) {
        settings = admin.settings
        super.init(admin, chat, "settings.selectcolor", ["selectColor", "navigate"])
        title = strings("PeerInfo.ChannelAppearance", fallback: "Appearance")
        needsPreviews = true
    }

    private var isGroup: Bool { rights?.isChannel != true }
    private var level: Int { Int(boosts?.int("level") ?? account.store.supergroups[rights?.groupId ?? 0]?.int("boost_level") ?? 0) }

    /// What the chat has now.
    var saved: Draft {
        let raw = account.store.chats[chat]?.raw
        func icon(_ key: String) -> String? { raw?.int(key).flatMap { $0 == 0 ? nil : String($0) } }
        var saved = Draft(name: Int(raw?.int("accent_color_id") ?? 0), nameIcon: icon("background_custom_emoji_id"),
                          profile: Int(raw?.int("profile_accent_color_id") ?? -1), profileIcon: icon("profile_background_custom_emoji_id"))
        let status = raw?.object("emoji_status")?.object("type")
        saved.status = (status?.int("custom_emoji_id") ?? status?.int("model_custom_emoji_id")).flatMap { $0 == 0 ? nil : String($0) }
        switch raw?.object("background")?.object("background")?.object("type") {
        case let type? where type.type == "backgroundTypeChatTheme": saved.wallpaper = .theme(type.string("theme_name") ?? "")
        case nil: break
        default: saved.wallpaper = .custom
        }
        saved.pack = String(full?.int("custom_emoji_sticker_set_id") ?? 0)
        return saved
    }

    override func start() {
        run { [self] in
            if full == nil { await admin.reload(chat) }
            boosts = try? await account.boostStatus(chat)
            if let features = try? await account.boostFeatures(isChannel: !isGroup) { levels = Levels(features) }
            await loadPack(saved.pack)
            update()
        }
    }
    @MainActor private func loadPack(_ id: String) async {
        packIcon = nil
        guard let id = Int64(id), id != 0, let set = try? await account.stickerSet(id) else { return }
        packIcon = SettingsLibrary.emojiIds(TDObject("stickers", ["stickers": set.objects("stickers").map(\.fields)])).first
    }

    func edit(_ body: (inout Draft) -> Void) {
        var draft = draft ?? saved
        body(&draft)
        self.draft = draft
        update()
    }

    private func badge(_ needed: Int) -> (name: String, width: Int) {
        guard level < needed else { return ("", 0) }
        let text = strings.filled("Boost.Badge.Level", "\(needed)")
        return (BoostBadge.prefix + text, BoostBadge.width(text))
    }

    private func record() -> Value {
        guard full != nil, let settings else { return .record(["ready": .bool(false)]) }
        let saved = saved, draft = draft ?? saved, dark = settings.palette?.isDark ?? false, colors = settings.colors
        let cover = colors.profile(draft.profile, dark: dark)?.background ?? []
        let light = cover.first.map { rgb in Double(max(rgb >> 16 & 0xff, rgb >> 8 & 0xff, rgb & 0xff)) + Double(min(rgb >> 16 & 0xff, rgb >> 8 & 0xff, rgb & 0xff)) > 408 } ?? false
        let status = draft.status.map { CustomEmoji.statusPrefix + $0 } ?? ""
        let members = account.store.memberCounts["s\(rights?.groupId ?? 0)"] ?? 0
        let nameBadge = badge(levels.nameIcon), profileBadge = badge(levels.profileIcon), wallpaperBadge = badge(levels.theme), packBadge = badge(levels.pack), statusBadge = badge(levels.status)
        return .record([
            "ready": .bool(true), "source": .string(isGroup ? "group" : "channel"), "destination": .string("all"), "isPremium": .bool(settings.isPremium),
            "changed": .bool(draft != saved), "saving": .bool(saving), "peerTitle": .string(admin.title(chat)), "subscribers": members > 0 ? .int(members) : .null,
            "bubbled": .bool(settings.bubbled), "chatBackground": .string(settings.palette?["chatBackground"].hex ?? "#ffffff"), "previewChatMedia": .string("chatPreview:name:\(draft.name):\(chat)"),
            "nameColors": colors.swatches(profile: false, dark: dark), "selectedNameColor": .string(String(draft.name)),
            "nameIconImage": .string(draft.nameIcon.map { settings.emojiImage($0) } ?? ""), "nameIconBadge": .string(nameBadge.name), "nameIconBadgeWidth": .int(nameBadge.width),
            "canResetName": .bool(draft.name != saved.name),
            "profileAvatar": .string(admin.avatar(chat, 120)), "profileBgMedia": .string("profileCover:\(AccountColors.hex(cover)):\(draft.profileIcon ?? "")"),
            "profileTextColor": .string(cover.isEmpty ? "text" : light ? "#000000" : "#ffffff"), "profileSubtextColor": .string(cover.isEmpty ? "listGray" : light ? "#00000066" : "#ffffffaa"),
            "profileStatusMedia": .string(status), "profileStatusWidth": .int(status.isEmpty ? 0 : 20), "profileStatusHeight": .int(status.isEmpty ? 0 : 20),
            "profileColors": colors.swatches(profile: true, dark: dark), "selectedProfileColor": .string(draft.profile < 0 ? "" : String(draft.profile)),
            "profileIconImage": .string(draft.profileIcon.map { settings.emojiImage($0) } ?? ""), "profileIconBadge": .string(profileBadge.name), "profileIconBadgeWidth": .int(profileBadge.width),
            "canResetProfile": .bool(draft.profile >= 0),
            "statusImage": .string(draft.status.map { settings.emojiImage($0) } ?? ""), "statusBadge": .string(statusBadge.name), "statusBadgeWidth": .int(statusBadge.width),
            "wallpaperBadge": .string(wallpaperBadge.name), "wallpaperBadgeWidth": .int(wallpaperBadge.width),
            "emojiPackIconImage": .string(packIcon.map { settings.emojiImage($0) } ?? ""), "emojiPackBadge": .string(packBadge.name), "emojiPackBadgeWidth": .int(packBadge.width),
            "showGifts": .bool(false), "hasCollections": .bool(false), "collections": .list([]), "selectedCollection": .int(0), "selectedCollectionId": .int(-1),
            "resaleLoading": .bool(false), "resaleEmpty": .bool(false), "giftRows": .list([]), "selectedGiftId": .string(""), "buyPrice": .string(""),
        ])
    }

    override public func install(into libraries: LoomLibraries) {
        source(libraries, "selectColor.state") { [unowned self] in record() }
        action(libraries, "selectColor.toggleColor") { [weak self] args in
            guard args.count == 2, let id = Int(args[0].text) else { return }
            self?.edit { if args[1].text == "name" { $0.name = id } else { $0.profile = $0.profile == id ? -1 : id } }
        }
        action(libraries, "selectColor.resetColor") { [weak self] args in
            guard let self else { return }
            let saved = self.saved
            self.edit { if args.first?.text == "name" { $0.name = saved.name; $0.nameIcon = saved.nameIcon } else { $0.profile = -1; $0.profileIcon = nil } }
        }
        action(libraries, "selectColor.showEmojiPanel") { [weak self] args in self?.chooseEmoji(Self.text(args, 0)) }
        action(libraries, "selectColor.showChannelWallpaper") { [weak self] _ in self?.chooseWallpaper() }
        action(libraries, "selectColor.showEmojiPack") { [weak self] _ in
            guard let self else { return }
            self.admin.push(AdminEmojiPackPage(self.admin, self.chat, chosen: (self.draft ?? self.saved).pack) { [weak self] id in
                self?.edit { $0.pack = id }
                self?.run { await self?.loadPack(id); self?.update() }
            })
        }
        action(libraries, "selectColor.boost") { [weak self] _ in
            guard let self, let boosts = self.boosts else { return }
            self.admin.openBoost(self.chat, boosts)
        }
        libraries.implementAction("selectColor.apply") { [weak self] args, call in
            defer { call.reply() }
            guard let self, args.count == 3 else { return }
            self.run { if let sent = await self.apply() { call.send(args[sent ? 0 : 1].text, []) } }
        }
        for name in ["selectCollection", "browseGifts", "wearCollectible", "buyAndApply", "loadMore", "cancel"] { action(libraries, "selectColor." + name) { _ in } }
        action(libraries, "navigate.premium") { _ in }
    }

    private func chooseEmoji(_ scope: String) {
        let draft = draft ?? saved
        let backgrounds = [(title: "", request: TDObject("getDefaultBackgroundCustomEmojiStickers"))]
        switch scope {
        case "name":
            settings?.chooseEmoji(title: strings("SelectColor.Icon.Select.Replies"), sections: backgrounds, removes: draft.nameIcon != nil) { [weak self] pick in if let pick { self?.edit { $0.nameIcon = pick.id } } }
        case "profile":
            settings?.chooseEmoji(title: strings("SelectColor.Icon.Select.Profile"), sections: backgrounds, removes: draft.profileIcon != nil) { [weak self] pick in if let pick { self?.edit { $0.profileIcon = pick.id } } }
        case "status":
            settings?.chooseEmoji(title: strings(isGroup ? "SelectColor.EmojiStatus.Group" : "SelectColor.EmojiStatus.Channel"), sections: [("", TDObject("getThemedChatEmojiStatuses")), ("", TDObject("getDefaultChatEmojiStatuses"))],
                                  removes: draft.status != nil) { [weak self] pick in if let pick { self?.edit { $0.status = pick.id } } }
        default: break
        }
    }

    private func chooseWallpaper() {
        guard full != nil, let settings else { return }
        let page = AdminWallpapersPage(admin, chat, settings, chosen: (draft ?? saved).wallpaper, level: level, needed: levels.custom)
        page.openModal(page) { [weak self, weak page] value in
            guard let id = value?.asString, let choice = page?.choice(id) else { return }
            self?.edit { $0.wallpaper = choice }
        }
    }

    /// What a level is needed for before this can be applied; nil when the chat's level is enough.
    func missing(_ draft: Draft) -> (kind: String, level: Int)? {
        let saved = saved, colors = settings?.colors
        func short(_ needed: Int) -> Bool { level < needed }
        if draft.wallpaper != saved.wallpaper, draft.wallpaper != .none {
            let needed: Int
            if case .theme = draft.wallpaper { needed = levels.theme } else { needed = levels.custom }
            if short(needed) { return ("wallpaper", needed) }
        }
        let name = isGroup ? 0 : colors?.level(profile: false, draft.name, group: false) ?? 0
        if draft.name != saved.name, short(name) { return ("nameColor", name) }
        if draft.nameIcon != saved.nameIcon, short(levels.nameIcon) { return ("nameIcon", levels.nameIcon) }
        let profile = colors?.level(profile: true, draft.profile, group: isGroup) ?? 0
        if draft.profile != saved.profile, short(profile) { return ("profileColor", profile) }
        if draft.profileIcon != saved.profileIcon, short(levels.profileIcon) { return ("profileIcon", levels.profileIcon) }
        if draft.status != saved.status, short(levels.status) { return ("emojiStatus", levels.status) }
        if draft.pack != saved.pack, short(levels.pack) { return ("emojiPack", levels.pack) }
        return nil
    }

    /// The requests that make the chat what was chosen.
    func requests(_ draft: Draft) -> [TDObject] {
        let saved = saved
        var requests: [TDObject] = []
        if draft.name != saved.name || draft.nameIcon != saved.nameIcon {
            requests.append(TDObject("setChatAccentColor", ["chat_id": chat, "accent_color_id": draft.name, "background_custom_emoji_id": draft.nameIcon ?? "0"]))
        }
        if draft.profile != saved.profile || draft.profileIcon != saved.profileIcon {
            requests.append(TDObject("setChatProfileAccentColor", ["chat_id": chat, "profile_accent_color_id": draft.profile, "profile_background_custom_emoji_id": draft.profileIcon ?? "0"]))
        }
        if draft.status != saved.status {
            let status: Any = draft.status.map { ["@type": "emojiStatus", "type": ["@type": "emojiStatusTypeCustomEmoji", "custom_emoji_id": $0] as [String: Any], "expiration_date": 0] as [String: Any] } ?? NSNull()
            requests.append(TDObject("setChatEmojiStatus", ["chat_id": chat, "emoji_status": status]))
        }
        if draft.wallpaper != saved.wallpaper {
            let base: [String: Any] = ["chat_id": chat, "dark_theme_dimming": 0, "only_for_self": false]
            switch draft.wallpaper {
            case .none, .custom: requests.append(TDObject("deleteChatBackground", ["chat_id": chat, "restore_previous": false]))
            case let .theme(name): requests.append(TDObject("setChatBackground", base.merging(["type": ["@type": "backgroundTypeChatTheme", "theme_name": name]]) { $1 }))
            case let .file(path, blurred):
                requests.append(TDObject("setChatBackground", base.merging(["background": ["@type": "inputBackgroundLocal", "background": ["@type": "inputFileLocal", "path": path]] as [String: Any],
                                                                            "type": ["@type": "backgroundTypeWallpaper", "is_blurred": blurred, "is_moving": false] as [String: Any]]) { $1 }))
            }
        }
        if draft.pack != saved.pack, let group = rights?.groupId { requests.append(TDObject("setSupergroupCustomEmojiStickerSet", ["supergroup_id": group, "custom_emoji_sticker_set_id": draft.pack])) }
        return requests
    }

    /// true: applied; false: refused; nil: nothing was sent (the boost window opened).
    @MainActor private func apply() async -> Bool? {
        guard !saving, rights?.canChangeInfo == true, let draft, let boosts else { return nil }
        if let missing = missing(draft) {
            admin.openBoost(chat, boosts, target: (missing.kind, missing.level))
            return nil
        }
        saving = true
        update()
        var sent = true
        for request in requests(draft) where sent { sent = (try? await account.client.request(request)) != nil }
        saving = false
        await admin.reload(chat)
        admin.onChanged?(chat)
        if sent { self.draft = nil }
        update()
        return sent
    }
}

extension AccountColors {
    /// The boost level a chat needs for a colour (0: any may take it).
    func level(profile: Bool, _ id: Int, group: Bool) -> Int {
        let color = store.latest[profile ? "updateProfileAccentColors" : "updateAccentColors"]?.objects("colors").first { $0.int("id") == Int64(id) }
        return Int(color?.int(group ? "min_supergroup_chat_boost_level" : "min_channel_chat_boost_level") ?? 0)
    }
}

/// Wallpapers a boosted channel or group may take (channel.wallpapers.loom): none, one of the chat themes', or a picture.
final class AdminWallpapersPage: AdminPage {
    private let settings: SettingsLibrary
    private let chosen: AdminAppearancePage.Backdrop
    private let level: Int, needed: Int
    private var file: (path: String, blurred: Bool)?
    private var revision = 0
    private var drawn: [String: LoomCGImage] = [:]

    init(_ admin: Admin, _ chat: Int64, _ settings: SettingsLibrary, chosen: AdminAppearancePage.Backdrop, level: Int, needed: Int) {
        self.settings = settings
        self.chosen = chosen
        self.level = level
        self.needed = needed
        if case let .file(path, blurred) = chosen { file = (path, blurred) }
        super.init(admin, chat, "channel.wallpapers", ["channelWallpapers"])
        state = ["isGroup": .bool(rights?.isChannel != true)]
    }

    private var themes: [String] { (account.store.latest["updateEmojiChatThemes"]?.objects("chat_themes") ?? []).compactMap { $0.string("name") } }
    private var dark: Bool { settings.palette?.isDark ?? false }

    /// What a tile's id stands for; nil when it is not known.
    func choice(_ id: String) -> AdminAppearancePage.Backdrop? {
        if id == "none" { return AdminAppearancePage.Backdrop.none }
        if id == "custom" { return chosen }
        if id == "imported" { return file.map { .file($0.path, blurred: $0.blurred) } }
        return id.hasPrefix("theme-") ? .theme(String(id.dropFirst(6))) : nil
    }

    private func background(_ id: String) -> (background: ChatBackground?, path: String?) {
        if id.hasPrefix("theme-") { return (settings.themeWallpaper(String(id.dropFirst(6)), dark: dark), nil) }
        if id == "custom", chosen == .custom { return (settings.ownWallpaper(chat), nil) }
        return (file.map { ChatBackground(id: 0, kind: .image(blurred: $0.blurred)) }, file?.path)
    }
    private func tile(_ id: String, emoji: String) -> Value {
        let (background, own) = background(id), path = own ?? background.flatMap { settings.wallpaperPath($0) }
        return .record(["id": .string(id), "emoji": .string(emoji), "sticker": .string(""), "colors": .list([]), "rotation": .int(0), "phase": .int(0), "blend": .bool(false), "intensity": .int(100),
                        "image": .string("channelWallpaper:\(id)|\(dark)|\(path == nil ? 0 : 1)|\(revision)"), "width": .int(100), "height": .int(140), "x": .int(0), "y": .int(0), "repeat": .int(1)])
    }

    /// The picture of a tile, all of it: the host draws gradients and patterns as the chat has them.
    func image(_ name: String, scale: Double) -> LoomCGImage? {
        if let image = drawn[name] { return image }
        let id = String(name.dropFirst("channelWallpaper:".count).split(separator: "|").first ?? "")
        guard let palette = settings.palette else { return nil }
        var (background, path) = background(id)
        path = path ?? background.flatMap { settings.wallpaperPath($0) }
        if path == nil, case .pattern? = background?.kind { background?.kind = .fill }
        if path == nil, case .image? = background?.kind { return nil }
        let painter = Wallpaper(palette: palette, scale: scale)
        painter.layout = .thumbnail
        painter.set(background, path: path)
        let image = painter.image(size: CGSize(width: 100, height: 140))
        drawn[name] = image
        return image
    }

    override func install(into libraries: LoomLibraries) {
        source(libraries, "channelWallpapers.state") { [unowned self] in
            var custom: Value = .null, installed = ""
            switch chosen {
            case .custom, .file: custom = tile("custom", emoji: "")
            case let .theme(name): installed = "theme-" + name
            case .none: break
            }
            let text = strings.filled("Boost.Badge.Level", "\(needed)")
            return .record(["ready": .bool(true), "loaded": .bool(true), "boostLevel": .int(level), "requiredLevel": .int(needed), "badgeWidth": .int(BoostBadge.width(text)), "iconWidth": .int(24),
                            "custom": custom, "installedTheme": .string(installed), "tiles": .list(themes.map { tile("theme-" + $0, emoji: $0) })])
        }
        libraries.implementAction("channelWallpapers.importFile") { [weak self] args, call in
            defer { call.reply() }
            let event = Self.text(args, 1)
            self?.settings.choosePicture(invalid: { call.send(event, [.string("invalid"), .null]) }) { path, blurred in
                guard let self else { return }
                self.file = (path, blurred)
                self.revision += 1
                call.send(event, [.string("applied"), self.tile("imported", emoji: "")])
                LoomTransaction.flush()
            }
        }
        action(libraries, "channelWallpapers.cancelImport") { _ in }
    }

    static func badge(_ needed: Int, _ strings: Strings) -> String { BoostBadge.prefix + strings.filled("Boost.Badge.Level", "\(needed)") }
    var badge: String { Self.badge(needed, strings) }
}

extension Admin {
    /// "channelWallpaper:…": a tile of the open wallpaper window, or the level its pictures need.
    public func wallpaperImage(_ name: String, icons: IconStore, scale: Double) -> LoomCGImage? {
        guard let page = modalPages.compactMap({ $0 as? AdminWallpapersPage }).last else { return nil }
        return name == "channelWallpaper:boostBadge" ? BoostBadge.shared.image(page.badge, icons: icons, scale: scale) : page.image(name, scale: scale)
    }
}

/// The emoji pack the members of a group may use (channel.groupemojipack.loom). A pack is chosen for the Appearance page, which
/// sends it with the rest.
final class AdminEmojiPackPage: AdminPage {
    private var installed: [TDObject] = [], known: [String: TDObject] = [:]
    private var chosen: String
    private var loaded = false
    private let onChoose: (String) -> Void

    init(_ admin: Admin, _ chat: Int64, chosen: String, onChoose: @escaping (String) -> Void) {
        self.chosen = chosen
        self.onChoose = onChoose
        super.init(admin, chat, "channel.groupemojipack", ["groupEmojiPack", "stickerPreview"])
    }

    override func start() {
        run { [self] in
            if let id = Int64(chosen), id != 0, let set = try? await account.stickerSet(id) { known[chosen] = set }
            loaded = true
            update()
            installed = (try? await account.installedStickerSets(type: "stickerTypeCustomEmoji")) ?? []
            for set in installed { known["\(set.int("id") ?? 0)"] = set }
            update()
        }
    }

    private func record(_ set: TDObject) -> Value {
        let covers = set.objects("covers"), stickers = set.objects("stickers"), size = Int(set.int("size") ?? 0)
        let picture = (covers.first ?? stickers.first).flatMap { admin.onSticker?($0) } ?? ""
        return .record(["id": .string("\(set.int("id") ?? 0)"), "title": .string(set.string("title") ?? ""), "shortName": .string(set.string("name") ?? ""), "count": .int(size > 0 ? size : stickers.count),
                        "thumbnailResource": picture.isEmpty ? .null : .string(picture)])
    }
    private static func isEmoji(_ set: TDObject) -> Bool { set.object("sticker_type")?.type == "stickerTypeCustomEmoji" }

    /// A source that answers once for its argument; "" is nil.
    private func asking(_ libraries: LoomLibraries, _ name: String, _ body: @escaping @MainActor (String) async -> Value, first: ((String) -> Value)? = nil) {
        libraries.implementSource(name) { args, _, emit in
            let text = Self.text(args, 0)
            guard !text.isEmpty else { emit(.null); return {} }
            if let first { emit(first(text)) }
            var cancelled = false
            Task { @MainActor in
                let value = await body(text)
                if !cancelled { emit(value); LoomTransaction.flush() }
            }
            return { cancelled = true }
        }
    }

    override func install(into libraries: LoomLibraries) {
        source(libraries, "groupEmojiPack.configuration") { [unowned self] in
            loaded ? .record(["urlPrefix": .string("https://t.me/"), "displayUrlPrefix": .string("t.me/"), "selected": known[chosen].map(record) ?? .null]) : .null
        }
        source(libraries, "groupEmojiPack.installed") { [unowned self] in .list(installed.map(record)) }
        source(libraries, "groupEmojiPack.initial") { [unowned self] in known[chosen].map(record) ?? .null }
        asking(libraries, "groupEmojiPack.search") { [weak self] query in
            let found = try? await self?.account.client.request(TDObject("searchStickerSets", ["sticker_type": ["@type": "stickerTypeCustomEmoji"], "query": query]))
            let sets = found?.objects("sets") ?? []
            for set in sets { self?.known["\(set.int("id") ?? 0)"] = set }
            return .record(["query": .string(query), "items": .list(sets.compactMap { self?.record($0) })])
        }
        asking(libraries, "groupEmojiPack.resolve", { [weak self] name in
            let set = (try? await self?.account.stickerSet(named: name)).flatMap { $0 }.flatMap { Self.isEmoji($0) ? $0 : nil }
            if let set { self?.known["\(set.int("id") ?? 0)"] = set }
            return .record(["shortName": .string(name), "status": .string(set == nil ? "none" : "result"), "pack": set.flatMap { self?.record($0) } ?? .null])
        }, first: { .record(["shortName": .string($0), "status": .string("fetching"), "pack": .null]) })
        libraries.implement("groupEmojiPack.shortName") { args in .string(AdminStickersPage.shortName(Self.text(args, 0), prefix: Self.text(args, 1))) }
        libraries.implementAction("groupEmojiPack.preview") { [weak self] args, call in
            defer { call.reply() }
            let id = Self.text(args, 0), remove = Self.flag(args, 1)
            guard let self, let set = self.known[id] else { return }
            self.chosen = remove ? "0" : id
            call.send("previewApplied", [self.record(set), .bool(remove)])
            self.onChoose(self.chosen)
        }
        action(libraries, "stickerPreview.openBot") { [weak self] _ in self?.admin.onOpenLink?("https://t.me/stickers") }
    }
    /// The page's own Remove empties the choice without asking the library.
    override func event(_ name: String, _ args: [Value]) {}
}

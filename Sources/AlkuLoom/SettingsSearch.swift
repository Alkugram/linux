import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The search of the Settings tab (SettingsSearchableItems.swift, SettingsSearchLoomLibrary.swift): the settings by name, the
/// questions of Telegram's FAQ, and what was opened from here before. Opening one shows its page at that row.
public final class SettingsSearch {
    /// Where an item leads: a page of the Settings tab (`row`, scrolled to `focus`), and what is done over it.
    struct Item {
        let id: Int64
        let title: String
        let icon: String
        let breadcrumbs: [String]
        let synonyms: [String]
        let row: String
        var focus = ""
        var then: ((SettingsLibrary) -> Void)?

        var value: Value { .record(["id": .string(String(id)), "title": .string(title), "icon": .string(icon), "breadcrumbs": .list(breadcrumbs.map(Value.string))]) }
    }

    private let account: Account
    private let strings: Strings
    private let local: LocalSettings
    public weak var settings: SettingsLibrary?
    private var emitters: [UUID: (Value) -> Void] = [:]
    private var focused = false
    private var query = ""
    private var sequence = 0
    private var shown: [Item] = []
    private var questions: [Item]?
    private var readsQuestions = false

    /// Opens a page of the Settings tab with a state; false when there is none.
    public var onOpen: ((_ row: String, _ state: [String: Value]) -> Bool)?
    public var onOpenChat: ((Int64) -> Void)?
    public var onOpenURL: ((String) -> Void)?
    public var hasSocks: () -> Bool = { false }
    /// A page over the Stickers page ("stickers.featured", "stickers.archived").
    public var onStickers: ((String) -> Void)?

    public init(account: Account, strings: Strings, local: LocalSettings, settings: SettingsLibrary? = nil) {
        self.account = account
        self.strings = strings
        self.local = local
        self.settings = settings
    }

    public func install(into libraries: LoomLibraries) {
        libraries.implementSource("settingsSearch.results") { [weak self] _, _, emit in
            let id = UUID()
            self?.emitters[id] = emit
            emit(self?.results() ?? .null)
            return { [weak self] in self?.emitters[id] = nil }
        }
        libraries.implementAction("settingsSearch.open") { [weak self] args, call in
            if let id = args.first.flatMap({ Int64($0.text) }) { self?.open(id) }
            call.reply()
        }
        libraries.implementAction("settingsSearch.clearRecent") { [weak self] _, call in
            self?.local.set("settings.search.recent", nil)
            self?.publish()
            call.reply()
        }
        libraries.implementAction("settingsRoot.search") { [weak self] args, call in
            self?.search(focused: args.first?.flag ?? false, args.count > 1 ? args[1].text : "")
            call.reply()
        }
    }

    // MARK: What is found

    func search(focused: Bool, _ query: String) {
        if !focused { sequence = 0 }
        // Once for each time the field is entered, however the page's reading ends.
        if focused, !self.focused { readQuestions() }
        self.focused = focused
        self.query = focused ? query : ""
        publish()
    }

    private func publish() {
        let value = results()
        for emit in emitters.values { emit(value) }
    }

    private var recent: [Int64] { (local.value("settings.search.recent") as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.int64Value } }

    func results() -> Value {
        guard focused else { return .null }
        sequence += 1
        let asked = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = items()
        guard !asked.isEmpty else {
            let recent = self.recent
            shown = all.filter { recent.contains($0.id) }
            return .record(["items": .list(all.map(\.value)), "faq": .list([]), "recentIds": .list(recent.map { .string(String($0)) }), "sequence": .int(sequence)])
        }
        let found = Self.matching(all, asked), answers = Self.matching(questions ?? [], asked)
        shown = found + answers
        return .record(["items": .list(found.map(\.value)), "faq": .list(answers.map(\.value)), "recentIds": .null, "sequence": .int(sequence)])
    }

    static func tokens(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    }

    /// Every word asked for begins a word of the title, its synonyms or the pages above it but the first.
    static func matching(_ items: [Item], _ query: String) -> [Item] {
        let asked = tokens(query)
        guard !asked.isEmpty else { return [] }
        return items.filter { item in
            let words = tokens(([item.title] + item.synonyms + item.breadcrumbs.dropFirst()).joined(separator: " "))
            return asked.allSatisfy { part in words.contains { $0.hasPrefix(part) } }
        }
    }

    // MARK: For AI tools (docs/mcp.md)

    /// Items that do something at once, and the pages of the phone number, the passcode, the password and the proxies.
    private func isForTools(_ item: Item) -> Bool {
        !item.row.isEmpty && item.row != "proxy" && ![1 << 32 | 2, 7 << 32 | 7, 7 << 32 | 8].contains(item.id)
    }

    public func find(_ query: String) -> [(id: Int64, title: String, path: [String])] {
        Self.matching(items().filter(isForTools), query).prefix(15).map { ($0.id, $0.title, $0.breadcrumbs + [$0.title]) }
    }

    /// Shows the page of something `find` gave; nothing is kept as a recent search.
    public func show(_ id: Int64) -> Bool {
        guard let item = items().first(where: { $0.id == id }), isForTools(item), onOpen?(item.row, item.focus.isEmpty ? [:] : ["focus": .string(item.focus)]) == true else { return false }
        if let settings { item.then?(settings) }
        return true
    }

    // MARK: Opening

    func open(_ id: Int64) {
        guard let item = shown.first(where: { $0.id == id }) else { return }
        local.set("settings.search.recent", Array(([id] + recent.filter { $0 != id }).prefix(100)).map { NSNumber(value: $0) })
        if !item.row.isEmpty { _ = onOpen?(item.row, item.focus.isEmpty ? [:] : ["focus": .string(item.focus)]) }
        if let settings { item.then?(settings) }
        if !query.isEmpty { return }
        publish()
    }

    /// Settings ▸ Ask a Question: support is volunteers, the FAQ may do.
    @MainActor public func askQuestion(_ modals: ModalHost) async {
        let answer = await modals.alert(title: "Telegram", text: strings("Account.Confirm.AskQuestion"), buttons: [
            .init("ok", strings("Alert.OK", fallback: "OK"), .accent), .init("faq", strings("Account.Confirm.GoToFaq")), .init("cancel", strings("Alert.Cancel", fallback: "Cancel")),
        ]).button
        if answer == "faq" { openFAQ(); return }
        guard answer == "ok" else { return }
        do {
            guard let user = try await account.client.request(TDObject("getSupportUser")).int("id"),
                  let chat = try await account.client.request(TDObject("createPrivateChat", ["user_id": user, "force": false])).int("id") else { return }
            onOpenChat?(chat)
        } catch { modals.toast((error as? TDError)?.message ?? "\(error)") }
    }
    public func openFAQ() { if let onOpenArticle { onOpenArticle(faqURL) } else { onOpenURL?(faqURL) } }
    /// Opens a page in the Instant View window (the browser gets it when Telegram has no Instant View of it).
    public var onOpenArticle: ((String) -> Void)?

    /// The FAQ in the interface's language, where Telegram has one (OpenFaq.swift).
    var faqURL: String {
        let language = strings.packId.replacingOccurrences(of: "-raw", with: "")
        return ["ar", "de", "es", "fa", "fr", "he", "id", "it", "kk", "ko", "ms", "nl", "pl", "pt-br", "tr", "uk"].contains(language)
            ? "https://telegram.org/faq/" + language : "https://telegram.org/faq#general-questions"
    }

    // MARK: The FAQ's questions

    private func readQuestions() {
        guard questions == nil, !readsQuestions else { return }
        readsQuestions = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.readsQuestions = false }
            guard let page = try? await self.account.client.request(TDObject("getWebPageInstantView", ["url": self.faqURL, "only_local": false])) else { return }
            self.questions = self.parse(page)
            if self.focused, !self.query.isEmpty { self.publish() }
        }
    }

    static func plain(_ text: TDObject?) -> String {
        guard let text else { return "" }
        if text.type == "richTexts" { return text.objects("texts").map { plain($0) }.joined() }
        return text.string("text") ?? plain(text.object("text"))
    }
    private static func link(_ text: TDObject?) -> TDObject? {
        guard let text else { return nil }
        if text.string("url") != nil { return text }
        return text.type == "richTexts" ? text.objects("texts").lazy.compactMap { link($0) }.first : link(text.object("text"))
    }

    /// The page's table of contents: after its first quotation, bold headings with lists of links.
    func parse(_ page: TDObject) -> [Item] {
        var items: [Item] = [], reading = false, section: String?, next: Int64 = 2
        for block in page.objects("blocks") {
            switch block.type {
            case "pageBlockBlockQuote": if items.isEmpty { reading = true }
            case "pageBlockParagraph" where reading:
                if block.object("text")?.type == "richTextBold" { section = Self.plain(block.object("text")) } else if block.object("text")?.type == "richTexts" { reading = false }
            case "pageBlockList" where reading:
                guard let section else { continue }
                for entry in block.objects("items") {
                    guard let text = entry.objects("blocks").first(where: { $0.type == "pageBlockParagraph" })?.object("text"), let link = Self.link(text), let url = link.string("url") else { continue }
                    var number = next
                    if url.contains("delete-my-account") { number = 1 } else { next += 1 }
                    items.append(Item(id: 15 << 32 | number, title: Self.plain(text), icon: "faq", breadcrumbs: [strings("AccountSettings.FAQ"), section], synonyms: [], row: "",
                                      then: { [weak self] _ in self?.onOpenURL?(url) }))
                }
            default: break
            }
        }
        return items
    }

    // MARK: The settings

    func items() -> [Item] {
        var items: [Item] = []
        func add(_ space: Int64, _ icon: String, _ id: Int64, _ title: String, _ above: [String] = [], words: String? = nil, row: String, focus: String = "", then: ((SettingsLibrary) -> Void)? = nil) {
            let synonyms = words.map { strings("SettingsSearch.Synonyms." + $0, fallback: "").components(separatedBy: "\n") } ?? []
            items.append(Item(id: space << 32 | id, title: strings(title), icon: icon, breadcrumbs: above.map { strings($0) }, synonyms: synonyms, row: row, focus: focus, then: then))
        }

        let edit = "EditAccount.Title"
        func profile(_ id: Int64, _ title: String, _ words: String, above: Bool = true, focus: String = "", then: ((SettingsLibrary) -> Void)? = nil) {
            add(1, "profile", id, title, above ? [edit] : [], words: "EditProfile." + words, row: "headerEdit", focus: focus, then: then)
        }
        profile(0, edit, "Title", above: false)
        profile(1, "AccountSettings.Bio", "Title", focus: "about")
        profile(2, "EditAccount.ChangeNumber", "PhoneNumber") { $0.openProfilePart("phone") }
        profile(3, "EditAccount.Username", "Username") { $0.openProfilePart("username") }
        if settings?.canAddAccount() == true { add(1, "profile", 4, "EditAccount.AddAccount", [edit], words: "EditProfile.AddAccount", row: "") { $0.onAddAccount?() } }
        if settings?.onLogOut != nil { add(1, "profile", 5, "EditAccount.Logout", [edit], words: "EditProfile.Logout", row: "") { $0.onLogOut?() } }

        let stickers = "AccountSettings.Stickers"
        add(5, "stickers", 0, stickers, words: "Stickers.Title", row: "stickers")
        add(5, "stickers", 1, "Stickers.SuggestStickers", [stickers], words: "Stickers.SuggestStickers", row: "stickers", focus: "suggest")
        add(5, "stickers", 3, "InstalledStickers.Tranding", [stickers], words: "Stickers.FeaturedPacks", row: "stickers") { [weak self] _ in self?.onStickers?("stickers.featured") }
        add(5, "stickers", 4, "InstalledStickers.Archived", [stickers], words: "Stickers.ArchivedPacks", row: "stickers") { [weak self] _ in self?.onStickers?("stickers.archived") }

        let notify = "AccountSettings.Notifications", own = "NotificationSettings."
        for (category, base) in [("PrivateChats", Int64(30)), ("GroupChats", 40), ("Channels", 50), ("Stories", 60)] {
            let key = category.prefix(1).lowercased() + category.dropFirst(), stories = category == "Stories"
            func open(_ focus: String) -> (SettingsLibrary) -> Void { { $0.openNotifyCategory(key, focus: focus) } }
            add(6, "notifications", base, own + category, [notify, own + "MessageNotifications"], row: "notifications", then: open(""))
            var rows = stories ? [("Stories.New", "enabled"), ("Stories.Important", "important"), ("Category.ShowSender", "previews")] : [("Category.ShowNotifications", "enabled"), ("MessagesPreview", "previews")]
            rows += [("Category.Sound", "sound"), ("Exceptions.Add", "addException"), ("Exceptions.DeleteAll", "deleteAll")]
            for (index, row) in rows.enumerated() { add(6, "notifications", base + 1 + Int64(index), own + row.0, [notify, own + category], row: "notifications", then: open(row.1)) }
        }
        add(6, "notifications", 70, own + "Reactions", [notify, own + "MessageNotifications"], row: "notifications") { $0.openNotifyReactions(focus: "") }
        for (index, row) in [("Reactions.Messages", "messages"), ("Category.ShowSender", "showSender"), ("Category.Sound", "sound")].enumerated() {
            add(6, "notifications", 71 + Int64(index), own + row.0, [notify, own + "Reactions"], row: "notifications") { $0.openNotifyReactions(focus: row.1) }
        }
        add(6, "notifications", 0, notify, words: "Notifications.Title", row: "notifications")
        func notification(_ id: Int64, _ title: String, _ above: String?, _ words: String?, _ focus: String) {
            add(6, "notifications", id, own + title, [notify] + (above.map { [own + $0] } ?? []), words: words.map { "Notifications." + $0 }, row: "notifications", focus: focus)
        }
        notification(2, "ThisDevice.ShowMessageText", "ThisDevice.Header", "MessageNotificationsPreview", "messagePreviews")
        notification(19, "IncludeChannels", "BadgeHeader", "BadgeIncludeMutedChannels", "includeChannels")
        notification(20, "CountUnreadMessages", "BadgeHeader", "BadgeCountUnreadMessages", "unreadCountCategory")
        notification(21, "ContactJoined", nil, "ContactJoined", "joinedNotifications")
        notification(24, "ThisDevice.DefaultSound", "ThisDevice.Header", nil, "tone")
        notification(22, "ResetAll", nil, "ResetAllNotifications", "reset")

        let privacy = "AccountSettings.PrivacyAndSecurity"
        add(7, "privacy", 0, privacy, words: "Privacy.Title", row: "privacy")
        for (id, title, words, page) in [(Int64(1), "BlockedUsers", "BlockedUsers", "blocked"), (7, "Passcode", nil, "passcode"), (8, "TwoStepVerification", "TwoStepAuth", "twoStep")] as [(Int64, String, String?, String)] {
            add(7, "privacy", id, "PrivacySettings." + title, [privacy], words: words.map { "Privacy." + $0 }, row: "privacy") { $0.openSecurityPage(page) }
        }
        for (id, title, words, kind) in [(Int64(2), "LastSeen", "LastSeen", "presence"), (3, "ProfilePhoto", "ProfilePhoto", "profilePhoto"), (4, "Forwards", "Forwards", "forwards"),
                                         (5, "VoiceCalls", "Calls", "voiceCalls"), (6, "Groups", "GroupsAndChannels", "groupInvitations")] {
            add(7, "privacy", id, "PrivacySettings." + title, [privacy], words: "Privacy." + words, row: "privacy") { $0.openPrivacy(kind) }
        }
        add(7, "privacy", 9, "PrivacySettings.ActiveSessions", [privacy], words: "Privacy.AuthSessions", row: "sessions")
        add(7, "privacy", 10, "PrivacySettings.DeleteAccountHeader", [privacy], words: "Privacy.DeleteAccountIfAwayFor", row: "privacy", focus: "accountTimeout")
        add(7, "privacy", 14, "Suggest.Frequent.Contacts", [privacy], words: "Privacy.Data.TopPeers", row: "privacy", focus: "topPeers")
        add(7, "privacy", 15, "PrivacyAndSecurity.ClearCloudDrafts", [privacy], words: "Privacy.Data.DeleteDrafts", row: "privacy", focus: "cloudDraft")

        let data = "AccountSettings.DataAndStorage", storage = "DataAndStorage.StorageUsage", autoplay = "DataAndStorage.Autoplay.Header"
        add(8, "data", 0, data, words: "Data.Title", row: "data")
        add(8, "data", 1, storage, [data], words: "Data.Storage.Title", row: "data") { $0.openStorage() }
        add(8, "data", 2, "StorageUsage.KeepMedia", [data, storage], words: "Data.Storage.KeepMedia", row: "data") { $0.openStorage() }
        add(8, "data", 3, "LogoutOptions.ClearCacheTitle", [data, storage], words: "Data.Storage.ClearCache", row: "data") { $0.openStorage() }
        add(8, "data", 4, "DataAndStorage.NetworkUsage", [data], words: "Data.NetworkUsage", row: "data") { $0.onPush?("settings.network_usage", "NetworkUsage.NetworkUsage", [:]) }
        add(8, "data", 7, "DataAndStorage.AutomaticDownload.Reset", [data], words: "Data.AutoDownloadReset", row: "data", focus: "reset")
        add(8, "data", 8, "DataAndStorage.Autoplay.GIFs", [data, autoplay], words: "Data.AutoplayGifs", row: "data", focus: "autoplayGifs")
        add(8, "data", 9, "DataAndStorage.Autoplay.Videos", [data, autoplay], words: "Data.AutoplayVideos", row: "data", focus: "autoplayVideos")

        let proxy = "AccountSettings.Proxy"
        add(2, "proxy", 0, proxy, words: "Proxy.Title", row: "proxy")
        add(2, "proxy", 1, "ProxySettings.AddProxy", [proxy], words: "Proxy.AddProxy", row: "proxy")
        if hasSocks() { add(2, "proxy", 2, "ProxySettings.UseForCalls", [proxy], words: "Proxy.UseForCalls", row: "proxy") }

        let theme = "AccountSettings.Theme"
        add(9, "appearance", 0, theme, words: "Appearance.Title", row: "appearance")
        add(9, "appearance", 1, "AppearanceSettings.TextSize.Header", [theme], words: "Appearance.TextSize", row: "appearance", focus: "theme_text_size")
        add(9, "appearance", 2, "GeneralSettings.ChatBackground", [theme], words: "Appearance.ChatBackground", row: "appearance") { $0.openWallpapers(chat: nil) }
        add(9, "appearance", 5, "Appearance.Settings.AutoNight", [theme], words: "Appearance.AutoNightTheme", row: "appearance") { $0.onPush?("settings.autonight", "AutoNight.Settings.Title", [:]) }
        add(9, "appearance", 8, "AppearanceSettings.ColorTheme.Header", [theme], words: "Appearance.ColorTheme", row: "appearance", focus: "theme_accent_list")
        add(9, "appearance", 7, "AppearanceSettings.ChatView.Header", [theme], words: "Appearance.ChatMode", row: "appearance", focus: "theme_chat_mode")

        let language = "AccountSettings.Language"
        add(10, "language", 0, language, words: "AppLanguage", row: "language")
        if let settings {
            let packs = settings.languagePacks()
            var seen: Set<String> = [strings.packId], index: Int64 = 1
            for pack in packs.saved + packs.official {
                guard case let .record(pack) = pack, let code = pack["code"]?.asString, seen.insert(code).inserted else { continue }
                items.append(Item(id: 10 << 32 | index, title: pack["localized"]?.asString?.nonEmpty ?? code, icon: "language", breadcrumbs: [strings(language)],
                                  synonyms: [pack["title"]?.asString ?? ""], row: "", then: { $0.changeLanguage(code) }))
                index += 1
            }
        }

        add(14, "support", 0, "AccountSettings.AskQuestion", words: "Support", row: "") { [weak self] settings in
            guard let self, let modals = settings.modals else { return }
            Task { @MainActor in await self.askQuestion(modals) }
        }
        add(15, "faq", 0, "AccountSettings.FAQ", words: "FAQ", row: "") { [weak self] _ in self?.openFAQ() }
        return items
    }
}

import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The libraries behind the Settings pages (the Mac's own documents, `SettingsPages`): appearance, language,
/// notifications, privacySecurity, dataStorage, sessions, folders, installedStickers, editAccountInfo and AlkuGram's
/// own `alkugram`. They read TDLib (getters only on a real account) and the device's `LocalSettings`.
///
/// What changes the account on the server goes through `serverChange(_:cache:value:publishing:)`: shown at once, sent, and
/// taken back with an error toast when TDLib refuses. Changes not wired to a request yet (`unsentChange`) update the
/// invented state in demo mode and are only logged on a real account.
/// Device-only preferences (theme, language, AlkuGram's switches, notification and media options) are saved locally.
public final class SettingsLibrary {
    /// Whole chats' translation, which Settings ▸ Language has switches for (ChatTranslation.swift).
    public var translation: ChatTranslation? { didSet { publish(["language.list"]) } }
    let account: Account
    let avatars: Avatars
    let strings: Strings
    public var settings: LocalSettings
    /// Off for invented data (`--demo`): the pages show invented values and nothing is asked of TDLib.
    public var loadsFromServer = true
    /// The palette the window is drawn with (`Palette.name`).
    public var themeName = AppearanceSettings.firstLight
    /// The user picked a theme (a palette name); the host re-colours the window and saves the choice.
    public var onTheme: ((String) -> Void)?
    /// The user picked a language (a code with bundled strings); the host switches it live and saves the choice.
    public var onLanguage: ((String) -> Void)?
    /// Opens Settings ▸ Language ("Other" of the language's question).
    public var onOpenLanguages: (() -> Void)?
    /// "denied" when the desktop lets no notifications of this app through, and its page of those switches.
    public var notificationAuthorization: () -> String = { "authorized" }
    public var onNotificationSettings: (() -> Void)?
    /// The language pack being downloaded, and where the packs of links are translated.
    var languageLoading = "", languageURLs: [String: String] = [:]
    /// A page asked to open another page: the document and its initial state (AlkuGram's categories).
    public var onPush: ((_ document: String, _ title: String, _ state: [String: Value]) -> Void)?
    /// The user moved the folders to the left (true) or the top (Settings ▸ Chat Folders ▸ Tabs).
    public var onFoldersOnLeft: ((Bool) -> Void)?
    /// The folders' definitions and changes (branch mac4-list); without it folder changes do nothing.
    public var folderService: ChatFolderService?
    /// Settings ▸ Chat Folders asked to edit a folder (nil: a new one).
    public var onFolderEdit: ((Int64?) -> Void)?
    /// A page asked to go back (`navigate.back`: the folder editor's Discard).
    public var onBack: (() -> Void)?
    /// Settings ▸ Chat Folders ▸ a folder's menu ▸ Add Chats.
    public var onFolderAddChats: ((Int64) -> Void)?
    /// Told what a page asked for that is not built (or not sent on a real account), for the log.
    public var onUnbuilt: ((String) -> Void)?
    /// Rows that open in a way of their own; false: their page opens as the others do.
    public var rowOpeners: [String: () -> Bool] = [:]
    /// A change was refused by the server: the text to show.
    public var onError: ((String) -> Void)?
    /// The accounts (branch mac4-login): whether another can be added, Add Account, and Log Out of this one.
    public var canAddAccount: () -> Bool = { false }
    /// The signed-in accounts, the open one included.
    public var accountCount: () -> Int = { 1 }
    public var onAddAccount: (() -> Void)?
    public var onLogOut: (() -> Void)?

    /// The window's modals and peer picker (branch mac7-privacy: the security pages open windows of their own).
    public weak var modals: ModalHost?
    /// The chat's place in the window and the monitor's size, for the wallpaper's preview.
    public var wallpaperArea: (() -> (chat: CGSize, screen: CGSize?))?
    public weak var pickers: PeerPicker?
    /// The file dialog for one picture: its path, or nil.
    public var pickPicture: ((@escaping (String?) -> Void) -> Void)?
    /// The photo editor with a round window; without one the middle square is taken (Settings+Host).
    public var photoEditors: PhotoEditors?
    /// Looks for a sign-in code with the camera, then calls `scanned`.
    public var scanLink: (() -> Void)?
    /// A page asked for a profile (an exception, a blocked user).
    public var onOpenProfile: ((Int64) -> Void)?
    /// The local passcode (Passcode+Host).
    public var passcode: PasscodeStore?
    /// Whether the account's database is encrypted, and where its key is (Encryption+Host); "" hides the section.
    public var encryption: () -> String = { "" }
    public var onEncrypt: (() -> Void)?
    /// Privacy ▸ Hidden Chats and Lockdown Mode: "hiddenChats" or "lockdown" (HiddenChats+Host, Lockdown+Host).
    /// Lockdown Mode's switch: the host explains or asks first (Lockdown+Host.swift).
    public var onLockdown: ((Bool) -> Void)?
    /// Its limits were there before it: they are changed by hand.
    public var onLockdownManual: (() -> Void)?
    public var onProtectionPage: ((String) -> Void)?
    /// A flow's new first page was pushed: the pages under it whose document's name starts so go.
    public var onReplaceFlow: ((String) -> Void)?
    let twoStep = TwoStepSession()
    /// The open privacy rule and what is on its way there (SettingsLibrary+Privacy).
    var privacyEditor: PrivacyEditor?
    var uploadsPublicPhoto = false
    var loadsMoreBlocked = false
    /// Redraws the open session window.
    var sessionDetailsChanged: (() -> Void)?

    // Branch mac7-settings: the pages' own media, links out, and what they keep while open.
    /// Animations, custom emoji and covers for the windows the pages open (SettingsLayers).
    public var pageLayers: LoomHostedLayerFactory?
    /// An `Image` name for a custom emoji (EmojiStills.name).
    public var emojiImage: (String) -> String = { "customEmoji:" + $0 }
    public var onOpenURL: ((String) -> Void)?
    /// "ask" (Ask a Question) or "faq".
    public var onHelp: ((String) -> Void)?
    var photoUpload: PhotoUpload?
    public var avatarConstructor: AvatarConstructor?
    /// AlkuGram's settings (AlkuGram/AlkuGramPages.swift): categories other features add, and rows whose choice does more
    /// than keep a number (true: it was taken care of).
    public var alkuExtraPages: () -> [AlkuGramPage] = { [] }
    public var alkuChoose: [String: (Int) -> Bool] = [:]
    var colorDraft: ColorDraft?
    /// Asks for a sound file (the desktop's file chooser).
    public var pickSound: ((@escaping (String?) -> Void) -> Void)?
    let tones = TonePlayer()
    /// The notification page's category, the chat of the open exception window, what the sound page edits.
    var notifyCategory = "privateChats"
    var notifyException: (id: Int64, stories: Bool, isNew: Bool)?
    var soundTarget = SoundTarget.app
    var downloadKind = AutoDownload.Kind.photo
    var storagePage = StoragePage()
    var storagePagesUnder: [StoragePage] = []
    public private(set) lazy var storageMedia = StorageMedia(account: account, strings: strings)
    /// Off where cached files must never be deleted (shots of the real account).
    public var enforcesStorage = true
    /// Scrolls the shown page to its top.
    public var onScrollTop: (() -> Void)?
    /// Asks for a folder (the desktop's file chooser).
    public var pickFolder: ((@escaping (String?) -> Void) -> Void)?
    /// Asks for a skin's folder; starts AlkuGram again on the same account (SettingsLibrary+Skins).
    public var pickSkin: ((@escaping (String?) -> Void) -> Void)?
    public var onRestart: (() -> Void)?
    /// Chats the user added to the exceptions while the page is open.
    var keptExceptions: Set<Int64> = []
    /// Messages in bubbles over the wallpaper, or in a plain list.
    var bubbled: Bool { appearance.bubbled }
    public lazy var appearance = AppearanceSettings(settings)
    /// The palette the window is drawn with, the picked accent in it.
    var palette: Palette? { appearance.palette(themeName) }
    var accentDraft: AccentDraft?
    var themeDraft: ThemeDraft?
    /// "Export Telegram Data" (Data and Storage).
    public var onExport: (() -> Void)?
    /// The languages the desktop has a spelling dictionary for (General); without one the page offers none.
    public var spellingLanguages: [String] = [] { didSet { publish(["generalSettings.state"]) } }
    /// Asks for a `.palette` file to read, and for a place to save a file with this name.
    public var pickPalette: ((@escaping (String?) -> Void) -> Void)?
    public var pickSaveFile: ((_ name: String, @escaping (String?) -> Void) -> Void)?
    var wallpapers = WallpaperState()
    /// The desktop asks for dark windows (the auto-night theme's System mode).
    public var systemIsDark: () -> Bool = { false }
    /// The shared folders' windows.
    public var folderSharing: FolderSharing?
    /// A switch of General ("contactsTab", "bigEmoji", "power", …) changed.
    public var onGeneral: ((String) -> Void)?
    /// The tray icon and the start with the desktop (SettingsLibrary+System.swift).
    public let system = SystemRows()
    /// The wallpaper of all chats (or a chat's) changed.
    public var onWallpaper: (() -> Void)?
    /// A wallpaper's file came.
    public var onWallpaperFile: (() -> Void)?
    /// Shares a link to chats.
    public var onShareLink: ((String) -> Void)?

    private struct Subscriber {
        let args: [Value]
        let emit: (Value) -> Void
    }
    private var producers: [String: ([Value]) -> Value] = [:]
    private var subscribers: [String: [UUID: Subscriber]] = [:]
    /// TDLib's answers to the pages' reads, by request key.
    var server: [String: TDObject] = [:]
    private var pending: [String: Set<String>] = [:]
    /// Invented server state for demo mode (privacy rules, sessions, sticker sets…), changed by the pages' setters.
    var demoState: [String: Any] = [:]

    public init(account: Account, avatars: Avatars, strings: Strings, settings: LocalSettings) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
        self.settings = settings
    }

    // MARK: Plumbing

    /// A source whose value `produce` builds from the call's arguments; `load` asks TDLib for what it reads.
    func source(_ libraries: LoomLibraries, _ name: String, load: (() -> Void)? = nil, produce: @escaping ([Value]) -> Value) {
        producers[name] = produce
        libraries.implementSource(name) { [weak self] args, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self.subscribers[name, default: [:]][id] = Subscriber(args: args, emit: emit)
            emit(produce(args))
            load?()
            return { [weak self] in self?.subscribers[name]?.removeValue(forKey: id) }
        }
    }

    private var actions: [String: ([Value]) -> Void] = [:]
    /// Runs one of the pages' actions, as the document's call does (the tests).
    func perform(_ name: String, _ args: [Value] = []) { actions[name]?(args) }

    func action(_ libraries: LoomLibraries, _ name: String, _ body: @escaping ([Value]) -> Void) {
        actions[name] = body
        libraries.implementAction(name) { args, call in
            body(args)
            call.reply()
        }
    }

    /// Draws the sources named again (all when nil).
    func publish(_ names: [String]? = nil) {
        for name in names ?? Array(subscribers.keys) {
            guard let produce = producers[name] else { continue }
            for subscriber in subscribers[name]?.values ?? [:].values { subscriber.emit(produce(subscriber.args)) }
        }
    }

    /// Asks TDLib once per page opening for `request`, keeps the answer under `key` and draws `names` again.
    /// `inDemo`: demo mode's server answers this one too (DemoSecurity), so the page shows no values of its own.
    func read(_ key: String, _ request: TDObject, inDemo: Bool = false, publishing names: [String]) {
        guard loadsFromServer ? account.authState == .ready : inDemo else { return }
        // Another page may be waiting for the same answer: it is told too.
        if pending[key] != nil { pending[key]?.formUnion(names); return }
        pending[key] = Set(names)
        Task { @MainActor in
            do { self.server[key] = try await self.account.client.request(request) } catch {
                FileHandle.standardError.write(Data("alkugram: \(request.type): \(error)\n".utf8))
            }
            let waiting = self.pending.removeValue(forKey: key) ?? []
            self.publish(waiting.sorted())
        }
    }

    /// The Premium page, for what needs Premium.
    public var onPremium: () -> Void = {}
    func unbuilt(_ what: String) { onUnbuilt?(what) }

    /// A server change without its request yet: applied to the invented state in demo mode, only logged otherwise.
    func unsentChange(_ what: String, demo: () -> Void) {
        if loadsFromServer { unbuilt("\(what) (server change, not sent)") } else { demo() }
    }

    /// Changes the account on the server: `apply` shows the change at once, `request` is sent, and when TDLib refuses it
    /// `revert` takes the change back and `onError` shows why. `done` is told how it ended.
    func serverChange(_ request: TDObject, apply: () -> Void, revert: @escaping () -> Void, done: ((Bool) -> Void)? = nil) {
        apply()
        Task { @MainActor in
            do {
                _ = try await self.account.client.request(request)
                done?(true)
            } catch {
                FileHandle.standardError.write(Data("alkugram: \(request.type): \(error)\n".utf8))
                revert()
                self.onError?(self.strings("UnknownError", fallback: "An error occurred, please try again later."))
                done?(false)
            }
        }
    }

    /// `serverChange` for what `read` keeps in `server[key]`: the pages show `value` (the object TDLib would answer the
    /// read with) at once, and what the server last confirmed when it refuses.
    ///
    ///     serverChange(TDObject("setAccountTtl", ["ttl": ttl.fields]), cache: "privacy.ttl", value: ttl, publishing: names)
    func serverChange(_ request: TDObject, cache key: String, value: TDObject, publishing names: [String], done: ((Bool) -> Void)? = nil) {
        if changing[key] == nil { changing[key] = (0, server[key]) }
        changing[key]!.count += 1
        serverChange(request, apply: {
            server[key] = value
            publish(names)
        }, revert: {}) { [weak self] sent in
            guard let self, var change = self.changing[key] else { done?(sent); return }
            change.count -= 1
            if sent { change.confirmed = value }
            self.changing[key] = change.count == 0 ? nil : change
            // The newest of several changes decides what stays.
            if !sent, change.count == 0 {
                self.server[key] = change.confirmed
                self.publish(names)
            }
            done?(sent)
        }
    }
    /// The changes on their way per key, and the last value the server is known to have.
    private var changing: [String: (count: Int, confirmed: TDObject?)] = [:]

    public func install(into libraries: LoomLibraries) {
        installAlkuGram(libraries)
        installAppearance(libraries)
        installSkins(libraries)
        installAutoNight(libraries)
        installLanguage(libraries)
        installAccount(libraries)
        installPrivacy(libraries)
        installLockdown(libraries)
        installPrivacyPages(libraries)
        installPassword(libraries)
        installPasscode(libraries)
        installNotifications(libraries)
        installSessions(libraries)
        installDataStorage(libraries)
        installAutosave(libraries)
        installAutoDownload(libraries)
        installNetworkUsage(libraries)
        installStorageUsage(libraries)
        installStorageMedia(libraries)
        installFolders(libraries)
        installArchive(libraries)
        installGeneral(libraries)
        action(libraries, "navigate.back") { [weak self] _ in self?.onBack?() }
        action(libraries, "navigate.storage") { [weak self] _ in self?.openStorage() }
        action(libraries, "navigate.support") { [weak self] _ in self?.onHelp?("ask") }
        action(libraries, "navigate.faq") { [weak self] _ in self?.onHelp?("faq") }
        action(libraries, "navigate.changePhone") { [weak self] _ in self?.openProfilePart("phone") }
        for name in ["passcode", "premium", "link", "aiChat", "createChannel", "aiAgentAccess"] {
            action(libraries, "navigate." + name) { [weak self] args in self?.unbuilt("navigate.\(name)(\(args.first?.text ?? ""))") }
        }
    }

    /// The account, users or folders changed: the open pages are drawn again.
    public func setNeedsUpdate() { publish() }

    // MARK: Formatting

    /// `String.prettySized`: "512 KB", "1.2 MB", "3 GB".
    static func size(_ bytes: Int64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(bytes)
        var unit = 0
        while value >= 1024, unit < units.count - 1 { value /= 1024; unit += 1 }
        let text = unit == 0 || value >= 100 || value == value.rounded() ? String(format: "%.0f", value) : String(format: "%.1f", value)
        return text + " " + units[unit]
    }

    // MARK: language

    /// The languages there are strings for, as the Mac lists localization packs: the English name and the native one.
    static let languageNames: [String: (title: String, localized: String)] = [
        "en": ("English", "English"), "ru": ("Russian", "Русский"), "uk": ("Ukrainian", "Українська"), "de": ("German", "Deutsch"),
        "es": ("Spanish", "Español"), "fr": ("French", "Français"), "it": ("Italian", "Italiano"), "pt": ("Portuguese", "Português"),
    ]

    func languageData() -> Value {
        let packs = languagePacks()
        return .record([
            "current": .string(strings.packId), "baseLanguage": .string(strings.language), "loading": .string(languageLoading),
            "saved": .list(packs.saved), "official": .list(packs.official), "translateChats": .bool(translation?.translatesChats ?? false),
            "premium": .bool(translation?.isPremium() ?? false), "ignoredCodes": .list((translation?.ignored ?? []).map { .string($0) }),
            "translationLanguages": .list(translation == nil ? [] : Language.all.map { language in
                .record(["language": .string(strings(language.key, fallback: language.name)), "localizationKey": .string(language.key), "codes": .list(language.codes.map { .string($0) })])
            }),
        ])
    }

    func installLanguage(_ libraries: LoomLibraries) {
        source(libraries, "language.list", load: { [weak self] in self?.readLanguages() }) { [weak self] _ in self?.languageData() ?? .null }
        for (name, run) in [("change", SettingsLibrary.changeLanguage), ("apply", SettingsLibrary.applyLanguage), ("remove", SettingsLibrary.removeLanguage), ("openPlatform", SettingsLibrary.openPlatform)] {
            action(libraries, "language." + name) { [weak self] args in
                if let self, let code = args.first?.asString { run(self)(code) }
            }
        }
        action(libraries, "language.toggleTranslateChats") { [weak self] _ in
            self?.translation?.translatesChats.toggle()
            self?.publish(["language.list"])
        }
        action(libraries, "language.doNotTranslate") { [weak self] args in
            self?.translation?.toggleIgnored(args.first?.asString ?? "")
            self?.publish(["language.list"])
        }
    }
}

extension Value {
    /// A switch's value: a bool, or a number that is not zero.
    var flag: Bool? {
        if case let .bool(value) = self { return value }
        return asDouble.map { $0 != 0 }
    }
}

import Foundation
import TDClient

/// Where an account's data lives and which Telegram servers it talks to.
public struct AccountConfig {
    public var directory: URL
    public var testDC: Bool
    public var credentials: ApiCredentials
    /// What the account's other devices call this one (`device_model`), told to Telegram at each start.
    public var deviceName: String

    public static let defaultDeviceName = "Linux"
    /// Where LocalSettings keeps the name the user gave this device (Settings ▸ Devices ▸ Rename).
    public static let deviceNameKey = "device.name"

    public init(directory: URL, testDC: Bool, credentials: ApiCredentials, deviceName: String? = nil) {
        self.deviceName = deviceName?.isEmpty == false ? deviceName! : Self.defaultDeviceName
        self.directory = directory
        self.testDC = testDC
        self.credentials = credentials
    }
}

public struct ApiCredentials {
    public var id: Int
    public var hash: String

    /// The sample credentials TDLib publishes in its examples (`td/example`). Used only with the test DC, as agreed;
    /// a production account needs the user's own credentials.
    public static let tdlibSampleForTestDC = ApiCredentials(id: 94575, hash: "a3406de8d171bb422bb6ddf3bbd800e2")

    private static var file: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/AlkuGram/api.json") }
    /// Whether api.json is there at all (`user` is nil too when it cannot be read).
    public static var fileExists: Bool { FileManager.default.fileExists(atPath: file.path) }

    /// The user's own credentials: `ALKUGRAM_API_ID` / `ALKUGRAM_API_HASH`, or `~/.config/AlkuGram/api.json`
    /// (`{"api_id": 123, "api_hash": "…"}`); without either, those a package brings (`BuiltInKeys`).
    public static func user() -> ApiCredentials? {
        let env = ProcessInfo.processInfo.environment
        if let id = env["ALKUGRAM_API_ID"].flatMap(Int.init), let hash = env["ALKUGRAM_API_HASH"], !hash.isEmpty {
            return ApiCredentials(id: id, hash: hash)
        }
        guard fileExists else { return BuiltInKeys.shared?.api }
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = (json["api_id"] as? Int) ?? (json["api_id"] as? String).flatMap(Int.init),
              let hash = json["api_hash"] as? String else { return nil }
        return ApiCredentials(id: id, hash: hash)
    }
}

public enum AuthState: Equatable {
    case starting
    case waitPhoneNumber
    case waitCode(phone: String, length: Int)
    case waitPassword(hint: String)
    case waitRegistration
    /// QR sign-in: the `tg://login?token=…` link the phone that is signed in scans.
    case waitOtherDevice(link: String)
    case ready
    case closing
    case closed
    case other(String)
}

/// One signed-in (or signing-in) Telegram account: the TDLib client and the stores built from its updates.
public final class Account {
    public let config: AccountConfig
    public let client: TDClient
    public let store = Store()
    public let history: HistoryStore
    /// Messages waiting for their time.
    public let scheduled = ScheduledMessages()
    /// Active stories and the contents loaded (StoryStore.swift).
    public let stories = StoryStore()
    /// Topics of forums, of channels' direct messages and of Saved Messages (TopicStore.swift).
    public private(set) lazy var topics = TopicStore(client: client, store: store)
    /// Quick replies and the rooms they are written in (QuickReplies.swift).
    public private(set) lazy var replies = QuickReplies(self)
    /// Downloads and uploads (FileTransfers.swift).
    public private(set) lazy var files = FileTransfers(client: client)
    /// AlkuGram's views gain on posts of the user's channels (ViewsTracker.swift), kept beside kept-messages.json.
    public private(set) lazy var viewsTracker = ViewsTracker(url: config.directory.appendingPathComponent("alkugram/views.json"))
    /// Where the user's own forwards came from (ForwardSources.swift).
    public private(set) lazy var forwardSources = ForwardSources(url: config.directory.appendingPathComponent("alkugram/forward-sources.json"))

    /// Chats behind a phrase (HiddenChats.swift).
    public private(set) lazy var hidden = HiddenChats(self)

    /// Telegram's News: the channels' feed and the recommended posts (NewsFeed.swift).
    public private(set) lazy var news = NewsFeed(client: client, store: store, keptURL: config.directory.appendingPathComponent("alkugram/news-foryou.json"))

    public private(set) var authState: AuthState = .starting {
        didSet { if authState != oldValue { onAuthState?(authState) } }
    }
    public var onAuthState: ((AuthState) -> Void)?
    /// TDLib's latest `authorizationState…` object (the code's delivery, the password's recovery address, …).
    public private(set) var authObject: TDObject?
    /// Every `updateAuthorizationState`, even one that leaves `authState` equal (a resent code, a new QR link).
    public var onAuthorizationState: ((TDObject) -> Void)?
    /// Called after each update the stores applied, with the update's type.
    public var onChange: ((String) -> Void)?
    /// Every update, before the stores apply it (AlkuGram features hook in here).
    public var onRawUpdate: ((TDObject) -> Void)?

    /// `client`: a real TDLib client, or one with a FakeTDServer (demo mode, tests).
    public init(config: AccountConfig, client: TDClient = TDClient()) {
        self.config = config
        self.history = HistoryStore(keptURL: config.directory.appendingPathComponent("alkugram/kept-messages.json"))
        self.client = client
        store.veil = client.veil
        stories.veil = client.veil
        client.onUpdate = { [weak self] update in self?.handle(update) }
        client.route = { [weak self] in self?.replies.route($0) ?? TDClient.Route.answer(TDObject("error", ["code": 400, "message": "Closed"])) }
        hidden.load()
    }

    /// Lets the client tell others what the user does (read receipts, typing, drafts…: `TDClient.telling`) only in a
    /// window the user runs; headless shots and demo mode send none of it.
    public func setRunMode(shot: Bool, demo: Bool) {
        client.tellsOthers = !shot && !demo
        client.spendsForReal = !shot && !demo
    }

    /// The keys to open TDLib's database with, the likeliest first; an empty one is a database without a key
    /// (`DatabaseKeys.candidates`). Set before `start`.
    public var databaseKeys = [Data()]
    /// TDLib opened the database with this key, or took none of them (nil).
    public var onDatabase: ((Data?) -> Void)?
    /// Whether the database is open with a key: only then does this device keep secret chats.
    public private(set) var isEncrypted = false
    /// The user lets Telegram's servers make previews of links sent in secret chats (SecretChats.swift).
    public var secretLinkPreviews = false

    /// Any request wakes TDLib, and it asks for its parameters then: they wait for `start`, when `databaseKeys` are known.
    private var isStarted = false

    /// Starts TDLib: it answers with `updateAuthorizationState`, which drives the rest.
    public func start() {
        isStarted = true
        if authObject?.type == "authorizationStateWaitTdlibParameters" { openDatabase(databaseKeys[...]) }
        client.send(TDObject("getOption", ["name": "version"]))
    }

    public func submitPhone(_ phone: String) {
        client.send(TDObject("setAuthenticationPhoneNumber", ["phone_number": phone]), completion: logError)
    }

    public func submitCode(_ code: String) {
        client.send(TDObject("checkAuthenticationCode", ["code": code]), completion: logError)
    }

    public func submitPassword(_ password: String) {
        client.send(TDObject("checkAuthenticationPassword", ["password": password]), completion: logError)
    }

    public func register(firstName: String, lastName: String) {
        client.send(TDObject("registerUser", ["first_name": firstName, "last_name": lastName]), completion: logError)
    }

    public var onError: ((TDError) -> Void)?

    /// Signs this account out on the server; TDLib then deletes its local data and closes.
    public func logOut(completion: ((TDObject) -> Void)? = nil) {
        client.send(TDObject("logOut")) { result in completion?(result) }
    }

    /// Closes TDLib (the database stays); `authState` becomes `.closed`.
    public func close() {
        client.send(TDObject("close"))
    }

    private func logError(_ result: TDObject) {
        if result.type == "error" {
            onError?(TDError(code: result.int("code") ?? 0, message: result.string("message") ?? ""))
        }
    }

    /// Told the updates about hidden chats, which nobody else hears of.
    var onConcealed: ((TDObject) -> Void)?
    /// Calls that were shown: one of a person whose space is closed meanwhile goes on to its end.
    private var shownCalls: Set<Int64> = []

    private func handle(_ update: TDObject) {
        hidden.learn(update)
        let call = update.type == "updateCall" ? update.object("call") : nil
        if client.veil.conceals(update), !shownCalls.contains(call?.int("id") ?? 0) {
            store.apply(update)
            stories.apply(update)
            topics.apply(update)
            if let call { decline(call) }
            onConcealed?(update)
            countsChanged()
            return
        }
        if let id = call?.int("id") { shownCalls.insert(id) }
        if ["updateUnreadChatCount", "updateUnreadMessageCount"].contains(update.type), !hidden.ids.isEmpty {
            store.apply(update)
            countsChanged()
            return
        }
        let update = client.veil.veiled(update: update)
        onRawUpdate?(update)
        if update.type == "updateAuthorizationState", let state = update.object("authorization_state") {
            applyAuthState(state)
        } else {
            store.apply(update)
            if !scheduled.apply(update) { history.apply(update) }
            stories.apply(update)
            topics.apply(update)
            replies.apply(update)
            files.apply(update)
            forwardSources.apply(update)
            news.apply(update)
        }
        onChange?(update.type)
    }

    /// A hidden person calls: nothing rings and nothing is said (never in a shot).
    private func decline(_ call: TDObject) {
        guard !call.bool("is_outgoing"), call.object("state")?.type == "callStatePending", client.tellsOthers || client.fake != nil else { return }
        client.sendUnveiled(TDObject("discardCall", ["call_id": call.int("id") ?? 0, "is_disconnected": false, "invite_link": "", "duration": 0, "is_video": call.bool("is_video"), "connection_id": "0"]))
    }

    /// How long to wait for the rest of a burst before the counts are told: TDLib sends the count and the chat it changed for
    /// apart, and the number between them would tell of a hidden chat (tests: 0).
    public var countDelay = 0.05
    private var countsWait = false

    /// The unread counts without the hidden chats, once a burst of updates is over.
    func countsChanged() {
        guard !countsWait else { return }
        countsWait = true
        let tell = { [weak self] in
            guard let self else { return }
            countsWait = false
            for (type, counts) in [("updateUnreadMessageCount", store.unreadMessages), ("updateUnreadChatCount", store.unreadChats)] {
                for (kind, count) in counts {
                    onRawUpdate?(TDObject(type, ["chat_list": kind.td, "unread_count": count.count, "unread_unmuted_count": count.unmuted]))
                }
            }
            onChange?("updateUnreadChatCount")
        }
        if countDelay == 0 { tell() } else { DispatchQueue.main.asyncAfter(deadline: .now() + countDelay, execute: tell) }
    }

    /// Chats were hidden or shown: everything drawn from the stores is out of date.
    func visibilityChanged(shown: [ChatSummary]) {
        // Whoever keeps something of each chat has not heard of these.
        for chat in shown { onRawUpdate?(TDObject("updateNewChat", ["chat": chat.raw.fields])) }
        for type in ["updateNewChat", "updateChatPosition", "updateChatFolders", "updateChatActiveStories"] { onChange?(type) }
        countsChanged()
    }

    private func applyAuthState(_ state: TDObject) {
        authObject = state
        if state.type == "authorizationStateLoggingOut" { hidden.signedOut() }
        if state.type == "authorizationStateReady" { hidden.ready() }
        defer { onAuthorizationState?(state) }
        switch state.type {
        case "authorizationStateWaitTdlibParameters":
            if isStarted { openDatabase(databaseKeys[...]) }
            authState = .starting
        case "authorizationStateWaitPhoneNumber": authState = .waitPhoneNumber
        case "authorizationStateWaitCode":
            let info = state.object("code_info")
            let length = info?.object("type")?.int("length") ?? 5
            authState = .waitCode(phone: info?.string("phone_number") ?? "", length: Int(length))
        case "authorizationStateWaitPassword": authState = .waitPassword(hint: state.string("password_hint") ?? "")
        case "authorizationStateWaitRegistration": authState = .waitRegistration
        case "authorizationStateWaitOtherDeviceConfirmation": authState = .waitOtherDevice(link: state.string("link") ?? "")
        case "authorizationStateReady": authState = .ready
        case "authorizationStateClosing", "authorizationStateLoggingOut": authState = .closing
        case "authorizationStateClosed": authState = .closed
        default: authState = .other(state.type)
        }
    }

    private func openDatabase(_ keys: ArraySlice<Data>) {
        guard let key = keys.first else { onDatabase?(nil); return }
        // Before the first chat is told of.
        hidden.read(with: key)
        sendParameters(key) { [weak self] result in
            guard let self else { return }
            guard result.type == "error" else {
                self.isEncrypted = !key.isEmpty
                self.history.openKept(with: key)
                self.hidden.opened(with: key)
                self.onDatabase?(key)
                return
            }
            // 401: the key is wrong. TDLib has changed nothing and waits for its parameters again.
            if result.int("code") == 401, self.authObject?.type == "authorizationStateWaitTdlibParameters" { self.openDatabase(keys.dropFirst()); return }
            self.logError(result)
        }
    }

    private func sendParameters(_ key: Data, completion: @escaping (TDObject) -> Void) {
        let dir = config.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        client.send(TDObject("setTdlibParameters", [
            "use_test_dc": config.testDC,
            "database_directory": dir.appendingPathComponent("db").path,
            "files_directory": dir.appendingPathComponent("files").path,
            "database_encryption_key": key.base64EncodedString(),
            "use_file_database": true,
            "use_chat_info_database": true,
            "use_message_database": true,
            "use_secret_chats": !key.isEmpty,
            "api_id": config.credentials.id,
            "api_hash": config.credentials.hash,
            "system_language_code": "en",
            "device_model": config.deviceName,
            "system_version": "",
            "application_version": AlkuGramVersion.string,
        ]), completion: completion)
    }

    /// Asks TDLib to load the main chat list until it has `count` chats or there are no more.
    @MainActor public func loadMainChats(count: Int = 100) async {
        await loadChats(.main, count: count)
    }

    /// Asks TDLib to load a chat list until it has `count` chats or there are no more.
    @MainActor public func loadChats(_ kind: ChatListKind, count: Int = 100) async {
        while store.list(kind).count < count {
            do {
                _ = try await client.request(TDObject("loadChats", ["chat_list": kind.td, "limit": 50]))
            } catch {
                return // 404: everything is loaded
            }
        }
    }
}

extension Account {
    /// Loads up to `limit` of a chat's latest messages into `history`. Read-only: it neither opens the chat nor
    /// marks anything read on the server.
    /// Returns the oldest message loaded (nil when none came).
    /// On the main actor: the store it fills is read there while drawing.
    @MainActor @discardableResult
    public func loadHistory(_ chatId: Int64, limit: Int = 60) async -> Int64? {
        var from: Int64 = 0
        var loaded = 0
        var tries = 0
        while loaded < limit, tries < 8 {
            tries += 1
            guard let result = try? await client.request(TDObject("getChatHistory", [
                "chat_id": chatId, "from_message_id": from, "offset": 0, "limit": min(50, limit - loaded), "only_local": false,
            ])) else { break }
            let messages = result.objects("messages")
            if messages.isEmpty {
                history.markLoaded(chatId)
                break
            }
            history.insert(messages)
            loaded += messages.count
            from = messages.compactMap { $0.int("id") }.min() ?? 0
        }
        return from == 0 ? nil : from
    }
}

public enum AlkuGramVersion {
    public static let string = "13.5"
    /// Counts the builds that were given out; the update check compares it. Raise it with every release.
    public static let build = 1
}

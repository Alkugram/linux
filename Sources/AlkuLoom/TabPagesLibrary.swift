import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The libraries behind the bottom tabs' pages other than the chats, each the Mac's own document:
/// `contacts.list.loom` (contactsList), `calls.recent.loom` (recentCalls) and `settings.root.loom` (settingsRoot,
/// settingsSearch). They only read: getContacts, searchCallMessages and the store. A Settings row is handed to
/// `onSettingsOpen`, which opens its page in the right column (`SettingsPages`).
public final class TabPagesLibrary {
    let account: Account
    private let avatars: Avatars
    private let strings: Strings
    /// Opens a chat (the contacts list's pick).
    public var onOpen: ((Int64) -> Void)?
    /// Told what a page asked for that is not built yet (a Settings section, a call), for the log.
    public var onUnbuilt: ((String) -> Void)?
    /// A Settings row was clicked (its id in settings.root.loom); true when a page was opened for it.
    public var onSettingsOpen: ((String) -> Bool)?
    /// The Settings page open in the right column (`settingsRoot.destination`'s screen), or nil.
    public var settingsScreen: String? {
        didSet {
            guard settingsScreen != oldValue else { return }
            let value = destinationData()
            for emit in destinationEmitters.values { emit(value) }
        }
    }
    private var destinationEmitters: [UUID: (Value) -> Void] = [:]
    /// Off for invented data (`--demo`): contacts come from the store's users then, and there are no calls.
    public var loadsFromServer = true
    /// Settings' account rows (branch mac4-login): `accounts`, `currentAccount` and `addAccountCount` as
    /// settings.root.loom reads them, and the account rows' menu (true when it was shown).
    public var accountFields: () -> [String: Value] = { [:] }
    /// The proxy row: {enabled, online}, or null without servers (then the Mac hides it).
    public var proxy: () -> Value = { .null }
    public var onSettingsMenu: ((String) -> Bool)?
    /// The contacts page's view, for the `validated` reply to contactsList.validate.
    public var contactsHandler: ((String, [Value]) -> Void)?

    private var contactIds: [Int64]?
    private var contactsRequested = false
    private var contactEmitters: [UUID: (Value) -> Void] = [:]
    /// The rows' users by row id.
    private var callUsers: [String: Int64] = [:]
    /// A row of the calls list was clicked: call the user.
    public var onCall: ((Int64) -> Void)?
    public var onNewCall: (() -> Void)?
    /// A row of a conference call that has not ended.
    public var onConference: ((_ message: TDObject) -> Void)?
    /// Asks before deleting calls: title, text, OK, Cancel, the option "Delete for me and …" (on at first).
    /// Asks before every call goes; the option (for the others too) starts off.
    public var onDeleteAllCalls: ((_ title: String, _ text: String, _ ok: String, _ cancel: String, _ option: String, _ done: @escaping (_ revoke: Bool) -> Void) -> Void)?
    /// Deleting them failed.
    public var onCallsError: ((String) -> Void)?
    public var onDeleteCalls: ((_ title: String, _ text: String, _ ok: String, _ cancel: String, _ option: String, _ done: @escaping (_ revoke: Bool) -> Void) -> Void)?
    private var callEmitters: [UUID: (Value) -> Void] = [:]
    private var settingsEmitters: [UUID: (Value) -> Void] = [:]
    private var selectionEmitters: [UUID: (Value) -> Void] = [:]
    private var openChat: Int64?
    private var revision = 0
    private var scheduled = false

    public init(account: Account, avatars: Avatars, strings: Strings) {
        self.account = account
        self.avatars = avatars
        self.strings = strings
    }

    private func source(_ libraries: LoomLibraries, _ name: String, into keyPath: ReferenceWritableKeyPath<TabPagesLibrary, [UUID: (Value) -> Void]>,
                        start: @escaping (TabPagesLibrary) -> Value) {
        libraries.implementSource(name) { [weak self] _, _, emit in
            guard let self else { return {} }
            let id = UUID()
            self[keyPath: keyPath][id] = emit
            emit(start(self))
            return { [weak self] in self?[keyPath: keyPath].removeValue(forKey: id) }
        }
    }

    public func install(into libraries: LoomLibraries) {
        // contacts.list.loom
        source(libraries, "contactsList.rows", into: \.contactEmitters) { $0.loadContacts(); return $0.contactsData() }
        source(libraries, "contactsList.selection", into: \.selectionEmitters) { $0.selectionData() }
        libraries.implementAction("contactsList.validate") { [weak self] args, call in
            // Every contact may be opened: the first id is accepted.
            if case let .list(ids)? = args.first, let id = ids.first, let event = args.dropFirst().first?.asString {
                let reveal = args.dropFirst(2).first ?? .string("")
                DispatchQueue.main.async { self?.contactsHandler?(event, [id, reveal]) }
            }
            call.reply()
        }
        for name in ["contactsList.refreshSelection", "contactsList.reselect"] {
            libraries.implementAction(name) { _, call in call.reply() }
        }
        libraries.implementAction("navigate.chat") { [weak self] args, call in
            if let id = args.first.flatMap({ Int64($0.text) }) { self?.open(id) }
            call.reply()
        }
        // calls.recent.loom
        source(libraries, "recentCalls.state", into: \.callEmitters) { $0.loadCalls(); return $0.callsData() }
        libraries.implementAction("recentCalls.call") { [weak self] args, call in
            guard let self, let id = args.first?.text else { return }
            if let message = self.conferences[id] { self.onConference?(message) } else if let user = self.callUsers[id] { self.onCall?(user) }
            call.reply()
        }
        libraries.implementAction("recentCalls.cancelCall") { _, call in call.reply() }
        libraries.implementAction("recentCalls.newCall") { [weak self] _, call in self?.onNewCall?(); call.reply() }
        libraries.implementAction("recentCalls.confirmDelete") { [weak self] args, call in
            guard let self, args.count == 6, let ids = args[0].asList?.map(\.text) else { return }
            // No call named: all of them (the menu's Delete All Calls).
            if ids.isEmpty {
                self.onDeleteAllCalls?(args[1].text, args[2].text, args[3].text, args[4].text, args[5].text) { [weak self] in self?.deleteAllCalls(revoke: $0) }
                return call.reply()
            }
            self.onDeleteCalls?(args[1].text, args[2].text, args[3].text, args[4].text, args[5].text) { [weak self] revoke in
                self?.deleteCalls(ids, revoke: revoke)
            }
            call.reply()
        }
        // settings.root.loom
        source(libraries, "settingsRoot.state", into: \.settingsEmitters) { $0.loadSessions(); return $0.settingsData() }
        source(libraries, "settingsRoot.destination", into: \.destinationEmitters) { $0.destinationData() }
        libraries.implementAction("settingsRoot.open") { [weak self] args, call in
            let id = args.first?.asString ?? ""
            if self?.onSettingsOpen?(id) != true { self?.onUnbuilt?("settingsRoot.open(\(id))") }
            call.reply()
        }
        libraries.implementAction("settingsRoot.menu") { [weak self] args, call in
            let id = args.first?.asString ?? ""
            if self?.onSettingsMenu?(id) != true { self?.onUnbuilt?("settingsRoot.menu(\(id))") }
            call.reply()
        }
        // Escape and the arrows go to the focused field by themselves.
        libraries.implementAction("settingsRoot.searchResponder") { _, call in call.reply() }
        // The rest of the search is SettingsSearch's.
        libraries.implement("tonFunding.amount") { args in .string(String(format: "%.2f", Double(args.first?.asInt ?? 0) / 1e9)) }
    }

    /// The open chat changed (the contacts list marks it).
    public func chatOpened(_ id: Int64) {
        openChat = id
        revision += 1
        let value = selectionData()
        for emit in selectionEmitters.values { emit(value) }
    }

    /// Users, statuses or the account changed: the pages are drawn again on the next turn of the main loop.
    public func setNeedsUpdate() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50)) { [weak self] in
            guard let self else { return }
            self.scheduled = false
            if !self.contactEmitters.isEmpty { self.loadContacts() }
            if !self.callEmitters.isEmpty { self.loadCalls() }
            if !self.contactEmitters.isEmpty { let v = self.contactsData(); for emit in self.contactEmitters.values { emit(v) } }
            if !self.callEmitters.isEmpty { let v = self.callsData(); for emit in self.callEmitters.values { emit(v) } }
            if !self.settingsEmitters.isEmpty { self.loadSessions(); let v = self.settingsData(); for emit in self.settingsEmitters.values { emit(v) } }
        }
    }

    private func open(_ id: Int64) {
        if account.store.chats[id] != nil { onOpen?(id); return }
        guard loadsFromServer else { return }
        // A contact without a chat yet: createPrivateChat only looks the chat up (force: false), nothing is sent.
        Task { @MainActor in
            if let chat = try? await self.account.client.request(TDObject("createPrivateChat", ["user_id": id, "force": false])),
               let chatId = chat.int("id") {
                self.onOpen?(chatId)
            }
        }
    }

    // MARK: Contacts

    private func loadContacts() {
        // Asked once signed in; a failed request is asked again on the next update.
        guard loadsFromServer, !contactsRequested, account.authState == .ready else { return }
        contactsRequested = true
        Task { @MainActor in
            guard let result = try? await self.account.client.request(TDObject("getContacts", [:])) else {
                self.contactsRequested = false
                return
            }
            self.contactIds = ChatSearch.ids(result["user_ids"])
            self.setNeedsUpdate()
        }
    }

    private func selectionData() -> Value {
        .record(["revision": .int(revision), "thread": .bool(false), "peer": openChat.map { .string(String($0)) } ?? .null])
    }

    /// When a user was last seen, for ordering (online first, then most recent).
    private func seen(_ id: Int64) -> Int64 {
        guard let status = account.store.statuses[id] else { return 0 }
        switch status.type {
        case "userStatusOnline": return Int64.max / 2 + (status.int("expires") ?? 0)
        case "userStatusOffline": return status.int("was_online") ?? 0
        case "userStatusRecently": return 3
        case "userStatusLastWeek": return 2
        case "userStatusLastMonth": return 1
        default: return 0
        }
    }

    /// The contacts by name, for picking whom to call.
    public var contactUsers: [Int64] {
        let store = account.store
        let known = knownContacts
        return known.filter { $0 != store.myId && store.users[$0] != nil }
            .sorted { store.users[$0]!.name.localizedCaseInsensitiveCompare(store.users[$1]!.name) == .orderedAscending }
    }
    /// The contact list's order: by when they were last seen, else by name (Contacts.Sort).
    public var sortsContactsByName: Bool {
        get { LocalSettings.shared.string("contacts.sort") == "name" }
        set { LocalSettings.shared.set("contacts.sort", newValue ? "name" : "lastSeen"); setNeedsUpdate() }
    }
    /// The contacts TDLib answered with, and what updates changed since.
    private var knownContacts: [Int64] {
        let store = account.store
        let listed = Set(contactIds ?? [])
        return store.users.values.filter { user in
            guard user.id != store.myId, user.type == "userTypeRegular" || listed.contains(user.id) else { return false }
            return user.raw.fields["is_contact"] == nil ? listed.contains(user.id) : user.raw.bool("is_contact")
        }.map(\.id)
    }
    public func loadContactUsers() { loadContacts() }

    func contactsData() -> Value {
        let store = account.store
        let now = Int64(Date().timeIntervalSince1970)
        let byName = sortsContactsByName
        let ids = knownContacts
            .sorted { byName ? store.users[$0]!.name.localizedCaseInsensitiveCompare(store.users[$1]!.name) == .orderedAscending : seen($0) != seen($1) ? seen($0) > seen($1) : (store.users[$0]?.name ?? "") < (store.users[$1]?.name ?? "") }
        let items: [Value] = ids.compactMap { id in
            guard let user = store.users[id] else { return nil }
            let marks = PeerMarks(id, store)
            var fields: [String: Value] = [
                "id": .string(String(id)), "avatar": .string(avatars.name(forUser: user, id: id, size: 36)),
                "title": .string(user.name.isEmpty ? strings("Peer.DeletedUser") : user.name),
                "isScam": .bool(marks.isScam), "isFake": .bool(marks.isFake), "isVerified": .bool(marks.isVerified), "isPremium": .bool(marks.isPremium),
                "hasEmojiStatus": .bool(!marks.status.isEmpty), "hasVerificationIcon": .bool(marks.verifier != 0),
            ]
            let status = store.statuses[id]
            switch status?.type {
            case "userStatusOnline":
                fields["presence"] = .string("present")
                fields["presenceTime"] = .int(Int(status?.int("expires") ?? now))
            case "userStatusOffline":
                let seen = status?.int("was_online") ?? 0
                fields["presence"] = .string("present")
                fields["presenceTime"] = .int(Int(seen))
                if now - seen >= 86400 { fields["formattedDate"] = .string(lastSeen(seen, now: now)) }
            case "userStatusRecently": fields["presence"] = .string("recently")
            case "userStatusLastWeek": fields["presence"] = .string("lastWeek")
            case "userStatusLastMonth": fields["presence"] = .string("lastMonth")
            default: fields["presence"] = .string("longTimeAgo")
            }
            return .record(fields)
        }
        return .record(["ready": .bool(!loadsFromServer || contactIds != nil), "items": .list(items), "now": .int(Int(now)), "offlineAccent": .bool(false)])
    }

    /// "last seen yesterday at 21:40" / "last seen 12.03.26 at 21:40" (Peer.Status.LastSeenAt).
    private func lastSeen(_ seen: Int64, now: Int64) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(seen))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let time = TimeFormat.listTime(Int(seen))
        let day: String
        if Calendar.current.isDateInYesterday(date) { day = strings("Peer.Status.Yesterday") }
        else { formatter.dateFormat = "dd.MM.yy"; day = formatter.string(from: date) }
        let parts = strings("Peer.Status.LastSeenAt").components(separatedBy: "%@")
        guard parts.count == 3 else { return "\(day) \(time)" }
        return parts[0] + day + parts[1] + time + parts[2]
    }

    // MARK: Calls

    private func deleteCalls(_ keys: [String], revoke: Bool) {
        let messages = keys.compactMap { key -> (Int64, Int64)? in
            let parts = key.split(separator: "_").compactMap { Int64($0) }
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
        guard loadsFromServer else {
            removeCalls(Set(keys))
            setNeedsUpdate()
            return
        }
        for (chat, list) in Dictionary(grouping: messages, by: \.0) {
            account.client.send(TDObject("deleteMessages", ["chat_id": chat, "message_ids": list.map(\.1), "revoke": revoke]))
        }
    }

    var callPages: [Bool: CallPages] = [:]
    private var conferences: [String: TDObject] = [:]
    /// Only missed calls are shown.
    public var missedCallsOnly = false {
        didSet { if missedCallsOnly != oldValue { loadCalls(); setNeedsUpdate() } }
    }
    /// The list's height as the document draws it: a header of 50, New Call 40, the caption 20, rows of 46.
    private(set) var callsHeight = 0.0
    var callsBottom = 900.0

    func callsData() -> Value {
        let store = account.store
        var groups: [(first: TDObject, ids: [String], failed: Bool)] = []
        callUsers = [:]
        conferences = [:]
        for message in shownCalls.messages {
            let content = message.object("content")
            let outgoing = message.bool("is_outgoing")
            let reason = content?.object("discard_reason")?.type ?? ""
            let failed = !outgoing && (reason == "callDiscardReasonMissed" || reason == "callDiscardReasonDeclined")
            let id = CallPages.key(message)
            if content?.type != "messageGroupCall", let last = groups.last, last.first.object("content")?.type != "messageGroupCall", last.first.int("chat_id") == message.int("chat_id"), last.failed == failed,
               last.first.bool("is_outgoing") == outgoing,
               Calendar.current.isDate(Date(timeIntervalSince1970: TimeInterval(last.first.int("date") ?? 0)),
                                       inSameDayAs: Date(timeIntervalSince1970: TimeInterval(message.int("date") ?? 0))) {
                groups[groups.count - 1].ids.append(id)
            } else {
                groups.append((message, [id], failed))
            }
        }
        let items: [Value] = groups.compactMap { group in
            let message = group.first
            guard let chatId = message.int("chat_id"), let chat = store.chats[chatId] else { return nil }
            let row = "call\(group.ids[0])"
            callUsers[row] = chat.userId ?? chatId
            let marks = PeerMarks(chatId, store)
            let conference = message.object("content")?.type == "messageGroupCall", ended = conference && message.object("content")?.int("duration") ?? 0 > 0
            if conference, !ended { conferences[row] = message }
            let duration = group.ids.count == 1 && !group.failed ? Int(message.object("content")?.int("duration") ?? 0) : 0
            let title = group.ids.count > 1 ? "\(chat.title) (\(group.ids.count))" : chat.title
            return .record([
                "id": .string(row), "messageIds": .list(group.ids.map(Value.string)),
                "title": .string(title), "avatar": .string(avatars.name(for: chat, size: 36)),
                "outgoing": .bool(message.bool("is_outgoing")), "durationSeconds": .int(duration), "failed": .bool(group.failed),
                "date": .string(ChatListLibrary.formatDate(Int(message.int("date") ?? 0), now: Date())),
                "conference": .bool(conference), "ended": .bool(ended),
                "peerName": .string(store.users[chat.userId ?? chatId].map { $0.firstName.isEmpty ? $0.lastName : $0.firstName } ?? chat.title),
                "mark": .string(marks.any), "markWidth": .int(marks.any.isEmpty ? 0 : marks.width), "leftMark": .string(marks.leftMark),
                "leftMarkWidth": .int(marks.verifier == 0 ? 0 : 16), "trust": .string(marks.trust.isEmpty ? "" : strings(marks.trust)),
            ])
        }
        callsHeight = 110 + 46 * Double(items.count)
        return .record(["ready": .bool(shownCalls.ready), "calls": .list(items)])
    }

    // MARK: Settings

    private func destinationData() -> Value {
        guard let settingsScreen else { return .null }
        let own = settingsScreen == "ownProfile"
        return .record(["screen": .string(own ? "" : settingsScreen), "ownProfile": .bool(own), "businessChat": .bool(false)])
    }

    /// `TelegramUser.username`: only an account with a single, editable username has one; several, or a bought one,
    /// are in a list that this header does not read.
    static func plainUsername(_ user: TDObject?) -> String? {
        guard let names = user?.object("usernames"), let editable = names.string("editable_username"), !editable.isEmpty else { return nil }
        let active = names["active_usernames"] as? [String] ?? [], disabled = names["disabled_usernames"] as? [String] ?? []
        return active == [editable] && disabled.isEmpty ? editable : nil
    }

    private var sessions = 0
    private var sessionsAsked = false
    /// The Devices row's number: the account's sessions (a read).
    private func loadSessions() {
        guard loadsFromServer, !sessionsAsked, account.store.myId != nil else { return }
        sessionsAsked = true
        account.client.send(TDObject("getActiveSessions")) { [weak self] result in
            guard let self, result.type == "sessions" else { self?.sessionsAsked = false; return }
            self.sessions = result.objects("sessions").count
            self.setNeedsUpdate()
        }
    }

    /// The desktop lets no notifications of this app through.
    public var notificationsDenied: () -> Bool = { false }

    /// The ring round the header's photo: one's own active stories.
    private func ownStory(_ me: Int64) -> Value {
        guard let ring = account.stories.active[me]?.ring, ring.total > 0 else { return .record(["count": .int(0)]) }
        var record: [String: Value] = ["count": .int(ring.total), "unseen": .int(ring.unseen), "hasUnseen": .bool(ring.unseen > 0), "close": .bool(ring.closeFriends), "live": .bool(ring.live)]
        if avatars.isMonochrome { record["mutedColor"] = .string("darkGrayText") }
        return .record(record)
    }

    func settingsData() -> Value {
        let store = account.store
        var fields: [String: Value] = [
            "ready": .bool(true), "g": .int(0), "decimalSeparator": .string("."),
            "isPremium": .bool(false), "show2Fa": .bool(false), "support": .bool(false), "accounts": .list([]),
            "currentAccount": .null, "addAccountCount": .null, "wallet": .bool(false), "bots": .list([]), "proxy": proxy(),
            "filters": .bool(true), "update": .null, "passport": .bool(false), "showsPremium": .bool(false),
            "showsGiftMarket": .bool(false), "dictator": .null, "notificationsDenied": .bool(notificationsDenied()), "lockdown": .bool(Lockdown.isEnabled),
            "shieldAvailable": .bool(false), "sessions": .int(sessions),
            "language": .string(strings.pack?.nativeName ?? SettingsLibrary.languageNames[strings.language]?.localized ?? strings.language),
            "version": .string(strings("AlkuGram.Settings.Version", fallback: "AlkuGram for Linux · version %@")
                .replacingOccurrences(of: "%@", with: AlkuGramVersion.string)),
            "rounded": .bool(true),
        ]
        for (key, value) in accountFields() { fields[key] = value }
        if let me = store.myId {
            let user = store.users[me]
            let shown = Larp.shown(user?.raw, me: me) // AlkuGram
            let phone = shown?.string("phone_number") ?? ""
            let premium = user?.isPremium == true
            fields["isPremium"] = .bool(premium)
            // PremiumStatusControl, 20 points: the emoji status, else the verified mark or the Premium star.
            let status = CustomEmoji.status(user?.raw)
            let mark = !status.isEmpty ? status : shown?.object("verification_status")?.bool("is_verified") == true ? "icon.peerVerified" : premium ? "icon.peerPremium" : ""
            var userFields: [String: Value] = ["phone": .string(phone)]
            if let first = user?.firstName, !first.isEmpty { userFields["firstName"] = .string(first) }
            if let last = user?.lastName, !last.isEmpty { userFields["lastName"] = .string(last) }
            fields["header"] = .record([
                "user": .record(userFields),
                "formattedPhone": .string(PhoneNumbers.formatted(phone)),
                "username": Self.plainUsername(user?.raw).map(Value.string) ?? .null,
                "avatar": .string(avatars.name(forUser: user, id: me, size: 60)),
                "story": ownStory(me), "markWidth": .int(mark.isEmpty ? 0 : 20), "mark": .string(mark), "premium": .bool(premium),
                "video": .string(""), "emojiStatus": .bool(!status.isEmpty),
            ])
        }
        return .record(fields)
    }
}
